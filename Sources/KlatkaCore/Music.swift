import Accelerate
import AVFoundation
import Foundation

// MARK: - Model

public struct MusicSection: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    /// 0…1, relative to the rest of this song.
    public var energy: Double
    public var label: String
    public var duration: Double { end - start }
}

public struct Accent: Codable, Hashable, Sendable {
    public var time: Double
    public var strength: Double
}

public struct MusicAnalysis: Codable, Sendable {
    public var duration: Double
    public var bpm: Double
    public var meter: Int
    public var beats: [Double]
    /// Index into `beats` of the first downbeat.
    public var downbeatPhase: Int
    /// Onset strength at every beat, 0…1.
    public var beatStrength: [Double]
    /// Loudness at every beat, 0…1.
    public var beatEnergy: [Double]
    public var sections: [MusicSection]
    public var accents: [Accent]
    /// The moment the song opens up: the largest jump in energy.
    public var drop: Double
    /// -1 (minor, dark) … 1 (major, bright)
    public var valence: Double
    public var key: String
    /// How regular the beat is, 0…1. Low for ambient or orchestral music.
    public var beatConfidence: Double
    /// 20 values per second, for drawing.
    public var waveform: [Float]

    public func isDownbeat(_ i: Int) -> Bool { ((i - downbeatPhase) % meter + meter) % meter == 0 }
    public var beatPeriod: Double { 60 / bpm }

    public func section(at t: Double) -> MusicSection {
        sections.last { $0.start <= t + 1e-6 } ?? sections[0]
    }
    public func energy(at t: Double) -> Double { section(at: t).energy }
}

// MARK: - Decoding

public enum AudioFile {
    /// Decodes any audio (or the audio track of a video) to interleaved-free float channels.
    public static func decode(_ url: URL, rate: Double, channels: Int, from: Double = 0, duration: Double? = nil) throws -> [[Float]] {
        let asset = AVURLAsset(url: url)
        let sem = DispatchSemaphore(value: 0)
        var track: AVAssetTrack?
        Task.detached { track = try? await asset.loadTracks(withMediaType: .audio).first; sem.signal() }
        sem.wait()
        guard let track else { throw KlatkaError("No audio in \(url.lastPathComponent)") }
        let reader = try AVAssetReader(asset: asset)
        if from > 0 || duration != nil {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 48000),
                                           duration: duration.map { CMTime(seconds: $0, preferredTimescale: 48000) } ?? .positiveInfinity)
        }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        guard reader.startReading() else { throw reader.error ?? KlatkaError("Cannot read \(url.lastPathComponent)") }
        var inter: [Float] = []
        while let sb = out.copyNextSampleBuffer() {
            guard let bb = CMSampleBufferGetDataBuffer(sb) else { continue }
            let n = CMBlockBufferGetDataLength(bb)
            let start = inter.count
            inter.append(contentsOf: repeatElement(0, count: n / 4))
            inter.withUnsafeMutableBytes { p in
                _ = CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: n, destination: p.baseAddress! + start * 4)
            }
        }
        let frames = inter.count / channels
        return (0..<channels).map { c in
            var ch = [Float](repeating: 0, count: frames)
            inter.withUnsafeBufferPointer { p in
                ch.withUnsafeMutableBufferPointer { q in
                    guard frames > 0 else { return }
                    cblas_scopy(Int32(frames), p.baseAddress! + c, Int32(channels), q.baseAddress!, 1)
                }
            }
            return ch
        }
    }
}

// MARK: - Analysis

public enum MusicAnalyzer {
    static let rate = 22050.0
    static let hop = 256
    static let win = 2048
    static var frameRate: Double { rate / Double(hop) }

    public static func analyze(_ url: URL) throws -> MusicAnalysis {
        let x = try AudioFile.decode(url, rate: rate, channels: 1)[0]
        return analyze(samples: x)
    }

    public static func analyze(samples x: [Float]) -> MusicAnalysis {
        let duration = Double(x.count) / rate
        let (mel, chroma, rms, low) = features(x)
        let nF = mel.count
        let onset = onsetEnvelope(mel, bands: 0..<40)
        let lowOnset = onsetEnvelope(low.map { [$0] }, bands: 0..<1)

        // --- Tempo
        let period = tempo(onset)
        // --- Beats
        var beatF = trackBeats(onset, period: period)
        let (grid, conf) = regularize(beatF, onset: onset, period: period, frames: nF)
        beatF = grid
        let beats = beatF.map { $0 / frameRate }.filter { $0 >= 0 && $0 < duration }
        let nB = beats.count
        let bpm = nB > 2 ? 60 * Double(nB - 1) / (beats[nB - 1] - beats[0]) : 120

        func sample(_ a: [Float], _ t: Double, _ r: Int) -> Double {
            let c = Int((t * frameRate).rounded())
            var m: Float = 0
            for i in max(0, c - r)...max(0, min(a.count - 1, c + r)) where i < a.count { m = max(m, a[i]) }
            return Double(m)
        }
        let strengthRaw = beats.map { sample(onset, $0, 3) }
        let lowRaw = beats.map { sample(lowOnset, $0, 3) }
        let strength = normalize(strengthRaw), lowS = normalize(lowRaw)

        // --- Beat-synchronous features
        func mean(_ m: [[Float]], _ a: Int, _ b: Int) -> [Float] {
            var v = [Float](repeating: 0, count: m[0].count)
            let lo = max(0, min(a, m.count - 1)), hi = max(lo + 1, min(b, m.count))
            for i in lo..<hi { vDSP.add(v, m[i], result: &v) }
            return vDSP.divide(v, Float(hi - lo))
        }
        func bounds(_ i: Int) -> (Int, Int) {
            let a = Int(beatF[i]), b = i + 1 < beatF.count ? Int(beatF[i + 1]) : Int(beatF[i] + period)
            return (a, max(a + 1, b))
        }
        let bMel = (0..<nB).map { let b = bounds($0); return mean(mel, b.0, b.1) }
        let bChr = (0..<nB).map { let b = bounds($0); return unit(mean(chroma, b.0, b.1)) }
        let bRms = (0..<nB).map { i -> Double in let b = bounds(i); return Double(mean(rms.map { [$0] }, b.0, b.1)[0]) }
        let bEnergy = normalizeP(bRms.map { 20 * log10($0 + 1e-4) }, 0.08, 0.98)

        // --- Metre and downbeat: bass hits and harmony changes fall on the one
        var chordChange = [Double](repeating: 0, count: nB)
        for i in 1..<max(2, nB) where i < nB { chordChange[i] = Double(1 - vDSP.dot(bChr[i], bChr[i - 1])) }
        chordChange = normalize(chordChange)
        var best = (score: -Double.infinity, meter: 4, phase: 0)
        for meter in [4, 3] {
            for phase in 0..<meter {
                var on = 0.0, off = 0.0, nOn = 0.0, nOff = 0.0
                for i in 0..<nB {
                    let v = chordChange[i] * 1.2 + lowS[i] * 0.8 + strength[i] * 0.5
                    if (i - phase + 12) % meter == 0 { on += v; nOn += 1 } else { off += v; nOff += 1 }
                }
                let s = on / max(1, nOn) - off / max(1, nOff) - (meter == 3 ? 0.06 : 0)
                if s > best.score { best = (s, meter, phase) }
            }
        }

        // --- Sections: novelty over bar-level self-similarity
        let bars: [Int] = stride(from: best.phase, to: nB, by: best.meter).map { $0 }
        let sections = segment(bars: bars, meter: best.meter, beats: beats, duration: duration, mel: bMel, chroma: bChr, energy: bEnergy, strength: strength)

        // --- Accents: peaks of the onset envelope that stand clear of their surroundings
        var accents: [Accent] = []
        let sorted = onset.sorted()
        let hi = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.995))]
        var i = 4
        while i < nF - 4 {
            let v = onset[i]
            if v > hi * 0.35, v == onset[max(0, i - 6)...min(nF - 1, i + 6)].max() {
                accents.append(.init(time: Double(i) / frameRate, strength: min(1, Double(v / hi))))
                i += 6
            }
            i += 1
        }

        var drop = sections.first?.start ?? 0, jump = -1.0
        for k in 1..<max(1, sections.count) where k < sections.count {
            let j = (sections[k].energy - sections[k - 1].energy) * (0.6 + 0.4 * sections[k].energy)
            // a drop in the last seconds is an ending, not a climax
            if j > jump, sections[k].start < duration * 0.85 { jump = j; drop = sections[k].start }
        }

        let (valence, key) = keyAndMode(bChr, tempo: bpm, brightness: bEnergy)
        let nW = Int(duration * 20)
        let wave: [Float] = (0..<nW).map { k in
            let a = Int(Double(k) / 20 * rate), b = min(x.count, a + Int(rate / 20))
            guard a < b else { return 0 }
            return x.withUnsafeBufferPointer { p in vDSP.maximumMagnitude(UnsafeBufferPointer(rebasing: p[a..<b])) }
        }
        let whole = MusicAnalysis(duration: duration, bpm: bpm, meter: best.meter, beats: beats, downbeatPhase: best.phase,
                             beatStrength: strength, beatEnergy: bEnergy, sections: sections, accents: accents, drop: drop,
                             valence: valence, key: key, beatConfidence: conf, waveform: wave)
        // many files run on for seconds after the last note has died away; the film ends with the music
        let loud = wave.max() ?? 1, end = Double((wave.lastIndex { $0 > loud * 0.01 } ?? nW) + 1) / 20 + 0.5
        return end < duration - 1.5 ? MusicFitter.apply([.init(sourceStart: 0, duration: end)], to: whole) : whole
    }

    // MARK: Features

    /// log-mel (40), chroma (12), rms, low band energy per hop.
    static func features(_ x: [Float]) -> ([[Float]], [[Float]], [Float], [Float]) {
        let n = win, half = n / 2
        let frames = max(1, (x.count - 1) / hop + 1)
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        let dft = vDSP.FFT(log2n: vDSP_Length(log2(Double(n))), radix: .radix2, ofType: DSPSplitComplex.self)!
        // mel filterbank
        func melOf(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
        func hz(_ m: Double) -> Double { 700 * (pow(10, m / 2595) - 1) }
        let nMel = 40
        let pts = (0...(nMel + 1)).map { hz(melOf(30) + (melOf(10000) - melOf(30)) * Double($0) / Double(nMel + 1)) }
        let binHz = rate / Double(n)
        var fb = [[(Int, Float)]](repeating: [], count: nMel)
        for m in 0..<nMel {
            for b in Int(pts[m] / binHz)...min(half - 1, Int(pts[m + 2] / binHz) + 1) {
                let f = Double(b) * binHz
                let w = f < pts[m + 1] ? (f - pts[m]) / (pts[m + 1] - pts[m]) : (pts[m + 2] - f) / (pts[m + 2] - pts[m + 1])
                if w > 0 { fb[m].append((b, Float(w))) }
            }
            if fb[m].isEmpty { fb[m] = [(max(1, Int(pts[m + 1] / binHz)), 1)] }
        }
        var chromaBin = [Int](repeating: -1, count: half)
        for b in 1..<half {
            let f = Double(b) * binHz
            if f > 65, f < 2100 { chromaBin[b] = ((Int((12 * log2(f / 440)).rounded()) + 9) % 12 + 12) % 12 }
        }
        let lowMax = Int(150 / binHz)

        var mel = [[Float]](repeating: [], count: frames), chroma = mel
        var rms = [Float](repeating: 0, count: frames), low = rms
        let chunk = 512
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: (frames + chunk - 1) / chunk) { c in
            var buf = [Float](repeating: 0, count: n), re = [Float](repeating: 0, count: half), im = re, mag = re
            var or = re, oi = re
            var lm: [[Float]] = [], lc: [[Float]] = [], lr: [Float] = [], ll: [Float] = []
            for f in (c * chunk)..<min(frames, (c + 1) * chunk) {
                let s = f * hop - n / 2
                for i in 0..<n { let j = s + i; buf[i] = j >= 0 && j < x.count ? x[j] : 0 }
                lr.append(vDSP.rootMeanSquare(buf))
                vDSP.multiply(buf, window, result: &buf)
                re.withUnsafeMutableBufferPointer { rp in im.withUnsafeMutableBufferPointer { ip in
                    or.withUnsafeMutableBufferPointer { orp in oi.withUnsafeMutableBufferPointer { oip in
                        var sc = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                        var so = DSPSplitComplex(realp: orp.baseAddress!, imagp: oip.baseAddress!)
                        buf.withUnsafeBytes { p in
                            vDSP_ctoz(p.bindMemory(to: DSPComplex.self).baseAddress!, 2, &sc, 1, vDSP_Length(half))
                        }
                        dft.forward(input: sc, output: &so)
                        so.imagp[0] = 0
                        vDSP.absolute(so, result: &mag)
                    }}
                }}
                var m = [Float](repeating: 0, count: nMel)
                for k in 0..<nMel { var a: Float = 0; for (b, w) in fb[k] { a += mag[b] * w }; m[k] = log(1 + 10 * a / Float(fb[k].count)) }
                var ch = [Float](repeating: 0, count: 12)
                for b in 1..<half where chromaBin[b] >= 0 { ch[chromaBin[b]] += mag[b] }
                var l: Float = 0
                for b in 1...lowMax { l += mag[b] }
                lm.append(m); lc.append(unit(ch)); ll.append(log(1 + l))
            }
            lock.lock()
            for (k, f) in ((c * chunk)..<min(frames, (c + 1) * chunk)).enumerated() {
                mel[f] = lm[k]; chroma[f] = lc[k]; rms[f] = lr[k]; low[f] = ll[k]
            }
            lock.unlock()
        }
        return (mel, chroma, rms, low)
    }

    static func onsetEnvelope(_ m: [[Float]], bands: Range<Int>) -> [Float] {
        var o = [Float](repeating: 0, count: m.count)
        for i in 2..<max(3, m.count) where i < m.count {
            var s: Float = 0
            for b in bands { s += max(0, m[i][b] - max(m[i - 1][b], m[i - 2][b])) }
            o[i] = s
        }
        // subtract the local mean, so a loud passage doesn't drown a quiet one
        let r = Int(frameRate * 0.4)
        var cum = [Float](repeating: 0, count: o.count + 1)
        for i in 0..<o.count { cum[i + 1] = cum[i] + o[i] }
        var out = o
        for i in 0..<o.count {
            let a = max(0, i - r), b = min(o.count, i + r)
            out[i] = max(0, o[i] - (cum[b] - cum[a]) / Float(b - a) * 1.05)
        }
        return out
    }

    // MARK: Tempo & beats

    static func tempo(_ o: [Float]) -> Double {
        let minLag = Int(frameRate * 60 / 210), maxLag = Int(frameRate * 60 / 48)
        let n = o.count
        guard n > maxLag * 5 else { return frameRate * 0.5 }
        var ac = [Double](repeating: 0, count: maxLag * 4 + 2)
        o.withUnsafeBufferPointer { p in
            for lag in 1..<ac.count where lag < n {
                var d: Float = 0
                vDSP_dotpr(p.baseAddress!, 1, p.baseAddress! + lag, 1, &d, vDSP_Length(n - lag))
                ac[lag] = Double(d) / Double(n - lag)
            }
        }
        func at(_ l: Double) -> Double {
            let i = Int(l), f = l - Double(i)
            return i + 1 < ac.count ? ac[i] * (1 - f) + ac[i + 1] * f : 0
        }
        var best = (0.0, Double(minLag))
        var lag = Double(minLag)
        while lag <= Double(maxLag) {
            // a true beat repeats at 2 and 4 beats as well
            let comb = at(lag) + 0.7 * at(lag * 2) + 0.5 * at(lag * 4) + 0.3 * at(lag * 3)
            let bpm = 60 * frameRate / lag
            let prior = exp(-0.5 * pow(log2(bpm / 112) / 0.62, 2))
            if comb * prior > best.0 { best = (comb * prior, lag) }
            lag += 0.05
        }
        return best.1
    }

    /// Dynamic programming beat tracker (Ellis 2007).
    static func trackBeats(_ o: [Float], period: Double) -> [Double] {
        let n = o.count
        let sd = Float(sqrt(vDSP.meanSquare(o))) + 1e-6
        // smear onsets slightly so near misses still count
        var ls = [Float](repeating: 0, count: n)
        let r = max(1, Int(period / 32))
        for i in 0..<n {
            var a: Float = 0
            for k in -r * 2...r * 2 where i + k >= 0 && i + k < n { a += o[i + k] / sd * exp(-0.5 * Float(k * k) / Float(r * r)) }
            ls[i] = a
        }
        var score = ls, back = [Int](repeating: -1, count: n)
        let lo = Int(period * 0.5), hi = Int(period * 2)
        let pen: [Float] = (lo...hi).map { -100 * Float(pow(log(Double($0) / period), 2)) }
        for i in lo..<n {
            var b = -Float.infinity, bi = -1
            for l in lo...hi {
                let j = i - l
                if j < 0 { break }
                let s = score[j] + pen[l - lo]
                if s > b { b = s; bi = j }
            }
            if bi >= 0, b > 0 { score[i] = ls[i] + b; back[i] = bi }
        }
        var i = (max(0, n - Int(period * 2))..<n).max { score[$0] < score[$1] } ?? n - 1
        var beats: [Double] = []
        while i >= 0 { beats.append(Double(i)); i = back[i] }
        return beats.reversed()
    }

    /// Studio recordings run to a click. If a perfectly even grid explains the detected beats, use the grid;
    /// otherwise smooth the played tempo and keep its drift.
    static func regularize(_ b: [Double], onset: [Float], period: Double, frames: Int) -> ([Double], Double) {
        guard b.count > 8 else {
            return (stride(from: 0, to: Double(frames), by: period).map { $0 }, 0)
        }
        func score(_ p: Double, _ phase: Double) -> Double {
            var s = 0.0, n = 0.0, t = phase
            while t < Double(frames - 2) {
                let i = Int(t), f = Float(t - Double(i))
                s += Double(onset[i] * (1 - f) + onset[i + 1] * f); n += 1; t += p
            }
            return s / max(1, n)
        }
        // robust local period from the tracker, then a fine search
        var gaps = zip(b.dropFirst(), b).map { $0 - $1 }.sorted()
        gaps = Array(gaps[(gaps.count / 4)..<(gaps.count * 3 / 4 + 1)])
        let p0 = gaps.reduce(0, +) / Double(gaps.count)
        var best = (0.0, p0, 0.0)
        var p = p0 * 0.985
        while p < p0 * 1.015 {
            for k in 0..<24 {
                let ph = p * Double(k) / 24
                let s = score(p, ph)
                if s > best.0 { best = (s, p, ph) }
            }
            p += p0 * 0.0002
        }
        for _ in 0..<3 {
            let (p1, ph1) = (best.1, best.2)
            for dp in -10...10 { for dph in -10...10 {
                let q = p1 + Double(dp) * 0.0005, h = ph1 + Double(dph) * 0.12
                guard h >= 0 else { continue }
                let s = score(q, h)
                if s > best.0 { best = (s, q, h) }
            }}
        }
        let mean = Double(vDSP.mean(onset)) + 1e-9
        let trackerScore = b.map { Double(onset[min(frames - 1, Int($0))]) }.reduce(0, +) / Double(b.count)
        let conf = min(1, max(0, (max(best.0, trackerScore) / mean - 1.2) / 5))
        if best.0 > trackerScore * 0.72 {
            var t = best.2
            var out: [Double] = []
            while t < Double(frames) { out.append(t); t += best.1 }
            return (out, conf)
        }
        // smooth played beats: local linear fit over ±4 beats
        let s = b.indices.map { i -> Double in
            let r = max(0, i - 4)...min(b.count - 1, i + 4)
            let n = Double(r.count), mx = r.reduce(0.0) { $0 + Double($1) } / n, my = r.reduce(0.0) { $0 + b[$1] } / n
            let num = r.reduce(0.0) { $0 + (Double($1) - mx) * (b[$1] - my) }, den = r.reduce(0.0) { $0 + pow(Double($1) - mx, 2) }
            return 0.5 * b[i] + 0.5 * (my + num / den * (Double(i) - mx))
        }
        var all = s
        while let f = all.first, f - p0 > 0 { all.insert(f - p0, at: 0) }
        while let l = all.last, l + p0 < Double(frames) { all.append(l + p0) }
        return (all, conf)
    }

    // MARK: Structure

    static func segment(bars: [Int], meter: Int, beats: [Double], duration: Double, mel: [[Float]], chroma: [[Float]], energy: [Double], strength: [Double]) -> [MusicSection] {
        let nB = beats.count, n = bars.count
        guard n > 6 else { return [.init(start: 0, end: duration, energy: 0.5, label: "main")] }
        // z-scored timbre + chroma + energy per bar
        var feats = bars.map { b -> [Float] in
            var v = [Float](repeating: 0, count: 53)
            var c: Float = 0
            for i in b..<min(nB, b + meter) {
                for k in 0..<40 { v[k] += mel[i][k] }
                for k in 0..<12 { v[40 + k] += chroma[i][k] }
                v[52] += Float(energy[i]); c += 1
            }
            return v.map { $0 / max(1, c) }
        }
        for k in 0..<53 {
            let col = feats.map { $0[k] }
            let m = vDSP.mean(col), s = sqrt(max(1e-6, vDSP.meanSquare(col) - m * m))
            let w: Float = k < 40 ? 1 : k < 52 ? 0.7 : 5
            for i in feats.indices { feats[i][k] = (feats[i][k] - m) / s * w }
        }
        let f = feats.map(unit)
        func sim(_ a: Int, _ b: Int) -> Double { Double(vDSP.dot(f[a], f[b])) }
        var novelty = [Double](repeating: 0, count: n)
        for L in [4, 8] {
            for i in 1..<n {
                var s = 0.0, w = 0.0
                for a in 1...L { for b in 0..<L {
                    let g = exp(-Double((a * a + b * b)) / Double(L * L))
                    if i - a >= 0, i + b < n { s -= g * sim(i - a, i + b); w += g }
                    if i - a >= 0, i - b - 1 >= 0 { s += 0.5 * g * sim(i - a, i - b - 1) }
                    if i + a - 1 < n, i + b < n { s += 0.5 * g * sim(i + a - 1, i + b) }
                }}
                novelty[i] += s / max(1e-6, w) * min(1, Double(min(i, n - i)) / 2)
            }
        }
        let barE = bars.map { b in (b..<min(nB, b + meter)).map { energy[$0] }.reduce(0, +) / Double(max(1, min(nB, b + meter) - b)) }
        for i in 1..<n { novelty[i] += 1.6 * abs(barE[i] - barE[i - 1]) }
        let mean = novelty.reduce(0, +) / Double(n)
        let sd = sqrt(novelty.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(n))
        // pick boundaries greedily, at least 4 bars (and ~5 s) apart
        let barLen = (beats[min(nB - 1, bars[n - 1])] - beats[bars[0]]) / Double(n - 1)
        let gap = max(2, Int((6 / barLen).rounded(.up)))
        var cuts: [Int] = []
        for i in novelty.indices.sorted(by: { novelty[$0] > novelty[$1] }) where i > 0 {
            if novelty[i] < mean + 0.55 * sd { break }
            if cuts.allSatisfy({ abs($0 - i) >= gap }), i >= 2 || barLen > 3 { cuts.append(i) }
            if cuts.count >= 14 { break }
        }
        cuts.sort()
        let edges = [0] + cuts + [n]
        var secs: [MusicSection] = []
        for k in 0..<edges.count - 1 {
            let a = edges[k], b = edges[k + 1]
            guard b > a else { continue }
            let beatRange = bars[a]..<(b < n ? bars[b] : nB)
            let e = beatRange.map { 0.72 * energy[$0] + 0.28 * strength[$0] }.reduce(0, +) / Double(max(1, beatRange.count))
            secs.append(.init(start: k == 0 ? 0 : beats[bars[a]], end: b < n ? beats[bars[b]] : duration, energy: e, label: ""))
        }
        let es = secs.map(\.energy), lo = es.min()!, hi = es.max()!
        for i in secs.indices {
            let e = hi - lo > 0.08 ? (secs[i].energy - lo) / (hi - lo) : 0.6
            secs[i].energy = e
        }
        for i in secs.indices {
            let e = secs[i].energy
            let prev = i > 0 ? secs[i - 1].energy : 0, next = i + 1 < secs.count ? secs[i + 1].energy : 0
            secs[i].label = i == 0 && e < 0.6 ? "intro"
                : i == secs.count - 1 && e < 0.6 ? "outro"
                : e > 0.8 ? "peak"
                : next - e > 0.25 ? "build"
                : prev - e > 0.25 ? "break"
                : e > 0.5 ? "drive" : "verse"
        }
        return secs
    }

    static func keyAndMode(_ c: [[Float]], tempo: Double, brightness: [Double]) -> (Double, String) {
        var sum = [Float](repeating: 0, count: 12)
        for v in c { vDSP.add(sum, v, result: &sum) }
        let maj: [Float] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
        let min: [Float] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        func corr(_ a: [Float], _ b: [Float]) -> Double {
            let ma = vDSP.mean(a), mb = vDSP.mean(b)
            let x = a.map { $0 - ma }, y = b.map { $0 - mb }
            return Double(vDSP.dot(x, y) / (sqrt(vDSP.sumOfSquares(x) * vDSP.sumOfSquares(y)) + 1e-9))
        }
        let names = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        var bM = (-2.0, 0), bm = (-2.0, 0)
        for k in 0..<12 {
            let r = (0..<12).map { sum[($0 + k) % 12] }
            let a = corr(r, maj), b = corr(r, min)
            if a > bM.0 { bM = (a, k) }
            if b > bm.0 { bm = (b, k) }
        }
        let mode = Swift.max(-1, Swift.min(1, (bM.0 - bm.0) * 5))
        let t = Swift.max(-1, Swift.min(1, (tempo - 95) / 45))
        return (Swift.max(-1, Swift.min(1, 0.6 * mode + 0.4 * t)), bM.0 >= bm.0 ? names[bM.1] + " major" : names[bm.1] + " minor")
    }

    // MARK: Helpers

    static func unit(_ v: [Float]) -> [Float] {
        let n = sqrt(vDSP.sumOfSquares(v))
        return n > 1e-9 ? vDSP.divide(v, n) : v
    }
    static func normalize(_ v: [Double]) -> [Double] { normalizeP(v, 0.02, 0.97) }
    static func normalizeP(_ v: [Double], _ a: Double, _ b: Double) -> [Double] {
        guard v.count > 1 else { return v.map { _ in 0.5 } }
        let s = v.sorted()
        let lo = s[Int(Double(s.count - 1) * a)], hi = s[Int(Double(s.count - 1) * b)]
        return v.map { max(0, min(1, ($0 - lo) / max(1e-9, hi - lo))) }
    }
}

public struct KlatkaError: LocalizedError, CustomStringConvertible {
    public var description: String
    public init(_ s: String) { description = s }
    public var errorDescription: String? { description }
}

// MARK: - Fitting a song to a length

/// A piece of the original song, played back to back with the others.
public struct MusicEdit: Codable, Hashable, Sendable {
    public var sourceStart: Double
    public var duration: Double
}

public enum MusicFitter {
    /// The parts of a song that a film plays: from where there is something to hear, or from just before it opens up.
    public static func edits(_ m: MusicAnalysis, length: Double?, late: Bool = false) -> [MusicEdit] {
        var s = audible(m)
        if late {
            // a bar about twelve seconds before, so the film still has a beginning
            let want = m.drop - 12, room = m.duration - (length ?? 30)
            if want > s + 4, let b = m.beats.indices.filter({ m.isDownbeat($0) && m.beats[$0] <= min(want, room) }).last, m.beats[b] > s { s = m.beats[b] }
        }
        let w = s > 0 ? apply([.init(sourceStart: s, duration: m.duration - s)], to: m) : m
        return (length.map { fit(w, target: $0) } ?? [.init(sourceStart: 0, duration: w.duration)]).map { .init(sourceStart: $0.sourceStart + s, duration: $0.duration) }
    }
    /// Music videos often begin with seconds of silence, and a film that starts with them seems to have no music at all.
    static func audible(_ m: MusicAnalysis) -> Double {
        let loud = m.waveform.max() ?? 0; guard loud > 0, let k = m.waveform.firstIndex(where: { $0 > loud * 0.015 }) else { return 0 }
        let t = Double(k) / 20 - 0.1; return t > 0.35 && t < m.duration * 0.5 ? t : 0
    }

    /// Shortens a song to about `target` seconds by jumping between bars that sound alike, keeping intro, climax and ending.
    public static func fit(_ m: MusicAnalysis, target: Double, samples: [Float]? = nil) -> [MusicEdit] {
        guard target < m.duration - 4, m.beats.count > 32 else { return [.init(sourceStart: 0, duration: m.duration)] }
        let bars = stride(from: m.downbeatPhase, to: m.beats.count, by: m.meter).map { $0 }
        let n = bars.count
        let remove = m.duration - target
        // describe a bar by its rhythm and level: cheap and good enough to find a seam
        func desc(_ k: Int) -> [Double] {
            guard k >= 0, k < n else { return [] }
            return (bars[k]..<min(m.beats.count, bars[k] + m.meter)).flatMap { [m.beatStrength[$0], m.beatEnergy[$0] * 2] }
        }
        func dist(_ a: Int, _ b: Int) -> Double {
            var d = 0.0
            for o in -1...1 { let x = desc(a + o), y = desc(b + o); for i in 0..<min(x.count, y.count) { d += abs(x[i] - y[i]) } ; if x.count != y.count { d += 2 } }
            return d
        }
        var best = (Double.infinity, 0, 0)
        for a in 2..<max(3, n - 3) {
            for b in (a + 1)..<max(a + 2, n - 1) where b < n - 1 {
                let cut = m.beats[bars[b]] - m.beats[bars[a]]
                let off = abs(cut - remove)
                if off > max(8, target * 0.1) { continue }
                let dropLost = m.drop >= m.beats[bars[a]] - 0.1 && m.drop < m.beats[bars[b]] - 0.1
                let phrase = (b - a) % 4 == 0 ? 0.0 : 1.5
                let c = dist(a, b) + off * 0.12 + (dropLost ? 5 : 0) + phrase
                if c < best.0 { best = (c, a, b) }
            }
        }
        guard best.0.isFinite else { return [.init(sourceStart: 0, duration: target)] }
        let a = m.beats[bars[best.1]], b = m.beats[bars[best.2]]
        return [.init(sourceStart: 0, duration: a), .init(sourceStart: b, duration: m.duration - b)]
    }

    /// Re-times the analysis to match the edited song.
    public static func apply(_ edits: [MusicEdit], to m: MusicAnalysis) -> MusicAnalysis {
        guard edits.count > 1 || (edits.first.map { $0.sourceStart > 0 || $0.duration < m.duration - 0.05 } ?? false) else { return m }
        var r = m
        r.beats = []; r.beatStrength = []; r.beatEnergy = []; r.sections = []; r.accents = []; r.waveform = []
        var t0 = 0.0, phase: Int?
        for e in edits {
            let end = e.sourceStart + e.duration
            for (i, b) in m.beats.enumerated() where b >= e.sourceStart - 0.02 && b < end - 0.02 {
                if phase == nil, m.isDownbeat(i) { phase = r.beats.count }
                r.beats.append(b - e.sourceStart + t0); r.beatStrength.append(m.beatStrength[i]); r.beatEnergy.append(m.beatEnergy[i])
            }
            for s in m.sections where s.end > e.sourceStart + 0.5 && s.start < end - 0.5 {
                var q = s
                q.start = max(s.start, e.sourceStart) - e.sourceStart + t0; q.end = min(s.end, end) - e.sourceStart + t0
                if let l = r.sections.last, l.label == q.label, abs(l.energy - q.energy) < 0.12 { r.sections[r.sections.count - 1].end = q.end } else { r.sections.append(q) }
            }
            r.accents += m.accents.filter { $0.time >= e.sourceStart && $0.time < end }.map { .init(time: $0.time - e.sourceStart + t0, strength: $0.strength) }
            let a = Int(e.sourceStart * 20), b = min(m.waveform.count, Int(end * 20))
            if a < b { r.waveform += m.waveform[a..<b] }
            t0 += e.duration
        }
        r.duration = t0
        r.downbeatPhase = phase ?? 0
        var jump = -1.0
        for k in 1..<max(1, r.sections.count) where k < r.sections.count {
            let j = (r.sections[k].energy - r.sections[k - 1].energy) * (0.6 + 0.4 * r.sections[k].energy)
            if j > jump, r.sections[k].start < t0 * 0.85 { jump = j; r.drop = r.sections[k].start }
        }
        return r
    }
}
