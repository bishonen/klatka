import Accelerate
import CoreGraphics
import CoreImage
import CoreML
import Foundation
import ImageIO
import Metal
import MetalPerformanceShaders
import Vision

/// Separates the people of a still from what is behind them, down to single hairs, and fills in the background they hide.
/// Everything runs on this Mac and is kept, so a picture is only ever cut out once.
public enum Cutout {
    static let version = 6
    static let N = 2048
    static let matting = try? Models.load("BiRefNetHRMatting", units: .cpuAndGPU)
    static let filler = try? Models.load("LaMa")
    /// The networks need a few GB; one picture at a time.
    static let gate = NSLock()
    /// … also when the editor and an export run side by side: without memory Metal doesn't fail, it aborts the whole program.
    private static func alone<T>(_ f: () throws -> T) rethrows -> T {
        let fd = open(dir.appendingPathComponent(".turn").path, O_CREAT | O_RDWR, 0o644)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
        return try f()
    }
    static let dir: URL = {
        let u = Catalog.cache.appendingPathComponent("cut"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u
    }()

    public struct Info: Codable, Sendable {
        public var version = Cutout.version
        /// 0 useless … 1 flawless
        public var score = 0.0
        public var area = 0.0
        /// Large areas the network was undecided about, and faces it left behind.
        public var vague = 0.0, lost = 0.0
        /// How wide the soft rim is on average, in thousandths of the picture's width.
        public var rim = 0.0
        public var heads = 0
        /// Faces in the picture, cut out or not.
        public var faces = 0
    }
    /// Good enough to put lettering behind.
    public static let fine = 0.78
    /// Good enough to move against its background.
    public static let usable = 0.6

    struct Mask { var px: [Float]; var w: Int; var h: Int }

    private static let remember = NSLock()
    nonisolated(unsafe) private static var known: [String: Info] = [:]
    public static func info(_ m: MediaItem) -> Info? {
        remember.lock(); defer { remember.unlock() }
        if let i = known[m.id] { return i }
        guard let d = try? Data(contentsOf: dir.appendingPathComponent(m.id + ".json")), let i = try? JSONDecoder().decode(Info.self, from: d), i.version == version else { return nil }
        known[m.id] = i
        return i
    }

    /// The matte of a picture (white = in front) and how much it can be trusted. `image` delivers the picture as large as it gets.
    static func matte(_ m: MediaItem, image: () -> CGImage?) -> (CGImage, Info)? {
        let u = dir.appendingPathComponent(m.id + ".png")
        if let i = info(m) { if i.score <= 0 { return nil }; if let g = ImageIOHelper.load(u, maxPixel: 8192) { return (g, i) } }
        gate.lock(); defer { gate.unlock() }
        if let i = info(m), let g = ImageIOHelper.load(u, maxPixel: 8192) { return (g, i) }
        guard matting != nil, let img = image() else { return nil }
        guard let (mask, info) = compute(img) else { return nil }
        guard info.score > 0, let g = gray(mask) else {
            try? JSONEncoder().encode(info).write(to: dir.appendingPathComponent(m.id + ".json")); return nil
        }
        if let d = CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil) { CGImageDestinationAddImage(d, g, nil); CGImageDestinationFinalize(d) }
        try? JSONEncoder().encode(info).write(to: dir.appendingPathComponent(m.id + ".json"))
        return (g, info)
    }

    /// Everything a picture needs for depth, computed ahead of time and kept on disk.
    public static func prepare(_ m: MediaItem) {
        autoreleasepool {
            let ori = ImageIOHelper.previewOrientation(m)
            guard let u = try? Fetch.big(m) else { return }
            let small = { ImageIOHelper.load(u, maxPixel: 1600, orientation: ori) }
            if let (g, i) = matte(m, image: { ImageIOHelper.load(u, maxPixel: 6600, orientation: ori) }), i.score >= usable { _ = plate(m, matte: g, image: small) }
            _ = Depth.map(m, image: small)
        }
    }

    // MARK: Matting

    /// One look at a picture, or a part of it.
    static func look(_ img: CGImage) -> Mask? {
        autoreleasepool {
            guard let matting, let pb = buffer(img, N, N),
                  let name = matting.modelDescription.inputDescriptionsByName.keys.first,
                  let r = try? alone({ try matting.prediction(from: MLDictionaryFeatureProvider(dictionary: [name: MLFeatureValue(pixelBuffer: pb)])) }),
                  let out = r.featureNames.first, let a = r.featureValue(for: out)?.multiArrayValue else { return nil }
            return Mask(px: MLShapedArray<Float>(converting: a).scalars, w: N, h: N)
        }
    }

    static func compute(_ img: CGImage) -> (Mask, Info)? {
        guard let a0 = look(img) else { return nil }
        let k = min(1, 4608 / Double(max(img.width, img.height))), w = Int(Double(img.width) * k), h = Int(Double(img.height) * k)
        var a = scale(a0, w, h)
        // hair is finest around heads: look at each of them again from close up
        let r = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: img, options: [:]).perform([r])
        let faces = (r.results ?? []).map { f in Box(x: f.boundingBox.minX, y: 1 - f.boundingBox.maxY, w: f.boundingBox.width, h: f.boundingBox.height) }.sorted { $0.h > $1.h }
        var seen: [CGRect] = [], heads = 0
        for f in faces.prefix(8) where heads < 4 {
            let fh = f.h * Double(img.height)
            let side = max(560, fh * 3.1)
            guard fh > 90, Double(max(img.width, img.height)) / side > 1.35 else { continue }
            let cx = f.cx * Double(img.width), cy = f.cy * Double(img.height) - fh * 0.15
            if seen.contains(where: { $0.insetBy(dx: $0.width * 0.22, dy: $0.height * 0.22).contains(CGPoint(x: cx, y: cy)) }) { continue }
            let s = min(side, Double(min(img.width, img.height)))
            let c = CGRect(x: max(0, min(Double(img.width) - s, cx - s / 2)), y: max(0, min(Double(img.height) - s, cy - s / 2)), width: s, height: s).integral
            guard let part = img.cropping(to: c), let near0 = look(part) else { continue }
            seen.append(c); heads += 1
            let x0 = Int(c.minX * k), y0 = Int(c.minY * k), cw = min(w - x0, Int(c.width * k)), ch = min(h - y0, Int(c.height * k))
            let near = scale(near0, cw, ch)
            var far = Mask(px: [Float](repeating: 0, count: cw * ch), w: cw, h: ch)
            for y in 0..<ch { for x in 0..<cw { far.px[y * cw + x] = a.px[(y0 + y) * w + x0 + x] } }
            // only where both looks agree on the whole, and fading out towards the border of the close-up
            let r = max(6, cw / 40), bn = box(near.px, cw, ch, r), bf = box(far.px, cw, ch, r)
            let edge = Float(cw) * 0.14
            for y in 0..<ch { for x in 0..<cw {
                let i = y * cw + x
                func side(_ p: Int, _ n: Int, _ at: Int, _ full: Int) -> Float {
                    // no fade where the close-up touches the edge of the picture itself
                    let l = at <= 0 ? Float.infinity : Float(p), r = at + n >= full ? Float.infinity : Float(n - 1 - p); return min(l, r)
                }
                let d = min(side(x, cw, x0, w), side(y, ch, y0, h)) / edge, e = min(1, max(0, d)), fade = e * e * (3 - 2 * e)
                let diff = abs(bn[i] - bf[i]), agree = 1 - min(1, max(0, (diff - 0.16) / 0.14))
                a.px[(y0 + y) * w + x0 + x] = far.px[i] + (near.px[i] - far.px[i]) * fade * agree
            } }
        }
        for i in a.px.indices { a.px[i] = min(1, max(0, (a.px[i] - 0.015) / 0.97)) }
        join(&a)
        var info = judge(a, faces: faces.filter { $0.h > 0.035 })
        info.heads = heads; info.faces = faces.count
        if info.area < 0.004 { info.score = 0 }
        return (a, info)
    }

    /// Where two people touch, the network sees an edge and is undecided in a thin strip, but there is no background in it: close it.
    /// A real gap is different, it is empty in the middle. Single hairs are too thin to count as something solid.
    static func join(_ a: inout Mask) {
        let W = 1024, H = max(16, W * a.h / a.w), s = scale(a, W, H).px, r = 13
        func shrink(_ v: [Float], _ r: Int) -> [Float] { grow(v.map { 1 - $0 }, W, H, r).map { 1 - $0 } }
        let core = grow(shrink(s.map { $0 > 0.8 ? 1 : 0 }, 4), W, H, 4), closed = shrink(grow(core, W, H, r), r)
        var strip = [Float](repeating: 0, count: W * H)
        for i in strip.indices where closed[i] > 0.5 && s[i] > 0.05 { strip[i] = 1 }
        let fill = scale(Mask(px: box(grow(strip, W, H, 1), W, H, 1), w: W, h: H), a.w, a.h).px
        for i in a.px.indices where fill[i] > a.px[i] && a.px[i] > 0.02 { a.px[i] = min(1, a.px[i] + (min(1, fill[i]) - a.px[i]) * min(1, (a.px[i] - 0.02) * 20)) }
    }

    /// How clean is it? Undecided areas and forgotten people cost the most.
    static func judge(_ a: Mask, faces: [Box]) -> Info {
        var info = Info()
        let W = 512, H = max(16, 512 * a.h / a.w), s = scale(a, W, H)
        var rim = 0.0, soft = 0.0, line = 0.0
        info.area = Double(vDSP.mean(s.px))
        // an undecided pixel is fine next to a clear edge, and a problem in the middle of nowhere
        let r = 5
        let solid = box(s.px.map { $0 > 0.93 ? 1 : 0 }, W, H, r), clear = box(s.px.map { $0 < 0.05 ? 1 : 0 }, W, H, r)
        for y in 1..<H - 1 { for x in 1..<W - 1 {
            let i = y * W + x, v = s.px[i]
            if (v > 0.5) != (s.px[i + 1] > 0.5) || (v > 0.5) != (s.px[i + W] > 0.5) { line += 1 }
            if v > 0.07, v < 0.9 { rim += 1; if solid[i] < 0.02 || clear[i] < 0.02 { soft += 1 } }
        } }
        info.rim = rim / max(1, line) / Double(W) * 1000
        info.vague = soft / max(1, Double(vDSP.sum(s.px)))
        let left = faces.filter { f in
            let x = min(W - 1, max(0, Int(f.cx * Double(W)))), y = min(H - 1, max(0, Int(f.cy * Double(H))))
            return s.px[y * W + x] < 0.8
        }
        let all = faces.map(\.area).reduce(0, +)
        info.lost = all > 0 ? left.map(\.area).reduce(0, +) / all : 0
        info.score = max(0.01, 1 - min(0.6, info.vague * 6) - min(0.6, info.lost * 1.2) - min(0.4, max(0, info.rim - 7) * 0.05) - (info.area > 0.8 ? 0.5 : 0))
        return info
    }

    // MARK: Background

    /// The picture without its people, small: only a narrow strip around them is ever seen.
    static func plate(_ m: MediaItem, matte: CGImage, image: () -> CGImage?) -> CGImage? {
        let u = dir.appendingPathComponent(m.id + ".v\(version).jpg")
        if let i = ImageIOHelper.load(u, maxPixel: 2000) { return i }
        gate.lock(); defer { gate.unlock() }
        guard let filler, let img = image(), let pb = buffer(img, 800, 800) else { return nil }
        var mk: CVPixelBuffer?
        CVPixelBufferCreate(nil, 800, 800, kCVPixelFormatType_OneComponent8, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &mk)
        guard let mk else { return nil }
        let a = scale(floats(matte), 800, 800).px
        // a little more than the people themselves: their soft rim has their colour in it
        let grown = grow(a.map { $0 > 0.03 ? 1 : 0 }, 800, 800, 9)
        CVPixelBufferLockBaseAddress(mk, [])
        let bpr = CVPixelBufferGetBytesPerRow(mk), p = CVPixelBufferGetBaseAddress(mk)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<800 { for x in 0..<800 { p[y * bpr + x] = grown[y * 800 + x] > 0.5 ? 255 : 0 } }
        CVPixelBufferUnlockBaseAddress(mk, [])
        guard let r = try? alone({ try filler.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: pb), "mask": MLFeatureValue(pixelBuffer: mk)])) }),
              let o = r.featureValue(for: "output")?.imageBufferValue else { return nil }
        let c = CIImage(cvPixelBuffer: o)
        guard let cg = Depth.ci.createCGImage(c, from: c.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else { return nil }
        try? ImageIOHelper.jpeg(cg, 0.95).write(to: u)
        return cg
    }

    /// The filled-in background as a texture; its alpha says where to use it.
    static func fill(_ plate: CGImage, matte: CGImage, device: MTLDevice) -> MTLTexture? {
        let n = 800
        var px = [UInt8](repeating: 0, count: n * n * 4)
        px.withUnsafeMutableBytes { q in
            let c = CGContext(data: q.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            c?.draw(plate, in: CGRect(x: 0, y: 0, width: n, height: n))
        }
        let a = box(grow(scale(floats(matte), n, n).px.map { $0 > 0.03 ? 1 : 0 }, n, n, 5), n, n, 3)
        for i in 0..<n * n { px[4 * i + 3] = UInt8(min(255, a[i] * 255)) }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: n, height: n, mipmapped: false)
        d.usage = [.shaderRead]; d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        t.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: px, bytesPerRow: n * 4)
        return t
    }

    // MARK: Two depth fields

    /// Depth of the people and depth of the background, each smooth and defined everywhere.
    /// Because neither has a jump in it, moving a layer along its field never tears or stretches an outline.
    static func fields(_ d: (px: [Float], w: Int, h: Int), matte: CGImage?) -> (px: [Float], w: Int, h: Int, steep: Double) {
        let w = d.w, h = d.h
        func spread(_ weight: [Float], _ r0: Int) -> [Float] {
            var out = [Float](repeating: 0, count: w * h), have = out
            var r = r0
            // near data first, further data where there is none
            while r < w {
                let bw = box(box(weight, w, h, r), w, h, r), bv = box(box(vDSP.multiply(weight, d.px), w, h, r), w, h, r)
                for i in out.indices where have[i] < 1 { let k = min(1 - have[i], min(1, bw[i] * 12)); if bw[i] > 1e-4 { out[i] += k * bv[i] / bw[i]; have[i] += k } }
                r *= 2
            }
            let left = vDSP.mean(d.px)
            for i in out.indices where have[i] < 1 { out[i] += (1 - have[i]) * left }
            return box(box(out, w, h, r0 / 2), w, h, r0 / 2)
        }
        let front: [Float], back: [Float]
        if let matte {
            let a = scale(floats(matte), w, h).px
            front = spread(a.map { max(0, ($0 - 0.7) / 0.3) }, 10)
            back = spread(vDSP.subtract([Float](repeating: 1, count: w * h), grow(a.map { $0 > 0.04 ? 1 : 0 }, w, h, 4)), 8)
        } else { back = spread([Float](repeating: 1, count: w * h), 10); front = back }
        var g: [Float] = []
        for y in stride(from: 2, to: h - 2, by: 3) { for x in stride(from: 2, to: w - 2, by: 3) { let i = y * w + x; g.append(max(abs(back[i + 1] - back[i - 1]) * Float(w) / 2, abs(back[i + w] - back[i - w]) * Float(h) / 2)) } }
        g.sort()
        var px = [Float](repeating: 0, count: w * h * 2)
        for i in 0..<w * h { px[2 * i] = front[i]; px[2 * i + 1] = back[i] }
        return (px, w, h, Double(g[g.count * 99 / 100]))
    }

    // MARK: Helpers

    static func buffer(_ img: CGImage, _ w: Int, _ h: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, []); defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let c = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        c?.interpolationQuality = .high
        c?.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return pb
    }
    static func scale(_ m: Mask, _ w: Int, _ h: Int) -> Mask {
        if m.w == w, m.h == h { return m }
        var o = [Float](repeating: 0, count: w * h), src = m.px
        src.withUnsafeMutableBytes { s in o.withUnsafeMutableBytes { d in
            var a = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(m.h), width: vImagePixelCount(m.w), rowBytes: m.w * 4)
            var b = vImage_Buffer(data: d.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
            vImageScale_PlanarF(&a, &b, nil, vImage_Flags(kvImageHighQualityResampling))
        } }
        return Mask(px: o, w: w, h: h)
    }
    static func gray(_ m: Mask) -> CGImage? {
        var px = vDSP.floatingPointToInteger(vDSP.multiply(255, vDSP.clip(m.px, to: 0...1)), integerType: UInt8.self, rounding: .towardNearestInteger)
        return px.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: m.w, height: m.h, bitsPerComponent: 8, bytesPerRow: m.w, space: CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: 0)?.makeImage() }
    }
    static func floats(_ g: CGImage) -> Mask {
        var px = [UInt8](repeating: 0, count: g.width * g.height)
        px.withUnsafeMutableBytes { q in
            let c = CGContext(data: q.baseAddress, width: g.width, height: g.height, bitsPerComponent: 8, bytesPerRow: g.width, space: g.colorSpace?.model == .monochrome ? g.colorSpace! : CGColorSpace(name: CGColorSpace.linearGray)!, bitmapInfo: 0)
            c?.draw(g, in: CGRect(x: 0, y: 0, width: g.width, height: g.height))
        }
        return Mask(px: vDSP.multiply(1 / 255, vDSP.integerToFloatingPoint(px, floatingPointType: Float.self)), w: g.width, h: g.height)
    }
    static func box(_ v: [Float], _ W: Int, _ H: Int, _ r: Int) -> [Float] {
        if r < 1 { return v }
        var o = [Float](repeating: 0, count: W * H), t = o
        var k = [Float](repeating: 1 / Float(2 * r + 1), count: 2 * r + 1)
        v.withUnsafeBytes { s in t.withUnsafeMutableBytes { m in o.withUnsafeMutableBytes { d in
            var a = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: s.baseAddress), height: vImagePixelCount(H), width: vImagePixelCount(W), rowBytes: W * 4)
            var b = vImage_Buffer(data: m.baseAddress, height: vImagePixelCount(H), width: vImagePixelCount(W), rowBytes: W * 4)
            var c = vImage_Buffer(data: d.baseAddress, height: vImagePixelCount(H), width: vImagePixelCount(W), rowBytes: W * 4)
            vImageConvolve_PlanarF(&a, &b, nil, 0, 0, &k, 1, UInt32(2 * r + 1), 0, vImage_Flags(kvImageEdgeExtend))
            vImageConvolve_PlanarF(&b, &c, nil, 0, 0, &k, UInt32(2 * r + 1), 1, 0, vImage_Flags(kvImageEdgeExtend))
        } } }
        return o
    }
    static func grow(_ v: [Float], _ W: Int, _ H: Int, _ r: Int) -> [Float] { box(v, W, H, r).map { $0 > 0.004 ? 1 : 0 } }
}

/// A still taken apart: people with clean edges, the completed background, and how deep both are.
final class Layers {
    let front: MTLTexture, plate: MTLTexture
    let info: Cutout.Info
    init(front: MTLTexture, plate: MTLTexture, info: Cutout.Info) { self.front = front; self.plate = plate; self.info = info }
}

/// Builds the layers on the GPU.
final class LayerLab: @unchecked Sendable {
    let device: MTLDevice, queue: MTLCommandQueue
    private var k: [String: MTLComputePipelineState] = [:]
    init?(_ d: MTLDevice) {
        device = d; queue = d.makeCommandQueue()!
        guard let lib = try? d.makeLibrary(source: Self.source, options: nil) else { return nil }
        for f in ["split", "refine", "finishFront", "finishPlate"] { guard let fn = lib.makeFunction(name: f), let p = try? d.makeComputePipelineState(function: fn) else { return nil }; k[f] = p }
    }
    private func tex(_ w: Int, _ h: Int, _ f: MTLPixelFormat, mips: Bool = false) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: mips)
        d.usage = [.shaderRead, .shaderWrite]; d.storageMode = .private
        return device.makeTexture(descriptor: d)
    }

    /// Estimates the true colour of half-transparent hair (after Forte, "Approximate Fast Foreground Colour Estimation", 2021), so no old background shines through.
    func build(color: MTLTexture, matte: MTLTexture, fill: MTLTexture, info: Cutout.Info, limit: Int) -> Layers? {
        let s = min(1, Double(limit) / Double(max(color.width, color.height))), W = Int(Double(color.width) * s), H = Int(Double(color.height) * s), w = W / 2, h = H / 2
        guard let cb = queue.makeCommandBuffer(),
              let f0 = tex(w, h, .rgba16Float), let b0 = tex(w, h, .rgba16Float), let f1 = tex(w, h, .rgba16Float), let b1 = tex(w, h, .rgba16Float),
              let f2 = tex(w, h, .rgba16Float), let b2 = tex(w, h, .rgba16Float), let f3 = tex(w, h, .rgba16Float), let b3 = tex(w, h, .rgba16Float),
              let front = tex(W, H, .rgba8Unorm_srgb, mips: true), let plate = tex(W, H, .rgba8Unorm_srgb, mips: true) else { return nil }
        func run(_ f: String, _ t: [MTLTexture], _ out: MTLTexture) {
            guard let e = cb.makeComputeCommandEncoder() else { return }
            e.setComputePipelineState(k[f]!)
            for (i, x) in t.enumerated() { e.setTexture(x, index: i) }
            e.dispatchThreads(.init(width: out.width, height: out.height, depth: 1), threadsPerThreadgroup: .init(width: 16, height: 16, depth: 1))
            e.endEncoding()
        }
        func blur(_ a: MTLTexture, _ b: MTLTexture, _ r: Int) { let m = MPSImageBox(device: device, kernelWidth: 2 * r + 1, kernelHeight: 2 * r + 1); m.edgeMode = .clamp; m.encode(commandBuffer: cb, sourceTexture: a, destinationTexture: b) }
        run("split", [color, matte, f0, b0], f0)
        blur(f0, f1, max(8, w / 70)); blur(b0, b1, max(8, w / 70))
        run("refine", [color, matte, f1, b1, f2, b2], f2)
        blur(f2, f3, max(2, w / 900)); blur(b2, b3, max(2, w / 900))
        run("finishFront", [color, matte, f3, b3, front], front)
        run("finishPlate", [color, fill, b1, plate], plate)
        if let e = cb.makeBlitCommandEncoder() { e.generateMipmaps(for: front); e.generateMipmaps(for: plate); e.endEncoding() }
        cb.commit(); cb.waitUntilCompleted()
        return cb.error == nil ? Layers(front: front, plate: plate, info: info) : nil
    }

    static let source = #"""
#include <metal_stdlib>
using namespace metal;
constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
typedef texture2d<float> T; typedef texture2d<float, access::write> O;
kernel void split(T img [[texture(0)]], T matte [[texture(1)]], O f [[texture(2)]], O b [[texture(3)]], uint2 i [[thread_position_in_grid]]) {
    float2 uv = (float2(i) + 0.5) / float2(f.get_width(), f.get_height());
    float3 c = img.sample(s, uv, level(1)).rgb; float a = matte.sample(s, uv).r;
    f.write(float4(c * a, a), i); b.write(float4(c * (1 - a), 1 - a), i);
}
static float3 estimate(float3 c, float a, float3 F, float3 B) { return saturate(F + a * (c - a * F - (1 - a) * B)); }
kernel void refine(T img [[texture(0)]], T matte [[texture(1)]], T fb [[texture(2)]], T bb [[texture(3)]], O f [[texture(4)]], O b [[texture(5)]], uint2 i [[thread_position_in_grid]]) {
    float2 uv = (float2(i) + 0.5) / float2(f.get_width(), f.get_height());
    float3 c = img.sample(s, uv, level(1)).rgb; float a = matte.sample(s, uv).r;
    float4 x = fb.sample(s, uv), y = bb.sample(s, uv);
    float3 F = x.rgb / (x.a + 1e-4), B = y.rgb / (y.a + 1e-4);
    float3 e = estimate(c, a, F, B);
    f.write(float4(e * a, a), i); b.write(float4(B * (1 - a), 1 - a), i);
}
kernel void finishFront(T img [[texture(0)]], T matte [[texture(1)]], T fb [[texture(2)]], T bb [[texture(3)]], O out [[texture(4)]], uint2 i [[thread_position_in_grid]]) {
    float2 uv = (float2(i) + 0.5) / float2(out.get_width(), out.get_height());
    float3 c = img.sample(s, uv).rgb; float a = matte.sample(s, uv).r;
    float4 x = fb.sample(s, uv), y = bb.sample(s, uv);
    float3 F = x.rgb / (x.a + 1e-4), B = y.a > 0.01 ? y.rgb / (y.a + 1e-4) : c;
    float3 e = a > 0.995 ? c : estimate(c, a, F, B);
    out.write(float4(e * a, a), i);
}
kernel void finishPlate(T img [[texture(0)]], T fill [[texture(1)]], T bb [[texture(2)]], O out [[texture(3)]], uint2 i [[thread_position_in_grid]]) {
    float2 uv = (float2(i) + 0.5) / float2(out.get_width(), out.get_height());
    // alpha of the fill says where people were, already grown and softened
    float4 f = fill.sample(s, uv);
    out.write(float4(mix(img.sample(s, uv).rgb, f.rgb, f.a), 1), i);
}
"""#
}
