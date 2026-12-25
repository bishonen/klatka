import KlatkaCore
import MetalKit
import QuartzCore
import SwiftUI

/// Runs the export renderer live, at screen size.
final class FilmView: NSView {
    weak var player: Player?
    private var renderer: Renderer?
    private let layerM = CAMetalLayer()
    private var link: CADisplayLink?
    private let q = DispatchQueue(label: "klatka.view", qos: .userInteractive)
    private var inFlight = false, needs = true, lastFrame = -1
    var onDrag: ((CGSize, Bool) -> Void)?
    var onZoom: ((Double, Bool) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerM.pixelFormat = .bgra8Unorm; layerM.framebufferOnly = false; layerM.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layerM.contentsGravity = .resizeAspect; layerM.backgroundColor = CGColor(gray: 0.085, alpha: 1)
        layer = layerM
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }

    func show(_ p: Project) {
        if renderer == nil { renderer = try? Renderer(project: p, final: false); layerM.device = renderer?.device; renderer?.onArrival = { [weak self] in DispatchQueue.main.async { self?.dirty() } } }
        q.async { [weak self] in self?.renderer?.project = p }
        needs = true; needsLayout = true
        let t = player?.now ?? 0
        q.async { [weak self] in self?.renderer?.prepare(from: t) }
    }
    func upgraded() { q.async { [weak self] in self?.renderer?.resetClips(); DispatchQueue.main.async { self?.dirty() } } }
    func still() -> CGImage? { guard let r = renderer, let p = player else { return nil }; return q.sync { r.still(at: min(p.now, max(0, r.project.duration - 0.02)), width: 1280) } }
    /// Finished pictures of a few moments, nil where the material isn't there yet.
    func stills(_ ts: [Double], width: Int) async -> [CGImage?] {
        guard let r = renderer else { return ts.map { _ in nil } }
        return await withCheckedContinuation { c in
            q.async {
                for t in ts { r.prepare(from: t, ahead: 0.05) }
                let until = Date().addingTimeInterval(0.5)
                while !ts.allSatisfy({ r.isReady(at: $0) }), Date() < until { usleep(8000) }
                c.resume(returning: ts.map { r.isReady(at: $0) ? r.still(at: $0, width: width) : nil })
            }
        }
    }
    func ready(at t: Double) -> Bool { guard let r = renderer else { return false }; return q.sync { r.isReady(at: t) } }
    func dirty() { needs = true; let t = player?.shown ?? 0, d = player?.skim == nil ? 4.0 : 0.4; q.async { [weak self] in self?.renderer?.prepare(from: t, ahead: d) } }

    override func layout() {
        super.layout()
        guard let p = renderer?.project ?? player?.project, bounds.width > 10 else { return }
        let s = window?.backingScaleFactor ?? 2, a = p.aspect
        var w = min(bounds.width, bounds.height * a) * s
        w = min(w, a > 1 ? 1920 : 1080)
        layerM.drawableSize = CGSize(width: (w / 2).rounded() * 2, height: (w / a / 2).rounded() * 2)
        needs = true
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate(); link = nil
        guard window != nil else { return }
        link = displayLink(target: self, selector: #selector(tick)); link?.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        guard let r = renderer, let pl = player, !inFlight, layerM.drawableSize.width > 1 else { return }
        let t = min(pl.shown, max(0, r.project.duration - 0.02)), f = Int((t * r.project.fps).rounded(.down))
        guard needs || (pl.playing && f != lastFrame) else { return }
        inFlight = true; needs = false; lastFrame = f
        let playing = pl.playing
        q.async { [weak self] in
            guard let self else { return }
            defer { DispatchQueue.main.async { self.inFlight = false } }
            if playing, f % 8 == 0 { r.prepare(from: t) }
            // until the material is there, keep showing the last picture
            guard r.isReady(at: t) else { r.prepare(from: t); DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.needs = true }; return }
            autoreleasepool {
                guard let d = self.layerM.nextDrawable() else { return }
                r.render(at: Double(f) / r.project.fps, into: d.texture, present: d)
            }
        }
    }
    override func mouseDragged(with e: NSEvent) { onDrag?(CGSize(width: e.deltaX / bounds.width, height: e.deltaY / bounds.height), false) }
    override func mouseUp(with e: NSEvent) { onDrag?(.zero, true) }
    override func magnify(with e: NSEvent) { onZoom?(e.magnification, e.phase == .ended || e.phase == .cancelled) }
}

struct FilmPreview: NSViewRepresentable {
    @ObservedObject var model: Model
    func makeNSView(context: Context) -> FilmView {
        let v = FilmView(frame: .zero)
        model.player.view = v
        var started = false
        v.onDrag = { [weak model] d, end in
            guard let model else { return }
            if end { started = false; return }
            // a chosen title moves up and down, a chosen shot is reframed
            if let id = model.titleID, let t = model.project?.titles.first(where: { $0.id == id }), t.style == .hero {
                if !started { model.mark(); started = true }
                model.title(id) { $0.y = min(0.85, max(0.15, $0.y + d.height)) }; return
            }
            guard let i = model.selected, model.project?.shots[i].layout != .letters else { return }
            if !started { model.mark(); started = true; let t = model.player.now; model.nudge { p in let s = p.shots[i]; for k in s.cells.indices { p.shots[i].cells[k].hold(at: t - s.start, of: s.duration) } } }
            model.nudge { p in for k in p.shots[i].cells.indices {
                let c = p.shots[i].cells[k], z = c.from.zoom, a = c.item.aspect, w = min(1, p.aspect / a) / z, h = min(1, a / p.aspect) / z
                // no further than the picture goes, or letting go would feel sticky
                func move(_ f: inout Framing) { f.cx = min(1 - w / 2, max(w / 2, f.cx - d.width * w)); f.cy = min(1 - h / 2, max(h / 2, f.cy - d.height * h)) }
                move(&p.shots[i].cells[k].from); move(&p.shots[i].cells[k].to)
            } }
        }
        var zooming = false
        v.onZoom = { [weak model] m, end in
            guard let model, let i = model.selected else { return }
            if end { zooming = false; return }
            if !zooming { model.mark(); zooming = true }
            model.nudge { p in for k in p.shots[i].cells.indices { let z = p.shots[i].cells[k].from.zoom, n = min(3, max(1, z * (1 + m))); p.shots[i].cells[k].from.zoom = n; p.shots[i].cells[k].to.zoom *= n / z } }
        }
        return v
    }
    func updateNSView(_ v: FilmView, context: Context) {}
}
