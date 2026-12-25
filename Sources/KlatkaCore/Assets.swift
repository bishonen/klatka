import Accelerate
import AVFoundation
import CoreImage
import CoreML
import Foundation
import Metal
import MetalKit
import Vision

// MARK: - Depth and subject matte

public enum Depth {
    static let model = try? Models.load("DepthAnythingV2SmallF16")
    static let lock = NSLock()
    static let ci = CIContext(options: [.cacheIntermediates: false])

    /// Relative depth, 1 = nearest. Computed once per picture and cached.
    static func map(_ m: MediaItem, image: () -> CGImage?) -> (px: [Float], w: Int, h: Int)? {
        let W = 518, H = 392
        let u = Catalog.cache.appendingPathComponent("depth/\(m.id).f16")
        if let d = try? Data(contentsOf: u), d.count == W * H * 2 {
            return (d.withUnsafeBytes { $0.bindMemory(to: Float16.self).map(Float.init) }, W, H)
        }
        guard let model, let img = image() else { return nil }
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, W, H, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        let c = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: W, height: H, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        c?.interpolationQuality = .high
        c?.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        CVPixelBufferUnlockBaseAddress(pb, [])
        lock.lock(); defer { lock.unlock() }
        guard let name = model.modelDescription.inputDescriptionsByName.keys.first,
              let f = try? MLDictionaryFeatureProvider(dictionary: [name: MLFeatureValue(pixelBuffer: pb)]),
              let r = try? model.prediction(from: f), let on = r.featureNames.first, let v = r.featureValue(for: on) else { return nil }
        var px = [Float](repeating: 0, count: W * H)
        if let b = v.imageBufferValue {
            CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
            let bpr = CVPixelBufferGetBytesPerRow(b), base = CVPixelBufferGetBaseAddress(b)!
            for y in 0..<H { let row = (base + y * bpr).assumingMemoryBound(to: Float16.self); for x in 0..<W { px[y * W + x] = Float(row[x]) } }
        } else if let a = v.multiArrayValue { for i in 0..<min(px.count, a.count) { px[i] = a[i].floatValue } }
        let s = px.sorted(), lo = s[s.count / 50], hi = s[s.count * 49 / 50]
        for i in px.indices { px[i] = max(0, min(1, (px[i] - lo) / max(1e-4, hi - lo))) }
        // grow near things by a pixel or two: silhouettes then move as one piece instead of tearing
        var g = px
        for y in 1..<H - 1 { for x in 1..<W - 1 { let i = y * W + x; g[i] = max(px[i], px[i - 1], px[i + 1], px[i - W], px[i + W]) } }
        let out = g.map { Float16($0) }
        try? out.withUnsafeBytes { Data($0) }.write(to: u)
        return (g, W, H)
    }

    /// Quick, rough cut-out: only good enough to judge where a title could stand.
    static func matte(_ m: MediaItem, image: () -> CGImage?) -> CGImage? {
        let u = Catalog.cache.appendingPathComponent("matte/\(m.id).png")
        if let i = ImageIOHelper.load(u, maxPixel: 2400) { return i }
        guard let img = image() else { return nil }
        let h = VNImageRequestHandler(cgImage: img, options: [:]), r = VNGenerateForegroundInstanceMaskRequest()
        try? h.perform([r])
        guard let o = r.results?.first, !o.allInstances.isEmpty, let pb = try? o.generateScaledMaskForImage(forInstances: o.allInstances, from: h) else { return nil }
        let c = CIImage(cvPixelBuffer: pb)
        guard let cg = ci.createCGImage(c, from: c.extent, format: .L8, colorSpace: CGColorSpace(name: CGColorSpace.linearGray)!) else { return nil }
        if let d = CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil) { CGImageDestinationAddImage(d, cg, nil); CGImageDestinationFinalize(d) }
        return cg
    }
}

// MARK: - Video frames

/// Delivers the frame of a clip for any source time. Fast when time moves forward.
public final class ClipReader: @unchecked Sendable {
    let url: URL
    /// Source time of the file's first frame.
    let offset: Double
    let turns: Int
    let hdr: Bool
    private let asset: AVURLAsset
    private var track: AVAssetTrack?
    private var reader: AVAssetReader?
    private var out: AVAssetReaderTrackOutput?
    private var frames: [(t: Double, pb: CVPixelBuffer)] = []
    private var ended = false
    /// Going backwards a longer piece is decoded at once and then shown from its end.
    private var cap = 10
    private let width: Int?
    private(set) var length = 0.0
    private let lock = NSLock()
    public var steady: Steady?
    /// Stored width / height.
    private(set) var shape = 1.7778

    init(url: URL, offset: Double, turns: Int, hdr: Bool, width: Int?) {
        self.url = url; self.offset = offset; self.turns = turns; self.hdr = hdr; self.width = width
        asset = AVURLAsset(url: url)
        let sem = DispatchSemaphore(value: 0)
        Task.detached { [asset] in
            let t = try? await asset.loadTracks(withMediaType: .video).first
            let d = (try? await asset.load(.duration).seconds) ?? 0
            if let n = try? await t?.load(.naturalSize), n.height > 0 { self.shape = n.width / n.height }
            self.track = t; self.length = d; sem.signal()
        }
        sem.wait()
    }

    private func start(at t: Double) {
        reader?.cancelReading(); frames = []; ended = false
        guard let track, let r = try? AVAssetReader(asset: asset) else { return }
        var s: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelBufferMetalCompatibilityKey as String: true]
        if let width, track.naturalSize.width > CGFloat(width) {
            s[kCVPixelBufferWidthKey as String] = width
            s[kCVPixelBufferHeightKey as String] = Int((Double(width) * track.naturalSize.height / track.naturalSize.width / 2).rounded()) * 2
        }
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: s)
        o.alwaysCopiesSampleData = false
        r.timeRange = CMTimeRange(start: CMTime(seconds: max(0, t), preferredTimescale: 90000), duration: .positiveInfinity)
        r.add(o); r.startReading(); reader = r; out = o
    }

    private func pull() {
        guard !ended, let sb = out?.copyNextSampleBuffer() else { ended = true; return }
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { return }
        frames.append((CMSampleBufferGetPresentationTimeStamp(sb).seconds, pb))
        if frames.count > cap { frames.removeFirst(frames.count - cap) }
    }

    /// Frames covering [source, source+span], at most `max`.
    func get(_ source: Double, span: Double = 0, max n: Int = 1) -> [CVPixelBuffer] {
        lock.lock(); defer { lock.unlock() }
        let t = Swift.max(0, Swift.min(source - offset, length - 0.001))
        if let f = frames.first, t < f.t - 0.02 {
            let rate = Double(track?.nominalFrameRate ?? 30), size = track?.naturalSize ?? CGSize(width: 1920, height: 1080), w = Swift.min(size.width, CGFloat(width ?? 100_000))
            let mb = Double(w * w * size.height / Swift.max(1, size.width)) * 3 / 1e6, piece = Swift.min(1.2, Swift.max(0.2, 500 / mb / Swift.max(24, rate)))
            // one step back out of many, or a jump to somewhere else?
            if f.t - t < 0.35 { cap = Int(piece * Swift.max(24, rate)) + 6; start(at: t - piece) } else { cap = 10; start(at: t) }
        } else if reader == nil || (frames.last.map { t > $0.t + 1.2 } ?? false) { cap = 10; start(at: t) }
        while !ended, (frames.last?.t ?? -1) < t + span { pull() }
        guard !frames.isEmpty else { return [] }
        var i = frames.lastIndex { $0.t <= t + 0.002 } ?? 0
        if n == 1 || span <= 0 { return [frames[i].pb] }
        var r: [CVPixelBuffer] = []
        while i < frames.count, frames[i].t <= t + span + 0.002 { r.append(frames[i].pb); i += 1 }
        if r.count <= n { return r }
        return (0..<n).map { r[$0 * (r.count - 1) / (n - 1)] }
    }
}

// MARK: - Store

final class PhotoAsset {
    let color: MTLTexture
    let full: Bool
    /// People and background apart, when the cut-out is clean.
    var layers: Layers?
    /// Smooth depth: red for the people, green for the background.
    var field: MTLTexture?
    var fieldPx: [Float] = [], fw = 0, fh = 0
    /// How suddenly the background's depth changes; limits how far it may move.
    var steep = 1.0
    init(color: MTLTexture, full: Bool) { self.color = color; self.full = full }
    func depthAt(_ x: Double, _ y: Double, front: Bool) -> Double {
        guard fw > 0 else { return 0.5 }
        let i = max(0, min(fh - 1, Int(y * Double(fh)))) * fw + max(0, min(fw - 1, Int(x * Double(fw))))
        return Double(fieldPx[2 * i + (front ? 0 : 1)])
    }
    var bytes: Int { color.allocatedSize + (layers.map { ($0.plate === color ? 0 : $0.plate.allocatedSize) + $0.front.allocatedSize } ?? 0) }
}

public final class AssetStore: @unchecked Sendable {
    let device: MTLDevice, queue: MTLCommandQueue
    let final: Bool
    let previewWidth: Int
    private let lock = NSLock()
    private var photos: [String: PhotoAsset] = [:], order: [String] = []
    private var busy: Set<String> = []
    private let cond = NSCondition()
    private var clips: [String: ClipReader] = [:], clipOrder: [String] = []
    private let warm = DispatchQueue(label: "klatka.warm", qos: .userInitiated, attributes: .concurrent)
    /// Called when better material arrives for something on screen.
    var onArrival: (() -> Void)?

    public init(device: MTLDevice, final: Bool, previewWidth: Int = 1920) {
        self.device = device; self.final = final; self.previewWidth = previewWidth
        queue = device.makeCommandQueue()!
        lab = LayerLab(device)
    }

    static func exists(_ dir: String, _ name: String) -> Bool { FileManager.default.fileExists(atPath: Catalog.cache.appendingPathComponent("\(dir)/\(name)").path) }

    func texture(_ img: CGImage, mips: Bool = true, gray: Bool = false) -> MTLTexture? {
        let w = img.width, h = img.height
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: gray ? .r8Unorm : .rgba8Unorm_srgb, width: w, height: h, mipmapped: mips)
        d.usage = [.shaderRead]; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        let bpr = w * (gray ? 1 : 4)
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bpr * h, alignment: 64); defer { buf.deallocate() }
        guard let c = CGContext(data: buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: gray ? CGColorSpace(name: CGColorSpace.linearGray)! : CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .none
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: buf, bytesPerRow: bpr)
        if mips, let cb = queue.makeCommandBuffer(), let b = cb.makeBlitCommandEncoder() { b.generateMipmaps(for: t); b.endEncoding(); cb.commit(); cb.waitUntilCompleted() }
        return t
    }

    private let lab: LayerLab?

    private func loadPhoto(_ m: MediaItem, layered: Bool, best: Bool) -> PhotoAsset? {
        autoreleasepool {
            let ori = ImageIOHelper.previewOrientation(m)
            let ext = m.isRaw ? "jpg" : (m.path as NSString).pathExtension.lowercased()
            let useBig = best || Self.exists("big", m.id + "." + ext)
            guard let u = try? (useBig ? Fetch.big(m) : Fetch.mid(m)), let img = ImageIOHelper.load(u, maxPixel: final ? 6600 : 2560, orientation: ori), let t = texture(img) else { return nil }
            let a = PhotoAsset(color: t, full: useBig)
            guard layered else { return a }
            // cut-outs are always made from the original, whatever size is shown
            let whole = { () -> CGImage? in self.final ? img : (try? Fetch.big(m)).flatMap { ImageIOHelper.load($0, maxPixel: 6600, orientation: ori) } ?? img }
            let small = { () -> CGImage? in img.width > 1800 ? ImageIOHelper.load(u, maxPixel: 1600, orientation: ori) : img }
            var out = a, mt: CGImage?
            if let (g, info) = Cutout.matte(m, image: whole), info.score >= Cutout.usable, let p = Cutout.plate(m, matte: g, image: small),
               let tm = texture(g, mips: false, gray: true), let tf = Cutout.fill(p, matte: g, device: device),
               let l = lab?.build(color: t, matte: tm, fill: tf, info: info, limit: final ? 4800 : 2560) {
                out = PhotoAsset(color: l.plate, full: useBig); out.layers = l; mt = g
            }
            // without a clean cut-out people stay put; a landscape may still breathe
            if mt != nil || (Cutout.info(m)?.faces ?? 1) == 0, let d = Depth.map(m, image: small) {
                let f = Cutout.fields(d, matte: mt)
                let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg32Float, width: f.w, height: f.h, mipmapped: false)
                td.usage = [.shaderRead]; td.storageMode = .shared
                if let x = device.makeTexture(descriptor: td) {
                    f.px.withUnsafeBytes { x.replace(region: MTLRegionMake2D(0, 0, f.w, f.h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: f.w * 8) }
                    out.field = x; out.fieldPx = f.px; out.fw = f.w; out.fh = f.h; out.steep = f.steep
                }
            }
            return out
        }
    }

    /// Blocks until the picture is there.
    func photo(_ m: MediaItem, layered: Bool) -> PhotoAsset? {
        let key = m.id + (layered ? "L" : "")
        cond.lock()
        while busy.contains(key) { cond.wait() }
        if let p = photos[key] { touch(key); cond.unlock(); return p }
        busy.insert(key); cond.unlock()
        let p = loadPhoto(m, layered: layered, best: final)
        cond.lock()
        busy.remove(key)
        if let p { photos[key] = p; touch(key) }
        var sum = photos.values.reduce(0) { $0 + $1.bytes }
        while sum > (final ? 5_000_000_000 : 2_200_000_000), order.count > 4 { let k = order.removeFirst(); sum -= photos[k]?.bytes ?? 0; photos[k] = nil }
        cond.broadcast(); cond.unlock()
        return p
    }
    /// Takes a picture apart ahead of time.
    public func warmUp(_ m: MediaItem) { _ = photo(m, layered: true) }
    private func touch(_ k: String) { order.removeAll { $0 == k }; order.append(k) }

    func photoIfReady(_ m: MediaItem, layered: Bool) -> PhotoAsset? {
        cond.lock(); defer { cond.unlock() }
        return photos[m.id + (layered ? "L" : "")]
    }

    private func key(_ s: Shot, _ i: Int) -> String { "\(s.id)#\(i)#\(s.cells[i].item.id)#\(Int(s.cells[i].sourceIn * 10))" }

    public static func range(_ c: Cell, _ d: Double) -> (Double, Double) {
        let (a, b) = c.reach(d)
        return (max(0, a), max(a + 0.5, b))
    }

    public func clip(_ s: Shot, _ i: Int, wait: Bool) -> ClipReader? {
        let k = key(s, i)
        lock.lock()
        if let r = clips[k] { clipOrder.removeAll { $0 == k }; clipOrder.append(k); lock.unlock(); return r }
        lock.unlock()
        guard wait else { return nil }
        let c = s.cells[i], m = c.item, (a, b) = Self.range(c, s.duration)
        var r: ClipReader?
        let turns = ((m.orientation / 90) % 4 + 4) % 4
        if final || m.isLocal || Self.haveClip(m, a, b) {
            if let f = try? Fetch.clip(m, from: a, duration: b - a) { r = ClipReader(url: f.url, offset: f.start, turns: turns, hdr: m.hdr, width: final ? nil : previewWidth) }
        }
        // the little copy is there long before the original
        if r == nil, let u = try? Fetch.skim(m) { r = ClipReader(url: u, offset: 0, turns: 0, hdr: false, width: nil) }
        guard let r else { return nil }
        if c.steady { r.steady = Steady.path(r.url, from: max(0, a - r.offset), to: b - r.offset + 0.1) }
        lock.lock()
        clips[k] = r; clipOrder.append(k)
        while clipOrder.count > 14 { clips[clipOrder.removeFirst()] = nil }
        lock.unlock()
        return r
    }

    public static func haveClip(_ m: MediaItem, _ a: Double, _ b: Double) -> Bool {
        let x = max(0, (a - 0.6).rounded(.down)), y = min(m.duration, (b + 0.6).rounded(.up))
        return exists("clips", "\(m.id)_\(Int(x))_\(Int(y.rounded(.up))).mp4")
    }

    /// Downloads what a project needs in final quality.
    /// Returns what could not be fetched.
    @discardableResult
    public static func fetchAll(_ p: Project, progress: @escaping (Int, Int) -> Void, cancelled: @escaping () -> Bool = { false }) -> [String] {
        var jobs: [() throws -> Void] = [], seen = Set<String>()
        for s in p.shots {
            for c in s.cells {
            if c.item.kind == .photo { for m in [c.item] + c.burst where seen.insert(m.id).inserted { jobs.append { _ = try Fetch.big(m) } } }
            else { let (a, b) = range(c, s.duration); if !seen.insert("\(c.item.id)_\(Int(a))_\(Int(b))").inserted { continue }; jobs.append { _ = try Fetch.clip(c.item, from: a, duration: b - a) } }
            }
            for x in s.tiles where seen.insert("t" + x.item.id).inserted { jobs.append { _ = x.item.kind == .photo ? try Fetch.mid(x.item) : try Fetch.skim(x.item) } }
        }
        let l = NSLock(); var n = 0, bad: [String] = []
        let q = OperationQueue(); q.maxConcurrentOperationCount = 4
        for j in jobs { q.addOperation {
            if cancelled() { return }
            do { try j() } catch { l.lock(); bad.append("\(error)"); l.unlock() }
            l.lock(); n += 1; let c = n; l.unlock(); progress(c, jobs.count)
        } }
        q.waitUntilAllOperationsAreFinished()
        return bad
    }

    // Newest wish first: what someone looks at now matters more than what they flew over a moment ago.
    private var wishes: [(key: String, work: () -> Void)] = [], wished = Set<String>(), working = 0
    private let wishLock = NSLock()
    private func wish(_ key: String, _ work: @escaping () -> Void) {
        wishLock.lock(); defer { wishLock.unlock() }
        guard wished.insert(key).inserted else {
            if let i = wishes.firstIndex(where: { $0.key == key }), i < wishes.count - 1 { wishes.append(wishes.remove(at: i)) }
            return
        }
        wishes.append((key, work))
        if wishes.count > 40 { wished.remove(wishes.removeFirst().key) }      // asked for again when it is needed after all
        guard working < 4 else { return }
        working += 1
        warm.async { [self] in
            while true {
                wishLock.lock()
                guard let w = wishes.popLast() else { working -= 1; wishLock.unlock(); return }
                wishLock.unlock()
                w.work()
                wishLock.lock(); wished.remove(w.key); wishLock.unlock()
            }
        }
    }

    /// Gets the coming shots ready so playback never waits.
    func prepare(_ p: Project, from t: Double, ahead: Double) {
        guard let i0 = p.shotIndex(at: t) else { return }
        // in the second half of a transition the shot before is still visible
        let s0 = p.shots[i0], back = i0 > 0 && t - s0.start < max(s0.transition.kind == .cut ? 0 : s0.transition.duration / 2, s0.covers)
        // what comes first is asked for last, and so done first
        for i in ((back ? i0 - 1 : i0)..<p.shots.count).prefix(while: { p.shots[$0].start < t + ahead }).reversed() {
            let s = p.shots[i]
            if !s.tiles.isEmpty, walls[s.id] == nil { wish("wall" + s.id.uuidString) { [self] in _ = wall(s, aspect: p.aspect, wait: true) } }
            if s.layout == .map { WorldMap.prepare(s, aspect: p.aspect, store: self); continue }
            for (k, c) in s.cells.enumerated() {
                if c.item.kind == .photo {
                    let deep = c.burst.isEmpty && (c.parallax > 0 || s.pop != nil || Renderer.needsMatte(p, s))
                    for m in [c.item] + c.burst where photoIfReady(m, layered: deep) == nil {
                        // the plain picture is there at once, its layers follow
                        if deep, !final, Cutout.info(m) == nil {
                            if photoIfReady(m, layered: false) == nil { wish(m.id) { [self] in _ = photo(m, layered: false); onArrival?() } }
                            slow(m)
                        } else { wish(m.id + (deep ? "L" : "")) { [self] in _ = photo(m, layered: deep); onArrival?() } }
                    }
                } else if clip(s, k, wait: false) == nil {
                    wish(key(s, k)) { [self] in if clip(s, k, wait: false) == nil, let r = clip(s, k, wait: true) { _ = r.get(max(0, c.sourceTime(-0.4, s.duration))); onArrival?() } }
                }
            }
        }
    }
    /// Cutting out takes seconds; one at a time, never in the way of anything else.
    private let cutting = DispatchQueue(label: "klatka.cutting", qos: .utility)
    private var queued = Set<String>()
    private func slow(_ m: MediaItem) {
        wishLock.lock(); let new = queued.count < 3 && queued.insert(m.id).inserted; wishLock.unlock()
        guard new else { return }
        cutting.async { [self] in
            _ = photo(m, layered: true); onArrival?()
            wishLock.lock(); queued.remove(m.id); wishLock.unlock()
        }
    }

    // MARK: The picture wall

    private var walls: [UUID: (key: String, tex: MTLTexture)] = [:], wallBusy = Set<UUID>()
    static func grid(_ s: Shot) -> Int { if s.layout != .wall { return max(1, Int(Double(s.tiles.count + 1).squareRoot().rounded(.up))) }; let n = Int(Double(s.tiles.count + 1).squareRoot()); return max(1, n % 2 == 0 ? n - 1 : n) }

    /// All pictures of a wall in one texture, in the order they were taken, the final one in the middle.
    func wall(_ s: Shot, aspect A: Double, wait: Bool) -> MTLTexture? {
        let key = ([s.cells[0]] + s.tiles).map { $0.item.id + "\(Int($0.sourceIn * 4))" }.joined() + "\(A)\(s.layout)"
        cond.lock()
        while wait, wallBusy.contains(s.id) { cond.wait() }
        if let w = walls[s.id], w.key == key { cond.unlock(); return w.tex }
        if wallBusy.contains(s.id) { cond.unlock(); return nil }
        wallBusy.insert(s.id); cond.unlock()
        let work = { [self] in
            let t = buildWall(s, aspect: A)
            cond.lock(); if let t { walls[s.id] = (key, t) }; wallBusy.remove(s.id); cond.broadcast(); cond.unlock()
            onArrival?()
        }
        if wait { work(); cond.lock(); defer { cond.unlock() }; return walls[s.id]?.tex }
        warm.async(execute: work); return nil
    }

    private func buildWall(_ s: Shot, aspect A: Double) -> MTLTexture? {
        let g = Self.grid(s), big = final ? 8192 : 4096
        let W = (A >= 1 ? big : Int(Double(big) * A)) / g * g, H = (A >= 1 ? Int(Double(big) / A) : big) / g * g, w = W / g, h = H / g
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // the wall keeps its last picture in the middle, everything else shows it last
        var cells = Array(s.tiles.prefix(g * g - 1)); cells.insert(s.cells[0], at: s.layout == .wall ? min(cells.count, (g * g - 1) / 2) : cells.count)
        let l = NSLock(); var parts: [Int: CGImage] = [:]
        DispatchQueue.concurrentPerform(iterations: cells.count) { i in autoreleasepool {
            let x = cells[i]
            guard let img = Self.small(x, max(w, h) * 3 / 2) else { return }
            let a = Double(img.width) / Double(img.height), f = x.to, k = Renderer.crop(Framing(cx: f.cx, cy: f.cy, zoom: 1), aspect: a, cell: A)
            let r = CGRect(x: (k.0 - k.2 / 2) * Double(img.width), y: (k.1 - k.3 / 2) * Double(img.height), width: k.2 * Double(img.width), height: k.3 * Double(img.height)).integral
            guard let part = img.cropping(to: r) else { return }
            l.lock(); defer { l.unlock() }
            c.interpolationQuality = .high
            c.draw(part, in: CGRect(x: (i % g) * w, y: H - (i / g + 1) * h, width: w, height: h))
            parts[i] = part
        } }
        // a picture that can't be read must not leave a black hole
        for i in cells.indices where parts[i] == nil { if let p = (1..<max(2, cells.count)).lazy.compactMap({ parts[i + $0] ?? parts[i - $0] }).first { c.draw(p, in: CGRect(x: (i % g) * w, y: H - (i / g + 1) * h, width: w, height: h)) } }
        return c.makeImage().flatMap { texture($0) }
    }

    /// A small upright picture of what a cell shows.
    static func small(_ x: Cell, _ px: Int) -> CGImage? {
        if x.item.kind == .photo { return (try? Fetch.mid(x.item)).flatMap { ImageIOHelper.load($0, maxPixel: px, orientation: ImageIOHelper.previewOrientation(x.item)) } }
        guard let u = try? Fetch.skim(x.item) else { return nil }
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: u)); g.maximumSize = CGSize(width: px, height: px)
        g.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600); g.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
        nonisolated(unsafe) var out: CGImage?; let sem = DispatchSemaphore(value: 0)
        g.generateCGImageAsynchronously(for: CMTime(seconds: x.sourceIn + 0.4, preferredTimescale: 600)) { i, _, _ in out = i; sem.signal() }
        sem.wait()
        return out
    }

    func reset() { lock.lock(); clips = [:]; clipOrder = []; lock.unlock() }
}
