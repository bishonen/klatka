import Accelerate
import AVFoundation
import CoreImage
import Foundation
import SoundAnalysis
import Vision

public enum Analyzer {
    static let ci = CIContext(options: [.cacheIntermediates: false])
    static let threadSmile = "klatka.smile"

    static func smileDetector() -> CIDetector? {
        if let d = Thread.current.threadDictionary[threadSmile] as? CIDetector { return d }
        let d = CIDetector(ofType: CIDetectorTypeFace, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyLow])
        Thread.current.threadDictionary[threadSmile] = d
        return d
    }

    // MARK: Pictures

    public static func look(_ img: CGImage) -> Look {
        var l = Look()
        let h = VNImageRequestHandler(cgImage: img, options: [:])
        let aes = VNCalculateImageAestheticsScoresRequest(), face = VNDetectFaceCaptureQualityRequest(), cls = VNClassifyImageRequest()
        let sal = VNGenerateAttentionBasedSaliencyImageRequest(), hum = VNDetectHumanRectanglesRequest()
        hum.upperBodyOnly = false
        for r in [aes, face, cls, sal, hum] as [VNRequest] { try? h.perform([r]) }
        if let a = aes.results?.first { l.aesthetic = Double(a.overallScore); l.utility = a.isUtility }
        func box(_ r: CGRect) -> Box { .init(x: r.minX, y: 1 - r.maxY, w: r.width, h: r.height) }
        for f in (face.results ?? []).sorted(by: { $0.boundingBox.width > $1.boundingBox.width }).prefix(12) {
            let b = box(f.boundingBox)
            l.faces.append(.init(x: b.x, y: b.y, w: b.w, h: b.h, quality: Double(f.faceCaptureQuality ?? 0), smile: false, eyesOpen: true, yaw: f.yaw?.doubleValue ?? 0))
        }
        for i in l.faces.indices.prefix(4) where l.faces[i].w * Double(img.width) > 48 {
            let f = l.faces[i], W = Double(img.width), H = Double(img.height)
            let r = CGRect(x: (f.x - f.w * 0.4) * W, y: (f.y - f.h * 0.4) * H, width: f.w * 1.8 * W, height: f.h * 1.8 * H).intersection(CGRect(x: 0, y: 0, width: W, height: H))
            if let crop = img.cropping(to: r), let d = smileDetector() {
                let k = min(1, 240 / Double(crop.width))
                let ci = CIImage(cgImage: crop).transformed(by: .init(scaleX: k, y: k))
                if let q = d.features(in: ci, options: [CIDetectorSmile: true, CIDetectorEyeBlink: true]).first as? CIFaceFeature {
                    l.faces[i].smile = q.hasSmile
                    l.faces[i].eyesOpen = !(q.leftEyeClosed && q.rightEyeClosed)
                }
            }
        }
        for c in (cls.results ?? []).filter({ $0.confidence > 0.12 }).sorted(by: { $0.confidence > $1.confidence }).prefix(14) {
            l.labels[c.identifier] = (Double(c.confidence) * 100).rounded() / 100
        }
        l.people = hum.results?.filter { $0.confidence > 0.5 }.count ?? 0
        // where the eye goes: faces first, then people, then whatever is salient
        if let f0 = l.faces.first, f0.area > 0.0012 {
            l.focus = l.faces.filter { $0.area > f0.area * 0.3 }.map { Box(x: $0.x, y: $0.y, w: $0.w, h: $0.h) }.reduce(Box(x: f0.x, y: f0.y, w: f0.w, h: f0.h)) { $0.union($1) }
        } else if let p = hum.results?.filter({ $0.confidence > 0.5 }).max(by: { $0.boundingBox.width < $1.boundingBox.width }) {
            let b = box(p.boundingBox); l.focus = Box(x: b.x, y: b.y, w: b.w, h: b.h * 0.6)
        } else if let s = sal.results?.first?.salientObjects?.max(by: { $0.confidence < $1.confidence }) {
            l.focus = box(s.boundingBox)
        }
        stats(img, &l)
        return l
    }

    /// Exposure, colour and sharpness from a small copy.
    static func stats(_ img: CGImage, _ l: inout Look) {
        let W = 192, H = max(32, Int(192 * Double(img.height) / Double(img.width)))
        var px = [UInt8](repeating: 0, count: W * H * 4)
        px.withUnsafeMutableBytes { p in
            let c = CGContext(data: p.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            c?.interpolationQuality = .medium
            c?.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        }
        var r = 0.0, g = 0.0, b = 0.0, sat = 0.0, y2 = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            let R = Double(px[i]) / 255, G = Double(px[i + 1]) / 255, B = Double(px[i + 2]) / 255
            r += R; g += G; b += B
            let mx = max(R, G, B), mn = min(R, G, B)
            sat += mx > 0 ? (mx - mn) / mx : 0
            let y = 0.2126 * R + 0.7152 * G + 0.0722 * B; y2 += y * y
        }
        let n = Double(W * H)
        l.rgb = [r / n, g / n, b / n]
        l.luma = 0.2126 * l.rgb[0] + 0.7152 * l.rgb[1] + 0.0722 * l.rgb[2]
        l.contrast = sqrt(max(0, y2 / n - l.luma * l.luma)); l.saturation = sat / n
        // sharpness where it matters: variance of the Laplacian inside the focus box, at native preview resolution
        let F = l.focus
        let fr = CGRect(x: max(0, F.x) * Double(img.width), y: max(0, F.y) * Double(img.height), width: max(0.12, F.w) * Double(img.width), height: max(0.12, F.h) * Double(img.height))
            .intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height))
        if fr.width > 24, fr.height > 24, let c = img.cropping(to: fr) {
            let w = min(320, c.width), hh = max(16, c.height * w / max(1, c.width))
            var g8 = [UInt8](repeating: 0, count: w * hh)
            g8.withUnsafeMutableBytes { p in
                let k = CGContext(data: p.baseAddress, width: w, height: hh, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
                k?.interpolationQuality = .none
                k?.draw(c, in: CGRect(x: 0, y: 0, width: w, height: hh))
            }
            var s = 0.0, s2 = 0.0, m = 0.0
            for y in 1..<hh - 1 { for x in 1..<w - 1 {
                let i = y * w + x
                let v = 4 * Double(g8[i]) - Double(g8[i - 1]) - Double(g8[i + 1]) - Double(g8[i - w]) - Double(g8[i + w])
                s += v; s2 += v * v; m += 1
            }}
            let v = s2 / max(1, m) - pow(s / max(1, m), 2)
            l.sharpness = min(1, max(0, (log10(v + 1) - 1.0) / 2.0))
        }
    }

    public static func photo(_ url: URL, orientation: Int?) throws -> (Analysis, [Float]) {
        guard let img = ImageIOHelper.load(url, maxPixel: 1600, orientation: orientation) else { throw KlatkaError("Unreadable picture") }
        var a = Analysis()
        a.look = look(img)
        return (a, Sight.shared?.embed(img) ?? [])
    }

    // MARK: Video

    /// Walks the skim once: a look per second, motion between neighbouring frames, and the soundtrack.
    public static func video(_ url: URL, duration: Double) throws -> (Analysis, [Float]) {
        let asset = AVURLAsset(url: url)
        let sem = DispatchSemaphore(value: 0)
        var track: AVAssetTrack?
        Task.detached { track = try? await asset.loadTracks(withMediaType: .video).first; sem.signal() }
        sem.wait()
        guard let track else { throw KlatkaError("No picture in the video") }
        let rd = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        out.alwaysCopiesSampleData = false
        rd.add(out); rd.startReading()

        let step = max(1.0, duration / 150)
        var next = 0.0
        var moments: [VideoMoment] = [], embs: [[Float]] = []
        var prev: (t: Double, g: [Float])?
        struct Mv { var t: Double; var dx: Double; var dy: Double; var res: Double; var dt: Double }
        var moves: [Mv] = []
        let gw = 64, gh = 36
        while let sb = out.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
            let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
            let g = tiny(pb, gw, gh)
            if let p = prev {
                let (dx, dy, res) = shift(p.g, g, gw, gh)
                moves.append(.init(t: t, dx: dx, dy: dy, res: res, dt: max(0.01, t - p.t)))
            }
            prev = (t, g)
            if t >= next {
                next = t + step - 0.05
                let c = CIImage(cvPixelBuffer: pb)
                if let img = ci.createCGImage(c, from: c.extent) {
                    moments.append(.init(time: t, look: look(img)))
                    embs.append(Sight.shared?.embed(img) ?? [])
                }
            }
        }
        for i in moments.indices {
            let t = moments[i].time
            let near = moves.filter { abs($0.t - t) <= max(0.6, step * 0.6) }
            guard !near.isEmpty else { continue }
            let n = Double(near.count)
            let vx = near.map { $0.dx / $0.dt }, vy = near.map { $0.dy / $0.dt }
            let mx = vx.reduce(0, +) / n, my = vy.reduce(0, +) / n
            moments[i].panX = mx; moments[i].panY = my
            moments[i].shake = sqrt(zip(vx, vy).map { pow($0 - mx, 2) + pow($1 - my, 2) }.reduce(0, +) / n)
            moments[i].motion = min(1, near.map { $0.res / min(1, max(0.15, $0.dt)) }.reduce(0, +) / n * 3.2)
        }
        sound(url, &moments)
        var a = Analysis()
        a.moments = moments
        // the video as a whole: its best second
        if let b = moments.indices.max(by: { moments[$0].look.aesthetic < moments[$1].look.aesthetic }) { a.look = moments[b].look }
        return (a, embs.flatMap { $0 })
    }

    static func tiny(_ pb: CVPixelBuffer, _ w: Int, _ h: Int) -> [Float] {
        CVPixelBufferLockBaseAddress(pb, .readOnly); defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let W = CVPixelBufferGetWidth(pb), H = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
        guard let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) else { return [Float](repeating: 0, count: w * h) }
        var o = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            let x0 = x * W / w, x1 = max(x0 + 1, (x + 1) * W / w), y0 = y * H / h, y1 = max(y0 + 1, (y + 1) * H / h)
            var s = 0, n = 0
            var yy = y0
            while yy < y1 { var xx = x0; while xx < x1 { let p = base + yy * bpr + xx * 4; s += Int(p[0]) + 2 * Int(p[1]) + Int(p[2]); n += 4; xx += 3 }; yy += 3 }
            o[y * w + x] = Float(s) / Float(max(1, n)) / 255
        }}
        return o
    }

    /// Global translation by exhaustive search with sub-pixel refinement; what is left over is subject movement.
    static func shift(_ a: [Float], _ b: [Float], _ w: Int, _ h: Int) -> (Double, Double, Double) {
        let R = 7
        var cost = [[Float]](repeating: [Float](repeating: .infinity, count: 2 * R + 1), count: 2 * R + 1)
        var best = (Float.infinity, 0, 0)
        for dy in -R...R { for dx in -R...R {
            var s: Float = 0, n: Float = 0
            var y = max(0, dy)
            while y < min(h, h + dy) {
                var x = max(0, dx)
                while x < min(w, w + dx) { s += abs(b[y * w + x] - a[(y - dy) * w + x - dx]); n += 1; x += 2 }
                y += 2
            }
            let c = s / max(1, n) + 0.0004 * Float(abs(dx) + abs(dy))
            cost[dy + R][dx + R] = c
            if c < best.0 { best = (c, dx, dy) }
        }}
        func sub(_ l: Float, _ m: Float, _ r: Float) -> Double { let d = l - 2 * m + r; return d > 1e-6 && l.isFinite && r.isFinite ? Double(0.5 * (l - r) / d) : 0 }
        let (dx, dy) = (best.1, best.2)
        let sx = abs(dx) < R ? sub(cost[dy + R][dx + R - 1], best.0, cost[dy + R][dx + R + 1]) : 0
        let sy = abs(dy) < R ? sub(cost[dy + R - 1][dx + R], best.0, cost[dy + R + 1][dx + R]) : 0
        return ((Double(dx) + sx) / Double(w), (Double(dy) + sy) / Double(h), Double(best.0))
    }

    static let soundGroups: [String: String] = [
        "laughter": "laughter", "baby_laughter": "laughter", "giggling": "laughter", "belly_laugh": "laughter", "chuckle_chortle": "laughter", "snicker": "laughter",
        "speech": "speech", "whispering": "speech", "shout": "shout", "yell": "shout", "children_shouting": "shout", "screaming": "shout",
        "singing": "singing", "choir_singing": "singing", "humming": "singing", "cheering": "cheering", "applause": "cheering", "clapping": "cheering",
        "crowd": "crowd", "chatter": "crowd", "babble": "crowd", "music": "music", "sea_waves": "water", "stream_burbling": "water", "waterfall": "water", "water": "water", "splashing": "water",
        "wind": "wind", "wind_noise_microphone": "wind", "baby_crying": "crying", "crying_sobbing": "crying", "fireworks": "fireworks", "bird_chirp_tweet": "birds",
    ]

    final class Sounds: NSObject, SNResultsObserving {
        var r: [(Double, [String: Double])] = []
        func request(_ request: SNRequest, didProduce result: SNResult) {
            guard let c = result as? SNClassificationResult else { return }
            var d: [String: Double] = [:]
            for k in c.classifications.prefix(12) where k.confidence > 0.2 { if let g = Analyzer.soundGroups[k.identifier] { d[g] = max(d[g] ?? 0, k.confidence) } }
            r.append((c.timeRange.start.seconds + c.timeRange.duration.seconds / 2, d))
        }
    }

    static func sound(_ url: URL, _ m: inout [VideoMoment]) {
        guard !m.isEmpty, let x = try? AudioFile.decode(url, rate: 16000, channels: 1)[0], x.count > 16000 else { return }
        for i in m.indices {
            let a = max(0, Int((m[i].time - 0.5) * 16000)), b = min(x.count, a + 16000)
            if a < b { m[i].loudness = 20 * log10(Double(x.withUnsafeBufferPointer { vDSP.rootMeanSquare(UnsafeBufferPointer(rebasing: $0[a..<b])) }) + 1e-5) }
        }
        guard let an = try? SNAudioFileAnalyzer(url: url), let rq = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return }
        rq.windowDuration = CMTime(seconds: 1.5, preferredTimescale: 16000); rq.overlapFactor = 0.4
        let o = Sounds()
        try? an.add(rq, withObserver: o); an.analyze()
        for i in m.indices { for (t, d) in o.r where abs(t - m[i].time) < 0.9 { for (k, v) in d { m[i].sounds[k] = max(m[i].sounds[k] ?? 0, (v * 100).rounded() / 100) } } }
    }

    /// Only what the picture shows, for something an older model has seen. Copies that weren't on this Mac before don't stay.
    static func again(_ m: MediaItem, _ a: Analysis) throws -> [Float]? {
        let photo = m.kind == .photo, had = AssetStore.exists(photo ? "mid" : "skim", m.id + (photo ? ".jpg" : ".mp4")), u = photo ? try Fetch.mid(m) : try Fetch.skim(m)
        defer { if !had, u.path.hasPrefix(Catalog.cache.path) { try? FileManager.default.removeItem(at: u) } }
        if photo {
            guard let img = ImageIOHelper.load(u, maxPixel: 1600, orientation: ImageIOHelper.previewOrientation(m)) else { throw KlatkaError("Unreadable picture") }
            return Sight.shared?.embed(img) ?? []
        }
        let rd = try AVAssetReader(asset: AVURLAsset(url: u)), sem = DispatchSemaphore(value: 0); var track: AVAssetTrack?
        Task.detached { track = try? await rd.asset.loadTracks(withMediaType: .video).first; sem.signal() }; sem.wait()
        guard let track else { throw KlatkaError("No picture in the video") }
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]); out.alwaysCopiesSampleData = false
        rd.add(out); rd.startReading(); var all: [Float] = [], k = 0
        while k < a.moments.count, let sb = out.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sb), CMSampleBufferGetPresentationTimeStamp(sb).seconds >= a.moments[k].time - 0.002 else { continue }
            let c = CIImage(cvPixelBuffer: pb); guard let img = ci.createCGImage(c, from: c.extent) else { throw KlatkaError("Unreadable picture") }
            all += Sight.shared?.embed(img) ?? []; k += 1
        }
        // a new copy may end one picture earlier than the one before
        while k > 0, k < a.moments.count, a.moments.count - k <= 2, all.count == k * Sight.size { all += all.suffix(Sight.size); k += 1 }
        guard all.count == a.moments.count * Sight.size else { return nil }
        return all
    }

    // MARK: Batch

    /// Fetches and analyses everything not seen before.
    public static func run(_ items: [MediaItem], catalog: Catalog, workers: Int = 8, progress: @escaping (Int, Int, String) -> Void, cancelled: @escaping () -> Bool = { false }) {
        let done = catalog.analysedIDs()
        let todo = items.filter { !done.contains($0.id) }
        let total = todo.count
        guard total > 0 else { return }
        let lock = NSLock()
        var i = 0, n = 0
        let g = DispatchGroup()
        for _ in 0..<min(workers, total) {
            let th = Thread {
                while !cancelled() {
                    lock.lock(); let k = i; i += 1; lock.unlock()
                    if k >= total { break }
                    autoreleasepool {
                        let m = todo[k]
                        do {
                            let old = catalog.older(m.id)
                            // a copy that no longer fits what was seen before is looked at from the start
                            let same = try old.flatMap { o in try again(m, o).map { (o, $0) } }
                            let (a, e) = try same ?? (m.kind == .photo
                                ? photo(Fetch.mid(m), orientation: ImageIOHelper.previewOrientation(m))
                                : video(Fetch.skim(m), duration: m.duration))
                            catalog.setAnalysis(m.id, a, embedding: e)
                        } catch {
                            // remember failures too, so one broken file doesn't get retried forever; network errors are retried
                            if (error as? KlatkaError)?.description.hasPrefix("NAS:") ?? false || "\(error)".contains("Unreadable") || "\(error)".contains("No picture") || "\(error)".contains("matches no streams") { catalog.setAnalysis(m.id, { var a = Analysis(); a.look.utility = true; a.look.aesthetic = -1; return a }(), embedding: []) }
                            FileHandle.standardError.write(Data("skip \(m.path): \(error)\n".utf8))
                        }
                        lock.lock(); n += 1; let c = n; lock.unlock()
                        progress(c, total, m.name)
                    }
                }
                g.leave()
            }
            th.stackSize = 8 << 20
            g.enter(); th.start()
        }
        g.wait()
    }
}
