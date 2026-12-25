import Accelerate
import AVFoundation
import Foundation

/// Builds the film's soundtrack: the song, ducked under the moments where someone laughs, sings or talks.
public enum Mixer {
    public static let rate = 48000.0

    public static func mix(_ p: Project, final: Bool) throws -> [[Float]] { var n = 0; return try mix(p, final: final, wait: true, missing: &n) }
    /// `wait` false: voices that would have to be fetched first are left out and counted.
    public static func mix(_ p: Project, final: Bool, wait: Bool, missing: inout Int) throws -> [[Float]] {
        let n = Int(p.duration * rate)
        guard n > 0 else { return [[], []] }
        let music = p.musicPath == nil ? [[Float]](repeating: [Float](repeating: 0, count: n), count: 2) : try song(p, n)
        var L = [Float](repeating: 0, count: n), R = L
        // --- moments with their own voice; heard a little before they are seen, and a little longer
        var duck = [Float](repeating: 1, count: n)
        let pre = 0.6, post = 0.7, talk = p.shots.filter { $0.sound > 0.01 && $0.cells.first?.item.kind == .video }
        var ready = [Bool](repeating: true, count: talk.count)
        if !wait { ready = talk.map { haveVoice($0.cells[0], $0) }; missing += ready.filter { !$0 }.count }
        // cleaning a voice takes a moment: several at once, and never the same one twice
        let l = NSLock(); var said = [[[Float]]?](repeating: nil, count: talk.count); let go = ready
        DispatchQueue.concurrentPerform(iterations: talk.count) { k in
            guard go[k] else { return }
            let s = talk[k], c = s.cells[0], v = voice(c, s, from: max(0, c.sourceIn - pre), duration: s.duration + pre + post, final: final)
            l.lock(); said[k] = v; l.unlock()
        }
        for (k, s) in talk.enumerated() {
            guard let v = said[k], v[0].count > 2400 else { continue }
            let c = s.cells[0], a = max(0, c.sourceIn - pre)
            let lead = c.sourceIn - a, d0 = Int((s.start - lead) * rate), m = v[0].count
            var rms: Float = 0
            for ch in v { rms = max(rms, vDSP.rootMeanSquare(ch)) }
            // bring quiet clips up to speaking level, but don't blow up noise
            let g = Float(s.sound) * min(9, 0.13 / max(0.004, rms))
            let fi = Int(0.5 * rate), fo = Int(0.65 * rate)
            for i in 0..<m {
                let d = d0 + i
                guard d >= 0, d < n else { continue }
                let x = min(1, Float(i) / Float(fi)) * min(1, Float(m - i) / Float(fo)), e = x * x * (3 - 2 * x)
                L[d] += v[0][i] * g * e * 0.9; R[d] += v[1][i] * g * e * 0.9
            }
            let low = Float(1 - 0.68 * s.sound), at = Int(0.35 * rate), rel = Int(0.8 * rate)
            for i in -at..<(m + rel) {
                let d = d0 + i
                guard d >= 0, d < n else { continue }
                let e: Float = i < 0 ? Float(i + at) / Float(at) : i > m - fo ? max(0, 1 - Float(i - (m - fo)) / Float(rel + fo)) : 1
                let k = e * e * (3 - 2 * e)
                duck[d] = min(duck[d], 1 - (1 - low) * k)
            }
        }
        L = vDSP.add(L, vDSP.multiply(music[0], duck)); R = vDSP.add(R, vDSP.multiply(music[1], duck))
        effects(p, music, &L, &R)
        // --- ending and peak control
        let fade = Int(min(3.0, p.duration * 0.1) * rate)
        for i in 0..<min(fade, n) { let k = Float(i) / Float(fade), g = k * k * (3 - 2 * k); L[n - 1 - i] *= g; R[n - 1 - i] *= g }
        let peak = max(vDSP.maximumMagnitude(L), vDSP.maximumMagnitude(R))
        let norm: Float = peak > 0 ? min(1.6, 0.98 / max(0.2, min(peak, 1.4))) : 1
        // stops at −1 dB: compressing the sound adds a little on top, which would clip
        func limit(_ v: inout [Float]) { for i in v.indices { let x = v[i] * norm * Float(p.musicGain), a = abs(x); v[i] = a < 0.7 ? x : (x < 0 ? -1 : 1) * (0.7 + 0.18 * tanh((a - 0.7) / 0.18)) } }
        limit(&L); limit(&R)
        return [L, R]
    }

    // MARK: Air and weight

    /// Movement you see is movement you expect to hear. Made from filtered noise and one low tone, always quieter than the music around it.
    static func effects(_ p: Project, _ music: [[Float]], _ L: inout [Float], _ R: inout [Float]) {
        guard p.effects > 0.01 else { return }
        let n = L.count, n1 = n
        /// How loud the music is around a moment; the effect follows it.
        func around(_ t: Double) -> Float {
            let a = max(0, Int((t - 0.8) * rate)), b = min(n, Int((t + 0.8) * rate)); guard b > a + 100 else { return 0.02 }
            return min(0.22, max(0.018, vDSP.rootMeanSquare(music[0][a..<b])))
        }
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func noise() -> Float { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return Float(Int32(truncatingIfNeeded: seed >> 20)) / Float(Int32.max) }
        /// Noise through a band that sweeps from `f0` over `f1` (at the peak) to `f2`; pans from one side to the other.
        func air(at t: Double, before: Double, after: Double, _ f0: Double, _ f1: Double, _ f2: Double, level: Float, pan: Double = 0) {
            let m = Int((before + after) * rate), d0 = Int((t - before) * rate)
            var l = [Float](repeating: 0, count: m), r = l
            var lo: Float = 0, band: Float = 0, lo2: Float = 0, band2: Float = 0
            for i in 0..<m {
                let x = Double(i) / rate - before, u = x < 0 ? 1 + x / before : 1 - x / after         // 0 → 1 → 0
                let e = Float(x < 0 ? u * u * u : u * u), f = x < 0 ? f0 * pow(f1 / f0, u) : f2 * pow(f1 / f2, u)
                let k = Float(2 * sin(Double.pi * min(9000, f) / rate)), a = noise(), b = noise()
                // two state-variable filters, one per ear: wide, not pointy
                lo += k * band; band += k * (a - lo - 0.9 * band)
                lo2 += k * band2; band2 += k * (b - lo2 - 0.9 * band2)
                let side = Float(pan * (x < 0 ? -(1 - u) : 1 - u)) * 0.7
                l[i] = (band * 0.8 + band2 * 0.2) * e * (1 - side); r[i] = (band2 * 0.8 + band * 0.2) * e * (1 + side)
            }
            // the loudest quarter second sits at `level` times the music (at full effects)
            let c = Int(before * rate), a = max(0, c - 6000), b = min(m, c + 6000); guard b > a else { return }
            let g = level * Float(p.effects) * around(t) / max(1e-6, max(vDSP.rootMeanSquare(l[a..<b]), vDSP.rootMeanSquare(r[a..<b])))
            for i in 0..<m { let d = d0 + i; guard d >= 0, d < n else { continue }; L[d] += l[i] * g; R[d] += r[i] * g }
        }
        /// A soft, low push in the chest.
        func weight(at t: Double, level: Float, from f0: Double = 78, to f1: Double = 41, decay: Double = 0.42) {
            let g = level * Float(p.effects) * around(t), d0 = Int(t * rate); var ph = 0.0
            for i in 0..<Int(decay * 5 * rate) {
                let x = Double(i) / rate; ph += 2 * .pi * (f1 + (f0 - f1) * exp(-x * 9)) / rate
                let d = d0 + i; guard d >= 0, d < n else { continue }
                let v = Float(sin(ph) * exp(-x / decay) * min(1, x / 0.006)) * g; L[d] += v; R[d] += v
            }
        }
        /// Something small that lands: paper on wood, a shutter, a panel clicking into place.
        func tap(at t: Double, level: Float, body: Double = 900, crisp: Double = 3400, length: Double = 0.05, pan: Double = 0) {
            let g = level * Float(p.effects) * around(t), d0 = Int(t * rate); var lo: Float = 0, hi: Float = 0
            let a = Float(1 - exp(-2 * Double.pi * body / rate)), b = Float(1 - exp(-2 * Double.pi * crisp / rate))
            for i in 0..<Int(length * 6 * rate) {
                let x = Double(i) / rate, n = noise(); lo += a * (n - lo); hi += b * (n - hi)
                let d = d0 + i; guard d >= 0, d < n1 else { continue }
                let v = (lo * 5.5 * Float(exp(-x / length)) + (hi - lo) * 1.3 * Float(exp(-x / (length * 0.22)))) * Float(min(1, x / 0.0012)) * g
                L[d] += v * Float(1 - max(0, pan) * 0.6); R[d] += v * Float(1 + min(0, pan) * 0.6)
            }
        }
        for s in p.shots {
            let t = s.start, last = s.cells.first?.delay ?? 0
            switch s.layout {
            case .quad:
                for (k, c) in s.cells.enumerated() { tap(at: t + c.delay, level: 0.9, body: 1300, length: 0.035, pan: k % 2 == 0 ? -0.6 : 0.6) }
                air(at: t + Renderer.mark(s) + Renderer.quadDive * 0.55, before: 0.4, after: 0.55, 260, 1900, 500, level: 0.42)
            case .prints:
                for (k, c) in s.tiles.enumerated() { tap(at: t + c.delay, level: 1.5, pan: cos(Double(k) * 2.4) * 0.7) }
                tap(at: t + last, level: 1.8)
                if s.mark < s.duration { air(at: t + Renderer.mark(s) + Renderer.printDive * 0.55, before: 0.42, after: 0.5, 260, 1700, 450, level: 0.36) }
            case .gallery:
                let n = s.tiles.count + 1, m = Renderer.mark(s)
                // the moment the camera passes a picture
                for k in 0..<max(1, n - 1) { let e = (Double(k) + 1.1) / Double(n + 1), q = 1 - pow(1 - e, 1 / 1.75); air(at: t + q * m, before: 0.26, after: 0.34, 380, 1300, 300, level: 0.22, pan: k % 2 == 0 ? -0.9 : 0.9) }
            case .rewind:
                let m = Renderer.mark(s); air(at: t + m * 0.55, before: m * 0.5, after: m * 0.42, 240, 3600, 500, level: 0.62); weight(at: t + m, level: 1.2)
                // pictures rushing by, like cards along a finger
                var k = 0.0; for i in 0..<Int(m * 240) { let x = Double(i) / 240, r = Renderer.rewound(s, x); if r >= k + 1 { k = r.rounded(.down); tap(at: t + x, level: 0.5, body: 1900, length: 0.012, pan: Int(k) % 2 == 0 ? -0.4 : 0.4) } }
            case .map:
                let m = Renderer.mark(s); air(at: t + m * 0.6, before: m * 0.5, after: m * 0.45, 200, 760, 260, level: 0.26, pan: 0.5); tap(at: t + m - 0.1, level: 1.1, body: 700, length: 0.05); weight(at: t + m - 0.1, level: 0.6)
                air(at: s.end, before: 0.45, after: 0.4, 300, 2300, 600, level: 0.4)
            default: break
            }
            if let x = s.pop { tap(at: t + x, level: 1.5, body: 1100, length: 0.045); weight(at: t + x, level: 0.8, decay: 0.3) }
            if let c = s.cells.first, c.play == .stutter { for k in 0..<c.loops { weight(at: t + Double(k) * c.loop, level: 0.7, decay: 0.2) } }
        }
        for s in p.shots.dropFirst() {
            let t = s.start, h = max(0.18, s.transition.duration / 2), dx = s.transition.dx
            switch s.transition.kind {
            case .whip: air(at: t, before: h * 1.1, after: h * 1.3, 500, 3200, 700, level: 0.5, pan: -dx)
            case .slide: air(at: t, before: h, after: h * 1.4, 350, 1500, 350, level: 0.36, pan: -dx)
            case .push: air(at: t, before: h * 1.2, after: h * 1.3, 260, 2100, 500, level: 0.48)
            case .into: air(at: t, before: 0.95, after: 0.7, 160, 2600, 500, level: 0.9); weight(at: t, level: 1.5)
            case .flash: air(at: t, before: 0.02, after: 0.9, 3000, 5200, 900, level: 0.4); weight(at: t, level: 1.1)
            case .leak: air(at: t, before: h, after: h * 1.2, 700, 2400, 900, level: 0.17)
            case .focus, .depth: air(at: t, before: h, after: h, 300, 800, 300, level: 0.2)
            case .tiles: for k in 0..<4 { tap(at: t + s.transition.duration * (Double(k) / 4 - 0.5), level: 1.0, body: 1300, length: 0.035, pan: k == 0 || k == 3 ? -0.6 : 0.6) }
            case .strips: air(at: t, before: h, after: h * 1.3, 420, 2200, 420, level: 0.40, pan: -dx)
            case .spin: air(at: t, before: h * 1.1, after: h * 1.3, 320, 2600, 420, level: 0.48, pan: dx)
            case .glass: air(at: t, before: h, after: h, 1200, 3600, 1500, level: 0.16, pan: -dx)
            case .aperture: tap(at: t - h * 0.8, level: 1.2, body: 1800, length: 0.02); tap(at: t - h * 0.8 + 0.07, level: 0.8, body: 1500, length: 0.02); air(at: t, before: h * 0.8, after: h, 500, 1500, 500, level: 0.2)
            case .split: air(at: t, before: h, after: h * 1.4, 160, 1500, 300, level: 0.6); weight(at: t - h * 0.3, level: 1.2)
            case .dip: weight(at: t + h * 0.2, level: 0.7, from: 60, to: 38, decay: 0.6)
            default: break
            }
        }
        for ti in p.titles where ti.style == .hero { air(at: ti.start + 0.35, before: 0.35, after: 1.1, 400, 1700, 300, level: 0.4); if ti.behind { weight(at: ti.start + 0.12, level: 0.9) }; if ti.motion == .beat { for x in ti.steps { tap(at: ti.start + x, level: 1.1, body: 600, length: 0.05) } } }
        if let s = p.shots.last, s.layout == .wall { let a = s.start + Renderer.wallHold(s.duration), b = s.start + Renderer.wallText(s.duration); air(at: a + (b - a) * 0.35, before: (b - a) * 0.35, after: (b - a) * 0.75, 220, 1200, 160, level: 0.34) }
    }

    /// Decoded songs and cleaned voices, so that a small change to the film doesn't start from nothing.
    private final class Sound { let v: [[Float]]; init(_ v: [[Float]]) { self.v = v } }
    nonisolated(unsafe) private static let kept: NSCache<NSString, Sound> = { let c = NSCache<NSString, Sound>(); c.totalCostLimit = 400_000_000; return c }()
    private static func keep(_ k: String, _ make: () throws -> [[Float]]?) rethrows -> [[Float]]? {
        if let s = kept.object(forKey: k as NSString) { return s.v }
        guard let v = try make() else { return nil }
        kept.setObject(Sound(v), forKey: k as NSString, cost: v.reduce(0) { $0 + $1.count * 4 }); return v
    }

    private static func song(_ p: Project, _ n: Int) throws -> [[Float]] {
        let u = URL(fileURLWithPath: p.musicPath!)
        let s = try keep(u.path) { try AudioFile.decode(u, rate: rate, channels: 2) }!, len = s[0].count
        var o = [[Float]](repeating: [Float](repeating: 0, count: n), count: 2), at = 0.0
        let x = Int(0.045 * rate)
        for (k, e) in p.musicEdits.enumerated() {
            let d0 = Int(at * rate), s0 = Int(e.sourceStart * rate), count = Int(e.duration * rate)
            let lead = k > 0 ? x : 0, tail = k + 1 < p.musicEdits.count ? x : 0
            for i in -lead..<(count + tail) {
                let d = d0 + i, r = s0 + i
                guard d >= 0, d < n, r >= 0, r < len else { continue }
                var g: Float = 1
                if i < lead, k > 0 { g = sin(Float(i + lead) / Float(2 * lead) * .pi / 2) }
                if i > count - tail, tail > 0 { g = cos(Float(i - (count - tail)) / Float(2 * tail) * .pi / 2) }
                o[0][d] += s[0][r] * g; o[1][d] += s[1][r] * g
            }
            at += e.duration
        }
        return o
    }

    private static func haveVoice(_ c: Cell, _ s: Shot) -> Bool {
        let (x, y) = AssetStore.range(c, s.duration)
        return c.item.isLocal || AssetStore.haveClip(c.item, x, y) || AssetStore.exists("skim", c.item.id + ".mp4")
    }

    /// Original sound of a clip: rumble removed, and what is not a voice taken back.
    private static func voice(_ c: Cell, _ s: Shot, from a: Double, duration d: Double, final: Bool) -> [[Float]]? {
        let (x, y) = AssetStore.range(c, s.duration), good = final || c.item.isLocal || AssetStore.haveClip(c.item, x, y)
        return keep("\(c.item.id) \(a) \(d) \(good) \(s.sound > 0.6)") { load(c, s, x, y, from: a, duration: d, good: good) }
    }
    private static func load(_ c: Cell, _ s: Shot, _ x: Double, _ y: Double, from a: Double, duration d: Double, good: Bool) -> [[Float]]? {
        var v: [[Float]]?
        if good, let f = try? Fetch.clip(c.item, from: x, duration: y - x) {
            v = try? AudioFile.decode(f.url, rate: rate, channels: 2, from: max(0, a - f.start), duration: d)
        }
        if v == nil, let u = try? Fetch.skim(c.item) { v = try? AudioFile.decode(u, rate: rate, channels: 2, from: a, duration: d) }
        guard var v, !v[0].isEmpty else { return nil }
        // two-pole high-pass at 130 Hz
        let w = 2 * Double.pi * 130 / rate, al = sin(w) / (2 * 0.707), cw = cos(w), a0 = 1 + al
        if let bq = vDSP.Biquad(coefficients: [(1 + cw) / 2 / a0, -(1 + cw) / a0, (1 + cw) / 2 / a0, -2 * cw / a0, (1 - al) / a0], channelCount: 1, sectionCount: 1, ofType: Float.self) {
            var f = bq
            for i in v.indices { v[i] = f.apply(input: v[i]); f = vDSP.Biquad(coefficients: [(1 + cw) / 2 / a0, -(1 + cw) / a0, (1 + cw) / 2 / a0, -2 * cw / a0, (1 - al) / a0], channelCount: 1, sectionCount: 1, ofType: Float.self)! }
        }
        // waves and birds are the point of a clip like that; next to voices, everything else is noise
        return s.sound > 0.6 ? Voice.clean(v, rate: rate) : v
    }
}
