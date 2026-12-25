import AVFoundation
import CoreText
import Foundation
import Metal
import simd

public final class Renderer: @unchecked Sendable {
    public let device: MTLDevice
    let queue: MTLCommandQueue
    let store: AssetStore
    public var project: Project { didSet { WorldMap.language = project.language } }
    let final: Bool
    /// Preview quality, but wait for pictures instead of skipping them (contact sheets).
    public var previewBlocking = false
    private var pipes: [String: MTLRenderPipelineState] = [:]
    private var pool: [String: [MTLTexture]] = [:]
    private var used: [(String, MTLTexture)] = []
    private var texCache: CVMetalTextureCache!
    private var keep: [Any] = []
    /// The people of the shot a title stands behind, for the frame being drawn.
    private var people: MTLTexture?
    /// How far the background steps back for a big title, 0…1.
    private var dim = 0.0
    static let working = MTLPixelFormat.rgba16Float

    public init(project: Project, final: Bool) throws {
        guard let d = MTLCreateSystemDefaultDevice() else { throw KlatkaError("No GPU") }
        device = d; queue = d.makeCommandQueue()!
        self.project = project; self.final = final; WorldMap.language = project.language
        store = AssetStore(device: d, final: final)
        CVMetalTextureCacheCreate(nil, nil, d, nil, &texCache)
        let lib = try d.makeLibrary(source: Shaders.source, options: nil)
        func pipe(_ f: String, _ fmt: MTLPixelFormat, blend: Bool = false) throws {
            let p = MTLRenderPipelineDescriptor()
            p.vertexFunction = lib.makeFunction(name: "vs"); p.fragmentFunction = lib.makeFunction(name: f)
            p.colorAttachments[0].pixelFormat = fmt
            if blend {
                let a = p.colorAttachments[0]!; a.isBlendingEnabled = true
                a.sourceRGBBlendFactor = .sourceAlpha; a.destinationRGBBlendFactor = .oneMinusSourceAlpha; a.sourceAlphaBlendFactor = .zero; a.destinationAlphaBlendFactor = .one
            }
            pipes[(blend ? "shade" : f) + "\(fmt.rawValue)"] = try d.makeRenderPipelineState(descriptor: p)
        }
        try pipe("solid", Self.working, blend: true)
        for f in ["photo", "layered", "people", "video", "solid", "copy", "transition", "titles", "window", "wall", "space", "bright", "blur", "ambient"] { try pipe(f, Self.working) }
        for f: MTLPixelFormat in [.bgr10a2Unorm, .bgra8Unorm] { try pipe("finish", f) }
    }

    public var onArrival: (() -> Void)? { get { store.onArrival } set { store.onArrival = newValue } }
    public func prepare(from t: Double, ahead: Double = 4) { store.prepare(project, from: t, ahead: ahead) }
    public func resetClips() { store.reset() }

    /// Whether everything visible at `t` is in memory (preview keeps the last frame until then).
    public func isReady(at t: Double) -> Bool {
        guard let i = project.shotIndex(at: t) else { return true }
        var list = [i]
        let s = project.shots[i]
        if i + 1 < project.shots.count, project.shots[i + 1].start - t < project.shots[i + 1].transition.duration / 2 { list.append(i + 1) }
        if i > 0, t - s.start < max(s.transition.kind == .cut ? 0 : s.transition.duration / 2, s.covers) { list.append(i - 1) }
        for k in list {
            let s = project.shots[k]
            if s.layout == .map { if !WorldMap.ready(s, aspect: project.aspect, store: store) { return false }; continue }
            if s.layout.spatial, store.wall(s, aspect: project.aspect, wait: false) == nil { return false }
            for (j, c) in s.cells.enumerated() where s.single || t - s.start >= c.delay {
                if c.item.kind == .photo { if fallback(c.item) == nil { return false } } else if store.clip(s, j, wait: false) == nil { return false }
            }
        }
        return true
    }

    /// Preview: the cut-out for this moment may still arrive.
    private func stillCutting(at t: Double) -> Bool {
        guard !final, !previewBlocking, let i = project.shotIndex(at: t), project.shots[i].item.kind == .photo else { return false }
        return Cutout.info(project.shots[i].item).map { $0.score >= Cutout.fine } ?? true
    }

    /// The title whose letters an opening shot looks through.
    func opening(_ s: Shot) -> Title? { project.titles.first { $0.style == .hero && $0.start < s.end && $0.end > s.start } }

    static func needsMatte(_ p: Project, _ s: Shot) -> Bool { p.titles.contains { $0.behind && ($0.design ?? p.design) != .quiet && $0.start < s.end && $0.start + $0.duration > s.start } }

    // MARK: Textures

    func temp(_ w: Int, _ h: Int, _ f: MTLPixelFormat = Renderer.working) -> MTLTexture {
        let k = "\(w)x\(h)x\(f.rawValue)"
        if let t = pool[k]?.popLast() { used.append((k, t)); return t }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
        let t = device.makeTexture(descriptor: d)!
        used.append((k, t)); return t
    }

    func pass(_ cb: MTLCommandBuffer, _ out: MTLTexture, _ f: String, load: Bool = false, viewport: MTLViewport? = nil, scissor: MTLScissorRect? = nil, _ set: (MTLRenderCommandEncoder) -> Void) {
        let d = MTLRenderPassDescriptor()
        d.colorAttachments[0].texture = out
        d.colorAttachments[0].loadAction = load ? .load : .clear
        d.colorAttachments[0].clearColor = .init(red: 0, green: 0, blue: 0, alpha: 0.5)
        d.colorAttachments[0].storeAction = .store
        guard let e = cb.makeRenderCommandEncoder(descriptor: d), let p = pipes[f + "\(out.pixelFormat.rawValue)"] else { return }
        e.setRenderPipelineState(p)
        if let viewport { e.setViewport(viewport) }
        if let scissor { e.setScissorRect(scissor) }
        set(e)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
    }

    // MARK: Shots

    struct CellU { var crop, warp, gain, misc, video: SIMD4<Float>; var still = SIMD4<Float>.zero }

    /// Which rectangles the cells of a layout occupy.
    public static func rects(_ l: Layout, _ n: Int, cells: [Cell]) -> [Box] {
        switch l {
        case .full, .whole, .wall, .letters, .prints, .gallery, .rewind, .map: return [Box(x: 0, y: 0, w: 1, h: 1)]
        case .quad: return [Box(x: 0, y: 0, w: 0.5, h: 0.5), Box(x: 0.5, y: 0, w: 0.5, h: 0.5), Box(x: 0, y: 0.5, w: 0.5, h: 0.5), Box(x: 0.5, y: 0.5, w: 0.5, h: 0.5)]
        case .duo:
            // give the wider picture more room
            let a = cells.count > 1 ? cells.map { $0.item.portrait ? 1.0 : 1.55 } : [1, 1], s = a[0] / (a[0] + a[1])
            return [Box(x: 0, y: 0, w: s, h: 1), Box(x: s, y: 0, w: 1 - s, h: 1)]
        case .trio: return (0..<3).map { Box(x: Double($0) / 3, y: 0, w: 1 / 3.0, h: 1) }
        }
    }

    /// `edge` is kept free on every side, for a picture that is being held steady.
    static func crop(_ f: Framing, aspect a: Double, cell A: Double, edge e: Double = 0) -> (Double, Double, Double, Double) {
        let z = max(f.zoom, 1 / (1 - 2 * e)), w = min(1, A / a) / z, h = min(1, a / A) / z
        return (min(1 - w / 2 - e, max(w / 2 + e, f.cx)), min(1 - h / 2 - e, max(h / 2 + e, f.cy)), w, h)
    }

    /// Where a picture that is shown whole stands at one moment: the uncropped picture, or on its way from or to filling the frame.
    public static func window(_ s: Shot, at t: Double, aspect A: Double) -> Box {
        let a = s.cells[0].item.aspect, st = s.stand ?? Stand(), take = min(1.5, s.duration * 0.5)
        var open = st.open      // 0 whole, 1 the frame is filled
        if st.move != .still { let x = min(1, max(0, (t - (s.mark > 0 ? s.mark - take : (s.duration - take) / 2)) / take)), e = x * x * x * (x * (x * 6 - 15) + 10); open += (1 - open) * (st.move == .into ? e : 1 - e) }
        let w = exp(log(min(1, a / A)) * (1 - open)), h = exp(log(min(1, A / a)) * (1 - open))
        return Box(x: 0.5 + st.side * (1 - w) / 2 * 0.62 - w / 2, y: 0.5 - h / 2, w: w, h: h)
    }

    /// The light around it: the same picture, far out of focus.
    private func ambient(_ cb: MTLCommandBuffer, _ s: Shot, at t: Double, window b: Box, into out: MTLTexture) {
        // always the same size, or the preview would be softer than the film
        let w = out.width > out.height ? 256 : 144, h = max(16, w * out.height / out.width)
        var one = s; one.layout = .full; one.pulses = []; one.pop = nil; one.cells = [s.cells[0]]
        // the middle of the picture, slowly coming closer
        one.cells[0].parallax = 0; one.cells[0].path = nil; one.cells[0].from = Framing(cx: 0.5, cy: 0.5, zoom: 1.12); one.cells[0].to = Framing(cx: 0.5, cy: 0.5, zoom: 1.3)
        let small = temp(w, h), other = temp(w, h)
        draw(cb, shot: one, at: t, into: small, matte: false, under: false)
        for r in [0.7, 1.1] {
            var u = SIMD4<Float>(Float(r / Double(w)), 0, 0, 0)
            pass(cb, other, "blur") { e in e.setFragmentTexture(small, index: 0); e.setFragmentBytes(&u, length: 16, index: 0) }
            u = .init(0, Float(r / Double(h)), 0, 0)
            pass(cb, small, "blur") { e in e.setFragmentTexture(other, index: 0); e.setFragmentBytes(&u, length: 16, index: 0) }
        }
        pass(cb, out, "ambient") { e in
            var u = AmbientU(window: .init(Float(b.x), Float(b.y), Float(b.x + b.w), Float(b.y + b.h)), a: .init(Float(Double(out.width) / Double(out.height)), 0.72, 0, 0))
            e.setFragmentTexture(small, index: 0); e.setFragmentBytes(&u, length: MemoryLayout<AmbientU>.stride, index: 0)
        }
    }
    private struct AmbientU { var window, a: SIMD4<Float> }

    /// `only` draws a single cell into a part of the target (the letters of an opening title).
    func draw(_ cb: MTLCommandBuffer, shot s: Shot, at t: Double, into out: MTLTexture, matte: Bool, under: Bool, only: (cell: Int, at: Box)? = nil) {
        let u = t / s.duration, W = Double(out.width), H = Double(out.height)
        let rects = only.map { o in s.cells.indices.map { _ in o.at } } ?? Self.rects(s.layout, s.cells.count, cells: s.cells)
        var kick = 0.0
        for p in s.pulses where t >= p.time { kick += p.strength * exp(-(t - p.time) * 7) }
        var first = !under
        let stand = s.layout == .whole && only == nil ? Self.window(s, at: t, aspect: W / H) : nil
        if let stand { ambient(cb, s, at: t, window: stand, into: out); first = false }
        if first, !s.single, only == nil { pass(cb, out, "solid") { e in var c = SIMD4<Float>(0, 0, 0, 0.5); e.setFragmentBytes(&c, length: 16, index: 0) }; first = false }
        // four panels: near the end the camera goes into one of them
        let into = s.layout == .quad && s.mark > 0 ? TitlePainter.sway((t - Self.mark(s)) / Self.quadDive) : 0
        if s.layout == .quad, under, let a = s.cells.map(\.delay).min(), t > a { pass(cb, out, "shade", load: true) { e in var c = SIMD4<Float>(0, 0, 0, Float(0.62 * min(1, (t - a) / 0.5))); e.setFragmentBytes(&c, length: 16, index: 0) } }
        for (i, c) in s.cells.enumerated() where i < rects.count && (only == nil || only!.cell == i) {
            if into >= 1, i != s.dive { continue }
            let tc = t - c.delay
            if !s.single, tc < 0 { continue }
            let r = stand ?? rects[i], A = r.w * W / (r.h * H)
            let settle = s.ease == .settle || s.layout == .duo || s.layout == .trio || s.layout == .letters || s.layout == .quad
            var f = Framing.lerp(c.from, c.to, u)
            if settle { f.zoom *= 1 + 0.07 * exp(-max(0, tc) * 7) }
            f.zoom *= 1 + 0.022 * kick
            if c.item.kind == .video, let p = c.aim(c.sourceTime(t, s.duration)) { f.cx += p.0 - c.from.cx; f.cy += p.1 - c.from.cy }
            var vp: MTLViewport?, sc: MTLScissorRect?
            if let stand {
                vp = .init(originX: stand.x * W, originY: stand.y * H, width: stand.w * W, height: stand.h * H, znear: 0, zfar: 1)
                let x0 = max(0, (stand.x * W).rounded()), y0 = max(0, (stand.y * H).rounded()), x1 = min(W, ((stand.x + stand.w) * W).rounded()), y1 = min(H, ((stand.y + stand.h) * H).rounded())
                sc = .init(x: Int(x0), y: Int(y0), width: max(1, Int(x1 - x0)), height: max(1, Int(y1 - y0)))
            }
            if let only {
                // the part of the target this cell covers; the letters themselves cut it out later
                let x0 = only.at.x * W, y0 = only.at.y * H, x1 = x0 + only.at.w * W, y1 = y0 + only.at.h * H
                let a0 = max(0, min(W - 1, x0.rounded(.down))), b0 = max(0, min(H - 1, y0.rounded(.down))), a1 = max(a0 + 1, min(W, x1.rounded(.up))), b1 = max(b0 + 1, min(H, y1.rounded(.up)))
                guard x1 > 0, y1 > 0, x0 < W, y0 < H else { continue }
                vp = .init(originX: x0, originY: y0, width: x1 - x0, height: y1 - y0, znear: 0, zfar: 1)
                sc = .init(x: Int(a0), y: Int(b0), width: Int(a1 - a0), height: Int(b1 - b0))
                first = false
            } else if s.layout == .quad {
                let v = exp(log(0.5) * into), o = rects[min(3, s.dive)], vx = o.x < 0.25 ? 0 : 1 - v, vy = o.y < 0.25 ? 0 : 1 - v, g = 0.0016 * W * (1 - into)
                let x0 = (r.x - vx) / v * W + (r.x > 0.25 ? g : 0), x1 = (r.x + r.w - vx) / v * W - (r.x < 0.25 ? g : 0)
                let y0 = (r.y - vy) / v * H + (r.y > 0.25 ? g : 0), y1 = (r.y + r.h - vy) / v * H - (r.y < 0.25 ? g : 0)
                // uncovered from one edge, each panel from another side, like a pinwheel
                let e = 1 - pow(1 - min(1, tc / 0.36), 4), way = [(1.0, 0.0), (0.0, 1.0), (0.0, -1.0), (-1.0, 0.0)][i]
                var a = (x0, y0, x1, y1)
                if way.0 > 0 { a.2 = x0 + (x1 - x0) * e } else if way.0 < 0 { a.0 = x1 - (x1 - x0) * e } else if way.1 > 0 { a.3 = y0 + (y1 - y0) * e } else { a.1 = y1 - (y1 - y0) * e }
                a = (max(0, a.0), max(0, a.1), min(W, a.2), min(H, a.3))
                guard a.2 - a.0 >= 1, a.3 - a.1 >= 1 else { continue }
                f.cx += way.0 * (1 - e) * 0.10 / f.zoom; f.cy += way.1 * (1 - e) * 0.10 / f.zoom
                vp = .init(originX: x0, originY: y0, width: x1 - x0, height: y1 - y0, znear: 0, zfar: 1)
                sc = .init(x: Int(a.0), y: Int(a.1), width: max(1, min(Int(W), Int(a.2.rounded())) - Int(a.0)), height: max(1, min(Int(H), Int(a.3.rounded())) - Int(a.1)))
            } else if s.layout == .duo || s.layout == .trio {
                // slide in and land on the beat
                let e = 1 - pow(1 - min(1, tc / 0.42), 4), dir = i % 2 == 0 ? 1.0 : -1.0
                let g = (0.0022 * W).rounded()
                let x = (r.x * W).rounded() + (i == 0 ? 0 : g), x1 = ((r.x + r.w) * W).rounded() - (i == rects.count - 1 ? 0 : g)
                let y0 = (1 - e) * H * dir
                let top = max(0, y0), bottom = min(H, H + y0)
                guard bottom - top > 1 else { continue }
                // black slot, so gutters stay clean over the previous picture
                pass(cb, out, "solid", load: true, scissor: .init(x: Int((r.x * W).rounded()), y: Int(top), width: max(1, min(Int(W), Int(((r.x + r.w) * W).rounded())) - Int((r.x * W).rounded())), height: max(1, Int(bottom) - Int(top)))) { e in
                    var c = SIMD4<Float>(0, 0, 0, 0.5); e.setFragmentBytes(&c, length: 16, index: 0) }
                vp = .init(originX: x, originY: y0, width: x1 - x, height: H, znear: 0, zfar: 1)
                sc = .init(x: Int(x), y: Int(top), width: Int(x1 - x), height: max(1, Int(bottom) - Int(top)))
            }
            let reader = c.item.kind == .video ? store.clip(s, i, wait: final || previewBlocking) : nil
            let k = Self.crop(f, aspect: c.item.aspect, cell: A, edge: c.steady ? reader?.steady?.margin ?? 0 : 0)
            let gain = Float(exp2(c.ev))
            var cu = CellU(crop: .init(Float(k.0), Float(k.1), Float(k.2), Float(k.3)), warp: .zero, gain: .init(gain, gain, gain, 1),
                           misc: .init(Float(f.roll), Float(A), 0, 0), video: .zero)
            if c.item.kind == .photo {
                var m = c.item
                if !c.burst.isEmpty, c.burstStep > 0 {
                    let all = [c.item] + c.burst
                    m = all[max(0, min(all.count - 1, Int(tc / c.burstStep)))]
                }
                let deep = c.burst.isEmpty && (c.parallax > 0 || matte || (s.pop != nil && s.layout == .full))
                guard let a = final || previewBlocking ? store.photo(m, layered: deep) : (store.photoIfReady(m, layered: deep) ?? fallback(m)) else { continue }
                if c.parallax > 0, let _ = a.field {
                    // a small, slow step to the side while leaning in; short shots move less, not faster
                    let far = c.parallax * min(1, s.duration / 3.4), x = min(1.3, max(-0.3, u)) - 0.5
                    let side = min(far * 0.013, 0.13 / max(0.5, a.steep)), lean = min(far * 0.026, 0.2 / max(0.5, a.steep))
                    cu.warp = .init(Float(c.parallaxDir[0] * side * x), Float(c.parallaxDir[1] * side * x * A), Float(lean * x), Float(a.depthAt(c.fx, c.fy, front: a.layers != nil)))
                    cu.misc.z = 1
                }
                if let l = a.layers {
                    cu.gain.w = Float(1 - 0.22 * dim)
                    if let pop = s.pop, s.layout == .full, l.info.score >= Cutout.fine, t > pop {
                        // a small overshoot, then it settles
                        let x = t - pop, k = 1 - exp(-x * 13) * cos(x * 15)
                        cu.still = .init(Float(k), 0.0062, Float((c.fx - (cu.crop.x.d - cu.crop.z.d / 2)) / cu.crop.z.d), Float((c.fy - (cu.crop.y.d - cu.crop.w.d / 2)) / cu.crop.w.d))
                    }
                    pass(cb, out, "layered", load: !first, viewport: vp, scissor: sc) { e in
                        e.setFragmentBytes(&cu, length: MemoryLayout<CellU>.stride, index: 0)
                        e.setFragmentTexture(l.plate, index: 0); e.setFragmentTexture(a.field ?? l.plate, index: 1); e.setFragmentTexture(l.front, index: 2)
                    }
                    if matte, s.layout == .full, l.info.score >= Cutout.fine {
                        let f = temp(out.width, out.height)
                        pass(cb, f, "people") { e in
                            e.setFragmentBytes(&cu, length: MemoryLayout<CellU>.stride, index: 0)
                            e.setFragmentTexture(a.field ?? l.plate, index: 1); e.setFragmentTexture(l.front, index: 2)
                        }
                        people = f
                    }
                } else {
                    pass(cb, out, "photo", load: !first, viewport: vp, scissor: sc) { e in
                        e.setFragmentBytes(&cu, length: MemoryLayout<CellU>.stride, index: 0)
                        e.setFragmentTexture(a.color, index: 0); e.setFragmentTexture(a.field ?? a.color, index: 1)
                    }
                }
            } else {
                guard let rd = reader else { continue }
                let rate = c.rate(min(1, max(0, u))), src = c.sourceTime(t, s.duration)
                let span = rate > 1.5 ? rate / project.fps * 0.6 : 0
                let fr = rd.get(src, span: span, max: 4)
                guard !fr.isEmpty else { continue }
                let tex = fr.compactMap(planes)
                guard !tex.isEmpty else { continue }
                cu.video = .init(Float(rd.turns), rd.hdr ? 1 : 0, Float(tex.count), Float(rd.shape))
                if c.steady, let st = rd.steady { cu.still = st.at(max(0, src - rd.offset)) }
                pass(cb, out, "video", load: !first, viewport: vp, scissor: sc) { e in
                    e.setFragmentBytes(&cu, length: MemoryLayout<CellU>.stride, index: 0)
                    for j in 0..<4 { let q = tex[min(j, tex.count - 1)]; e.setFragmentTexture(q.0, index: j); e.setFragmentTexture(q.1, index: 4 + j) }
                }
            }
            first = false
        }
        // nothing there yet: black, not whatever was in this memory before
        if first { pass(cb, out, "solid") { e in var c = SIMD4<Float>(0, 0, 0, 0.5); e.setFragmentBytes(&c, length: 16, index: 0) } }
    }

    /// Seconds in which the camera flies into a letter at the end of an opening.
    static let fly = 0.95
    private var lettersKey = "", lettersAt: [TitlePainter.Window] = []

    /// The opening: each letter of the film's name shows another moment; at the end the camera flies through one of them into the film.
    private func drawLetters(_ cb: MTLCommandBuffer, _ s: Shot, title ti: Title, next: Shot?, at t: Double, into out: MTLTexture) {
        let p = project, W = out.width, H = out.height, A = Double(W) / Double(H), design = ti.design ?? p.design
        var big = ti; big.behind = true; big.design = nil; big.y = 0.5
        let key = "\(ti.text)|\(design)|\(A)|\(ti.y)"
        if key != lettersKey { lettersKey = key; lettersAt = TitlePainter.windows(big, .modern, aspect: A) }
        let L = lettersAt; guard !L.isEmpty else { return draw(cb, shot: s, at: t, into: out, matte: false, under: false) }
        big.design = .modern      // tall, heavy letters leave the most room for pictures
        // through which letter? a roomy stroke near the middle
        let k = L.indices.min { a, b in func c(_ i: Int) -> Double { abs(L[i].box.cx - 0.5) - L[i].box.w * 0.6 }; return c(a) < c(b) }!
        let c = L[k].inside
        let fly = next?.transition.kind == .into ? Self.fly : 0, x = fly > 0 ? max(0, (t - (s.duration - fly)) / fly) : 0
        let zoom = (1 + 0.045 * min(1, t / s.duration)) * pow(70, pow(x, 2.6) * (0.55 + 0.45 * x))
        func placed(_ b: Box) -> Box { Box(x: c.0 + (b.x - c.0) * zoom, y: c.1 + (b.y - c.1) * zoom, w: b.w * zoom, h: b.h * zoom) }
        // letters share pictures when there are more letters than pictures
        let n = min(s.cells.count, L.count)
        /// `through`: the letter the camera flies into already shows the film behind it.
        func all(_ through: Bool) -> MTLTexture {
            let f = temp(W, H)
            pass(cb, f, "solid") { e in var z = SIMD4<Float>(0.02, 0.02, 0.02, 0.5); e.setFragmentBytes(&z, length: 16, index: 0) }
            if through, let next { draw(cb, shot: next, at: max(-0.68, t - s.duration), into: f, matte: false, under: false) }
            for i in 0..<n {
                let mine = L.indices.filter { $0 * n / L.count == i }
                if through, mine.contains(k) { continue }
                var b = L[mine[0]].box; for m in mine { b = b.union(L[m].box) }
                let e = 0.004; b = Box(x: b.x - e, y: b.y - e, w: b.w + 2 * e, h: b.h + 2 * e)
                draw(cb, shot: s, at: t, into: f, matte: false, under: true, only: (i, placed(b)))
            }
            return f
        }
        // the change happens while the camera is already moving
        let swap = min(1, max(0, (x - 0.12) / 0.5))
        var fill: MTLTexture
        if swap <= 0 || swap >= 1 { fill = all(swap >= 1) } else {
            let a = all(false), b = all(true); fill = temp(W, H)
            var u = TransU(a: .init(1, Float(swap), 1, 0), b: .init(Float(A), 3, 0.5, 0.5))
            pass(cb, fill, "transition") { e in e.setFragmentBytes(&u, length: MemoryLayout<TransU>.stride, index: 0); e.setFragmentTexture(a, index: 0); e.setFragmentTexture(b, index: 1) }
        }
        guard let m = TitlePainter.draw(big, design: design, at: t, width: W, height: H, device: device, zoom: (zoom, c.0, c.1)) else { return }
        pass(cb, out, "window") { e in
            var u = SIMD4<Float>(Float(A), 0, 0, 0)
            e.setFragmentTexture(fill, index: 0); e.setFragmentTexture(m, index: 1); e.setFragmentBytes(&u, length: 16, index: 0)
        }
    }

    static let quadDive = 0.62
    static func wallHold(_ d: Double) -> Double { min(1.5, d * 0.17) }
    /// When the wall has come to rest and the last words may appear.
    static func wallText(_ d: Double) -> Double { wallHold(d) + min(4.4, d * 0.46) }
    struct WallU { var a, b: SIMD4<Float> }
    /// The ending: the camera pulls back until the last picture is one of all of them.
    private func drawWall(_ cb: MTLCommandBuffer, _ s: Shot, at t: Double, into out: MTLTexture) {
        let W = out.width, H = out.height, A = Double(W) / Double(H)
        let mid = temp(W, H)
        var one = s; one.layout = .full
        draw(cb, shot: one, at: t, into: mid, matte: false, under: false)
        let g = Double(AssetStore.grid(s))
        guard g >= 3, let atlas = store.wall(s, aspect: A, wait: final || previewBlocking) else {
            pass(cb, out, "copy") { $0.setFragmentTexture(mid, index: 0) }; return
        }
        // stay with the picture for a moment, then pull back, slower and slower
        let hold = Self.wallHold(s.duration), pull = Self.wallText(s.duration) - hold, e = TitlePainter.sway(min(1, max(0, (t - hold) / pull)) * 0.5 + 0) * 2
        let q = max(0, min(1, (t - hold) / pull)), slow = 0.35 * e + 0.65 * (1 - pow(1 - q, 3))
        let z = exp(log(g * 0.985) * (q <= 0 ? 0 : slow * min(1, q * 6))) * (1 - 0.012 * max(0, t - hold - pull))
        let text = project.titles.filter { $0.style == .closing && t + s.start >= $0.start }.map { min(1, (t + s.start - $0.start) / 0.9) }.max() ?? 0
        var u = WallU(a: .init(Float(z), Float(g), Float(0.018 * min(1, (z - 1) * 0.8)), Float(1 - 0.72 * TitlePainter.sway(text))), b: .init(Float(A), Float(TitlePainter.sway((z - 2.2) / 1.6)), 0, 0))
        pass(cb, out, "wall") { e in
            e.setFragmentBytes(&u, length: MemoryLayout<WallU>.stride, index: 0)
            e.setFragmentTexture(mid, index: 0); e.setFragmentTexture(atlas, index: 1)
        }
    }

    /// Preview only: whatever version of the picture is in memory.
    private func fallback(_ m: MediaItem) -> PhotoAsset? { store.photoIfReady(m, layered: true) ?? store.photoIfReady(m, layered: false) }

    private func planes(_ pb: CVPixelBuffer) -> (MTLTexture, MTLTexture)? {
        func plane(_ i: Int, _ f: MTLPixelFormat) -> MTLTexture? {
            var t: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, texCache, pb, nil, f, CVPixelBufferGetWidthOfPlane(pb, i), CVPixelBufferGetHeightOfPlane(pb, i), i, &t)
            guard let t else { return nil }
            keep.append(t); keep.append(pb)
            return CVMetalTextureGetTexture(t)
        }
        guard let y = plane(0, .r16Unorm), let c = plane(1, .rg16Unorm) else { return nil }
        return (y, c)
    }

    // MARK: Frame

    struct TransU { var a, b: SIMD4<Float> }
    struct GradeU { var a, sh, hi, fx, size: SIMD4<Float> }

    /// The picture with one of the film's titles on it.
    private func lettering(_ cb: MTLCommandBuffer, _ img: MTLTexture, _ title: Title, at t: Double) -> MTLTexture {
        let W = img.width, H = img.height, p = project
        var ti = title, img = img
        if ti.behind, (ti.design ?? p.design) == .quiet { ti.behind = false; ti.y = 0.8 }        // small lettering would simply be hidden
        if ti.behind, people == nil, !stillCutting(at: t) { ti.behind = false }       // no clean cut-out: lettering of a size that can stand in front
        guard let tx = TitlePainter.draw(ti, design: p.design, at: t - ti.start, width: W, height: H, device: device) else { return img }
        let o = temp(W, H)
        let x = t - ti.start, env = min(1, x / 0.6) * min(1, (ti.duration - x) / 0.6)
        var u = SIMD4<Float>(ti.behind && people != nil ? 1 : 0, ti.style == .chapter ? Float(env) : 0, 0.22, Float(W) / Float(H))
        pass(cb, o, "titles") { e in e.setFragmentTexture(img, index: 0); e.setFragmentTexture(tx, index: 1); e.setFragmentTexture(people ?? img, index: 2); e.setFragmentBytes(&u, length: 16, index: 0) }
        img = o
        if ti.outline, ti.behind, let people, let line = TitlePainter.draw(ti, .outline, design: p.design, at: t - ti.start, width: W, height: H, device: device) {
            let o = temp(W, H)
            u.x = 2
            pass(cb, o, "titles") { e in e.setFragmentTexture(img, index: 0); e.setFragmentTexture(line, index: 1); e.setFragmentTexture(people, index: 2); e.setFragmentBytes(&u, length: 16, index: 0) }
            img = o
        }
        return img
    }

    /// Draws the film at time `t` into `out`. Returns the command buffer, already committed.
    @discardableResult
    public func render(at t: Double, into out: MTLTexture, present: MTLDrawable? = nil, wait: Bool = false) -> MTLCommandBuffer? {
        guard let cb = queue.makeCommandBuffer() else { return nil }
        let W = out.width, H = out.height, p = project
        var img = temp(W, H)
        people = nil
        dim = p.titles.filter { $0.behind && ($0.design ?? p.design) != .quiet && t >= $0.start && t < $0.start + $0.duration }.map { min(1, (t - $0.start) / 0.9) * min(1, ($0.start + $0.duration - t) / 0.7) }.max() ?? 0
        var parted: UUID?
        if let i = p.shotIndex(at: t) {
            let s = p.shots[i], next = i + 1 < p.shots.count ? p.shots[i + 1] : nil
            func shot(_ s: Shot, _ prev: Shot?, _ into: MTLTexture) {
                let lt = t - s.start
                if s.layout == .letters, let ti = opening(s) { drawLetters(cb, s, title: ti, next: next, at: lt, into: into); return }
                if s.layout == .wall { drawWall(cb, s, at: lt, into: into); return }
                if s.layout.spatial { drawSpace(cb, s, at: lt, into: into); return }
                let covering = lt < s.covers
                if covering, let prev { draw(cb, shot: prev, at: t - prev.start, into: into, matte: false, under: false) }
                draw(cb, shot: s, at: lt, into: into, matte: Self.needsMatte(p, s), under: covering && prev != nil)
            }
            let prev = i > 0 ? p.shots[i - 1] : nil
            var tr: (Transition, Shot, Shot?, Shot, Double)?
            if let next, ![.cut, .flash, .into].contains(next.transition.kind), next.start - t < next.transition.duration / 2 {
                tr = (next.transition, s, prev, next, (t - (next.start - next.transition.duration / 2)) / next.transition.duration)
            } else if let prev, ![.cut, .into].contains(s.transition.kind), t - s.start < s.transition.duration / 2 {
                tr = (s.transition, prev, i > 1 ? p.shots[i - 2] : nil, s, 0.5 + (t - s.start) / s.transition.duration)
            }
            if let (k, a, pa, b, x) = tr {
                let ta = temp(W, H), tb = temp(W, H)
                shot(a, pa, ta); shot(b, nil, tb)
                var from = ta, line = 0.5 + (b.cells[0].fy - 0.5) * 0.3
                if k.kind == .split, let ti = p.titles.first(where: { $0.style == .hero && $0.start < a.end && $0.end > a.start }) {
                    // the letters part together with the picture
                    parted = ti.id; line = min(0.75, max(0.25, ti.y))
                    from = lettering(cb, ta, ti, at: t)
                }
                let kind = Float(TransitionKind.allCases.firstIndex(of: k.kind)!)
                let f = b.cells[0]
                var u = TransU(a: .init(kind, Float(x), Float(k.dx), Float(k.dy)), b: .init(Float(W) / Float(H), Float(b.start.truncatingRemainder(dividingBy: 17)), Float(0.5 + (f.fx - 0.5) * 0.3), Float(line)))
                pass(cb, img, "transition") { e in
                    e.setFragmentBytes(&u, length: MemoryLayout<TransU>.stride, index: 0)
                    e.setFragmentTexture(from, index: 0); e.setFragmentTexture(tb, index: 1)
                }
            } else { shot(s, prev, img) }
        } else { pass(cb, img, "solid") { e in var c = SIMD4<Float>(0, 0, 0, 0.5); e.setFragmentBytes(&c, length: 16, index: 0) } }

        let letters = p.shotIndex(at: t).flatMap { p.shots[$0].layout == .letters ? opening(p.shots[$0]) : nil }
        for ti in p.titles where t >= ti.start && t < ti.start + ti.duration && ti.id != letters?.id && ti.id != parted { img = lettering(cb, img, ti, at: t) }

        // glow at a quarter of the size
        let gw = max(16, W / 4), gh = max(9, H / 4)
        let g1 = temp(gw, gh), g2 = temp(gw, gh)
        pass(cb, g1, "bright") { $0.setFragmentTexture(img, index: 0) }
        for k in [1.0, 2.2] {
            let s = Float(k * Double(W) / 3840 * 4)
            var u = SIMD4<Float>(s / Float(gw) * 0.7, 0, 0, 0)
            pass(cb, g2, "blur") { e in e.setFragmentTexture(g1, index: 0); e.setFragmentBytes(&u, length: 16, index: 0) }
            u = .init(0, s / Float(gh) * 0.7, 0, 0)
            pass(cb, g1, "blur") { e in e.setFragmentTexture(g2, index: 0); e.setFragmentBytes(&u, length: 16, index: 0) }
        }
        let l = p.look
        func v(_ a: [Double]) -> SIMD4<Float> { .init(Float(a[0]), Float(a[1]), Float(a[2]), 0) }
        let inFade = min(1, t / 0.8), outFade = min(1, max(0, (p.duration - t) / 1.8))
        let frame = (t * (p.fps > 40 ? p.fps / 2 : p.fps)).rounded() // the grain keeps its pace when there are more frames
        var u = GradeU(a: .init(Float(l.exposure), Float(l.contrast), Float(l.saturation), Float(l.fade)), sh: v(l.shadows), hi: v(l.highlights),
                       fx: .init(Float(l.vignette), Float(l.grain), Float(l.halation), Float(frame.truncatingRemainder(dividingBy: 97)) * 0.137),
                       size: .init(Float(W), Float(H), Float(inFade * outFade), Float(max(1, Double(W) / 2200))))
        pass(cb, out, "finish") { e in
            e.setFragmentTexture(img, index: 0); e.setFragmentTexture(g1, index: 1)
            e.setFragmentBytes(&u, length: MemoryLayout<GradeU>.stride, index: 0)
        }
        let k = keep; keep = []
        cb.addCompletedHandler { _ in _ = k.count }
        for (key, tx) in used { pool[key, default: []].append(tx) }
        used = []
        if let present { cb.present(present) }
        cb.commit()
        if wait { cb.waitUntilCompleted() }
        return cb
    }

    /// One finished frame as a picture.
    public func still(at t: Double, width: Int) -> CGImage? {
        let h = Int(Double(width) / project.aspect / 2) * 2
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .shared
        guard let tx = device.makeTexture(descriptor: d) else { return nil }
        render(at: t, into: tx, wait: true)
        var px = [UInt8](repeating: 0, count: width * h * 4)
        tx.getBytes(&px, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, h), mipmapLevel: 0)
        return px.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: width, height: h, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage() }
    }
}

extension Float { var d: Double { Double(self) } }
