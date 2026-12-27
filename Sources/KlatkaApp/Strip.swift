import AppKit
import Combine
import KlatkaCore
import SwiftUI

extension TransitionKind {
    var icon: String {
        switch self {
        case .cut: "scissors"; case .dissolve: "circle.lefthalf.filled"; case .whip: "wind"; case .push: "arrow.up.left.and.arrow.down.right"
        case .depth: "square.3.layers.3d"; case .leak: "sun.max.fill"; case .dip: "moon.fill"; case .flash: "bolt.fill"
        case .focus: "camera.aperture"; case .into: "character"; case .slide: "arrow.right.to.line"
        case .tiles: "square.grid.2x2.fill"; case .strips: "rectangle.split.3x1.fill"; case .aperture: "circle.hexagongrid.fill"
        case .spin: "arrow.clockwise"; case .glass: "water.waves"; case .split: "rectangle.split.1x2.fill"
        }
    }
}
extension ShotLayout {
    var icon: String {
        switch self {
        case .full: "rectangle"; case .duo: "rectangle.split.2x1"; case .trio: "rectangle.split.3x1"; case .letters: "character"; case .wall: "square.grid.3x3.fill"
        case .quad: "square.grid.2x2"; case .prints: "photo.stack"; case .gallery: "rectangle.portrait.on.rectangle.portrait.angled"; case .rewind: "clock.arrow.circlepath"; case .map: "map"; case .whole: "rectangle.portrait.center.inset.filled"
        }
    }
}
extension Shot {
    /// Small signs for everything about this shot that isn't plain.
    var signs: [String] {
        var f: [String] = []
        if sound > 0 { f.append("speaker.wave.2.fill") }
        if ![ShotLayout.full, .duo, .trio, .whole].contains(layout) { f.append(layout.icon) }
        if pop != nil { f.append("person.and.background.dotted") }
        if run != nil { f.append("forward.frame.fill") }
        if cells[0].play != .forward { f.append(cells[0].play.icon) }
        return f
    }
}
extension Play { var icon: String { switch self { case .forward: "arrow.right"; case .backward: "backward.fill"; case .boomerang: "arrow.left.arrow.right"; case .stutter: "repeat" } } }

/// What a drag between the panels and the timeline carries.
enum Carry {
    static func item(_ m: MediaItem) -> String { "klatka-item:" + m.id }
    static func shot(_ i: Int) -> String { "klatka-shot:\(i)" }
    static func item(in s: String) -> String? { s.hasPrefix("klatka-item:") ? String(s.dropFirst("klatka-item:".count)) : nil }
    static func shot(in s: String) -> Int? { s.hasPrefix("klatka-shot:") ? Int(s.dropFirst("klatka-shot:".count)) : nil }
}

struct Strip: NSViewRepresentable {
    @ObservedObject var model: Model
    func makeNSView(context: Context) -> NSScrollView {
        let s = NSScrollView(); s.hasHorizontalScroller = true; s.autohidesScrollers = true; s.scrollerStyle = .overlay; s.drawsBackground = false
        s.horizontalScrollElasticity = .automatic; s.verticalScrollElasticity = .none
        let v = StripView(model); s.documentView = v
        return s
    }
    func updateNSView(_ s: NSScrollView, context: Context) { (s.documentView as? StripView)?.update() }
}

/// The film as a strip of pictures over the song. Draws only what is visible.
final class StripView: NSView {
    private let model: Model
    private var scale = 34.0
    private let left = 18.0
    private let rulerH = 17.0, chapterH = 21.0, titleH = 19.0
    private var titleY: Double { rulerH + chapterH + 3 }
    private var stripY: Double { titleY + titleH + 5 }
    private var stripH: Double { max(60, (bounds.height - stripY - 12 - 14) * 0.60) }
    private var waveY: Double { stripY + stripH + 9 }
    private var waveH: Double { max(24, bounds.height - waveY - 14) }
    private let needle = NSView(), ghost = NSView()
    private var bag = Set<AnyCancellable>()

    enum Hit: Equatable { case time, cut(Int), badge(Int), shot(Int), title(UUID, Int), chapter(Int), none }
    private enum Drag { case scrub, cut(Int, marked: Bool, left: Bool), slip(Int, from: Double, marked: Bool), shot(Int, moved: Bool), title(UUID, Int, Title, marked: Bool) }
    private var hover = Hit.none, drag: Drag?, downX = 0.0, plain = false
    private var dropAt: (shot: Int, side: Int)?         // -1 before, 0 instead of, 1 after
    private var carrying: (from: Int, to: Int, x: Double)?

    init(_ m: Model) {
        model = m; super.init(frame: .zero)
        for (v, c) in [(ghost, NSColor.white.withAlphaComponent(0.55)), (needle, NSColor(Ink.amber))] { v.wantsLayer = true; v.layer?.backgroundColor = c.cgColor; addSubview(v) }
        ghost.isHidden = true
        registerForDraggedTypes([.string])
        m.player.$time.receive(on: RunLoop.main).sink { [weak self] t in self?.follow(t) }.store(in: &bag)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    private func x(_ t: Double) -> Double { left + t * scale }
    private func t(_ x: Double) -> Double { max(0, (x - left) / scale) }

    // for the self-test
    func place(of t: Double) -> Double { x(t) }
    var midStrip: Double { stripY + stripH / 2 }
    var midTitle: Double { titleY + titleH / 2 }

    // MARK: Size and position

    func update() {
        guard let c = enclosingScrollView?.contentView else { return }
        let h = c.bounds.height
        if abs(scale - model.zoom) > 0.001 {
            // keep the playhead (or the middle) where it is on screen
            let p = x(model.player.now), vis = c.bounds, keep = p > vis.minX && p < vis.maxX ? model.player.now : t(vis.midX), at = x(keep) - vis.minX
            zoom(to: model.zoom, around: keep, at: at)
        }
        let w = max(c.bounds.width, (model.project?.duration ?? 0) * scale + left + 60)
        if abs(frame.width - w) > 0.5 || abs(frame.height - h) > 0.5 { setFrameSize(NSSize(width: w, height: h)) }
        place(); needsDisplay = true
    }
    private func zoom(to z: Double, around k: Double, at screenX: Double) {
        guard let c = enclosingScrollView?.contentView else { return }
        scale = z
        setFrameSize(NSSize(width: max(c.bounds.width, (model.project?.duration ?? 0) * scale + left + 60), height: c.bounds.height))
        c.scroll(to: NSPoint(x: max(0, min(frame.width - c.bounds.width, x(k) - screenX)), y: 0)); enclosingScrollView?.reflectScrolledClipView(c)
        place(); needsDisplay = true
    }
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let c = enclosingScrollView?.contentView else { return }
        c.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: c, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.update() } }
    }
    private func place() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        needle.frame = NSRect(x: x(model.player.time) - 0.75, y: 2, width: 1.5, height: bounds.height - 14)
        if let s = model.player.skim { ghost.isHidden = false; ghost.frame = NSRect(x: x(s) - 0.5, y: stripY, width: 1, height: waveY + waveH - stripY) } else { ghost.isHidden = true }
        CATransaction.commit()
    }
    private func follow(_ now: Double) {
        place()
        guard drag == nil, let c = enclosingScrollView?.contentView else { return }
        let p = x(now), v = c.bounds
        if p < v.minX + 4 || p > v.maxX - (model.player.playing ? 60 : 4) {
            let to = max(0, min(frame.width - v.width, model.player.playing ? p - v.width * 0.12 : p - v.width / 2))
            NSAnimationContext.runAnimationGroup { a in a.duration = 0.35; a.allowsImplicitAnimation = true; c.animator().setBoundsOrigin(NSPoint(x: to, y: 0)) }
            enclosingScrollView?.reflectScrolledClipView(c)
        }
    }

    // MARK: Drawing

    private static func text(_ s: String, _ f: NSFont, _ c: NSColor) -> NSAttributedString { NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: c]) }
    private static let small = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium), edge = NSFont.monospacedSystemFont(ofSize: 9, weight: .bold)
    private static let serif = NSFont(descriptor: NSFont.systemFont(ofSize: 13, weight: .semibold).fontDescriptor.withDesign(.serif)!, size: 13)!
    private static let amber = NSColor(Ink.amber), line = NSColor(Ink.line), dim = NSColor(Ink.dim), faint = NSColor(Ink.faint), white = NSColor(Ink.text)
    private static var icons: [String: NSImage] = [:]
    private static func icon(_ n: String, _ s: CGFloat, _ c: NSColor) -> NSImage? {
        let k = "\(n)\(s)\(c.hashValue)"
        if let i = icons[k] { return i }
        let i = NSImage(systemSymbolName: n, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: s, weight: .semibold).applying(.init(paletteColors: [c])))
        icons[k] = i; return i
    }
    private func put(_ n: String, _ s: CGFloat, _ c: NSColor, _ at: NSPoint) { if let i = Self.icon(n, s, c) { i.draw(in: NSRect(x: at.x - i.size.width / 2, y: at.y - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) } }

    private func picture(_ g: CGContext, _ i: CGImage, _ r: NSRect, focus: (Double, Double)) {
        let a = Double(i.width) / Double(i.height), h = max(r.height, r.width / a), w = h * a
        let ox = min(0, max(r.width - w, r.width / 2 - focus.0 * w)), oy = min(0, max(r.height - h, r.height / 2 - focus.1 * h))
        g.saveGState(); g.clip(to: r)
        g.translateBy(x: r.minX + ox, y: r.minY + oy + h); g.scaleBy(x: 1, y: -1); g.interpolationQuality = .medium
        g.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h)); g.restoreGState()
    }

    override func draw(_ dirty: NSRect) {
        guard let p = model.project, let g = NSGraphicsContext.current?.cgContext else { return }
        let t0 = t(dirty.minX) - 1, t1 = t(dirty.maxX) + 1
        // --- time
        let steps = [0.5, 1, 2, 5, 10, 15, 30, 60, 120.0], step = steps.first { $0 * scale > 62 } ?? 120
        for k in stride(from: max(0, (t0 / step).rounded(.down) * step), through: min(p.duration, t1), by: step) {
            Self.line.setFill(); NSRect(x: x(k), y: 10, width: 1, height: 6).fill()
            Self.text(step < 1 ? String(format: "%.1f", k) : clock(k), Self.small, Self.faint).draw(at: NSPoint(x: x(k) + 4, y: 3))
        }
        // --- chapters
        for ch in p.chapters where ch.to > ch.from && ch.to > t0 && ch.from < t1 {
            let r = NSRect(x: x(ch.from) + 1, y: rulerH, width: (ch.to - ch.from) * scale - 2, height: chapterH - 2)
            NSColor(white: 1, alpha: 0.045).setFill(); NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            // the name stays in view while its chapter is
            let vx = max(r.minX + 7, min(r.maxX - 40, visibleRect.minX + 8)), s = Self.text(ch.title, Self.serif, Self.white)
            g.saveGState(); g.clip(to: r.insetBy(dx: 3, dy: 0)); s.draw(at: NSPoint(x: vx, y: r.minY + 1))
            if r.maxX - vx > s.size().width + 60 { Self.text(ch.sub, NSFont.systemFont(ofSize: 10), Self.faint).draw(at: NSPoint(x: vx + s.size().width + 8, y: r.minY + 4)) }
            g.restoreGState()
        }
        // --- titles
        for ti in p.titles where ti.end > t0 && ti.start < t1 {
            let r = titleRect(ti), on = model.titleID == ti.id, over: Bool = { if case .title(let id, _) = hover { return id == ti.id }; return false }()
            (on ? Self.amber : NSColor(red: 0.36, green: 0.31, blue: 0.22, alpha: over ? 1 : 0.8)).setFill()
            NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3).fill()
            g.saveGState(); g.clip(to: r.insetBy(dx: 5, dy: 0))
            put("textformat", 8, on ? .black : Self.amber, NSPoint(x: r.minX + 12, y: r.midY))
            Self.text(ti.text.isEmpty ? "Title" : ti.text, NSFont.systemFont(ofSize: 11, weight: .medium), on ? .black : Self.white).draw(at: NSPoint(x: r.minX + 22, y: r.minY + 2.5))
            g.restoreGState()
        }
        // --- pictures
        for (i, s) in p.shots.enumerated() where s.end > t0 && s.start < t1 { shot(g, p, i, s) }
        if let c = carrying, p.shots.indices.contains(c.to) {
            let s = p.shots[c.to], at = c.to > c.from ? x(s.end) : x(s.start)
            Self.amber.setFill(); NSRect(x: at - 1.5, y: stripY - 3, width: 3, height: stripH + 6).fill()
            if let i = Thumbs.shared.cached(p.shots[c.from].cells[0].item, at: time(p.shots[c.from], 0.4)) { g.saveGState(); g.setAlpha(0.8); picture(g, i, NSRect(x: c.x - 48, y: stripY + stripH / 2 - 32, width: 96, height: 64), focus: (0.5, 0.5)); g.restoreGState() }
        }
        // the time a shot gives up while its end is being dragged: a new picture will go there
        if case .cut(let i, true, let left) = drag, let z = model.trim, !plain, left ? z.now < z.was : z.now > z.was, model.fills(p, next: left ? i : i - 1, gap: abs(z.now - z.was)) {
            let r = NSRect(x: x(min(z.was, z.now)) + 1, y: stripY, width: abs(z.now - z.was) * scale - 2, height: stripH), b = NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4)
            NSColor(Ink.base).setFill(); b.fill(); Self.amber.withAlphaComponent(0.22).setFill(); b.fill(); Self.amber.setStroke(); b.lineWidth = 1.5; b.setLineDash([5, 4], count: 2, phase: 0); b.stroke()
            put("plus", min(16, max(8, r.width * 0.3)), Self.amber, NSPoint(x: r.midX, y: r.midY))
        }
        // --- song
        if let m = p.music { song(m, p, t0, t1) }
    }

    private func time(_ s: Shot, _ u: Double) -> Double? { let c = s.cells[0]; return c.item.kind == .video ? c.sourceTime(s.duration * u, s.duration) : nil }

    private func shot(_ g: CGContext, _ p: Project, _ i: Int, _ s: Shot) {
        let r = NSRect(x: x(s.start) + 0.75, y: stripY, width: max(2, s.duration * scale - 1.5), height: stripH)
        let on = model.chosen.contains(i), clip = NSBezierPath(roundedRect: r, xRadius: min(4, r.width / 2), yRadius: 4)
        g.saveGState(); clip.addClip()
        NSColor(Ink.well).setFill(); r.fill()
        func load(_ m: MediaItem, _ at: Double?, _ q: NSRect, _ f: (Double, Double)) {
            if let img = Thumbs.shared.cached(m, at: at) { picture(g, img, q, focus: f) }
            else { Thumbs.shared.load(m, at: at) { [weak self] im in if im != nil { self?.setNeedsDisplay(q) } } }
        }
        if s.cells.count > 1 {
            let n = Double(s.cells.count)
            for (j, c) in s.cells.enumerated() { load(c.item, c.item.kind == .video ? c.sourceTime(s.duration * 0.4, s.duration) : nil, NSRect(x: r.minX + r.width * Double(j) / n, y: r.minY, width: r.width / n - (j < s.cells.count - 1 ? 1 : 0), height: r.height), (c.fx, c.fy)) }
        } else {
            // a long shot shows how it goes on
            let c = s.cells[0], full = r.height * 1.5, n = max(1, Int((r.width / full).rounded(.up)))
            for k in 0..<n where r.minX + Double(k) * r.width / Double(n) < visibleRect.maxX && r.minX + Double(k + 1) * r.width / Double(n) > visibleRect.minX {
                load(c.item, n == 1 ? time(s, 0.4) : time(s, (Double(k) + 0.5) / Double(n)), NSRect(x: r.minX + Double(k) * r.width / Double(n), y: r.minY, width: r.width / Double(n), height: r.height), (c.fx, c.fy))
            }
        }
        // a dark foot for the marks
        if r.width > 26 {
            NSGradient(colors: [.black.withAlphaComponent(0), .black.withAlphaComponent(0.62)])?.draw(in: NSRect(x: r.minX, y: r.maxY - 24, width: r.width, height: 24), angle: 90)
            Self.text("\(i + 1)", Self.edge, .white.withAlphaComponent(0.85)).draw(at: NSPoint(x: r.minX + 5, y: r.maxY - 15))
            var f: [String] = []
            if s.locked { f.append("lock.fill") }; f += s.signs
            if s.cells[0].rateIn != 1 || s.cells[0].rateOut != 1, s.cells[0].item.kind == .video { f.append(s.cells[0].rateIn == s.cells[0].rateOut && s.cells[0].rateIn < 1 ? "tortoise.fill" : "gauge.with.needle") }
            for (k, n) in f.enumerated() where r.width > 40 + Double(k) * 14 { put(n, 8, Self.amber, NSPoint(x: r.maxX - 9 - Double(k) * 14, y: r.maxY - 9)) }
        }
        if s.sound > 0 { Self.amber.withAlphaComponent(0.9).setFill(); NSRect(x: r.minX, y: r.maxY - 2, width: r.width, height: 2).fill() }
        if let d = dropAt, d.shot == i {
            Self.amber.withAlphaComponent(0.45).setFill(); (d.side == 0 ? r : NSRect(x: d.side < 0 ? r.minX : r.midX, y: r.minY, width: r.width / 2, height: r.height)).fill()
        }
        if !model.shows(s) { NSColor(Ink.base).withAlphaComponent(0.78).setFill(); r.fill() }
        if case .shot(let h) = hover, h == i, !on { NSColor.white.withAlphaComponent(0.07).setFill(); r.fill() }
        if let c = carrying, c.from == i { NSColor.black.withAlphaComponent(0.55).setFill(); r.fill() }
        g.restoreGState()
        if on { Self.amber.setStroke(); let b = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4); b.lineWidth = 2.5; b.stroke() }
        guard i > 0 else { return }
        // the cut: a handle when the mouse is there, a sign when it is more than a cut
        let active: Bool = { if case .cut(let k) = hover, k == i { return true }; if case .cut(let k, _, _) = drag, k == i { return true }; return false }()
        if active { Self.amber.setFill(); NSBezierPath(roundedRect: NSRect(x: x(s.start) - 2, y: stripY - 2, width: 4, height: stripH + 4), xRadius: 2, yRadius: 2).fill() }
        if s.transition.kind != .cut || hover == .badge(i) || active {
            let c = badge(i, s), big = hover == .badge(i)
            NSColor.black.withAlphaComponent(0.85).setFill(); NSBezierPath(ovalIn: c.insetBy(dx: -1.5, dy: -1.5)).fill()
            (s.transition.kind == .cut ? NSColor(white: 0.32, alpha: 1) : big ? Self.amber : NSColor(white: 0.93, alpha: 1)).setFill(); NSBezierPath(ovalIn: c).fill()
            put(s.transition.kind == .cut ? "plus" : s.transition.kind.icon, 8.5, s.transition.kind == .cut ? .white : .black, NSPoint(x: c.midX, y: c.midY))
        }
    }
    private func badge(_ i: Int, _ s: Shot) -> NSRect { NSRect(x: x(s.start) - 9, y: stripY + stripH * 0.5 - 9, width: 18, height: 18) }
    private func titleRect(_ ti: Title) -> NSRect { NSRect(x: x(ti.start), y: titleY, width: max(14, ti.duration * scale), height: titleH) }

    private var loud: (Int, Double)?
    /// Songs differ in level; the loudest moments always fill the lane.
    private func loudest(_ m: MusicAnalysis) -> Double {
        if let l = loud, l.0 == m.waveform.count { return l.1 }
        let s = m.waveform.sorted(), v = max(0.05, Double(s.isEmpty ? 1 : s[s.count * 98 / 100])); loud = (m.waveform.count, v); return v
    }
    private func song(_ m: MusicAnalysis, _ p: Project, _ t0: Double, _ t1: Double) {
        for s in m.sections where s.end > t0 && s.start < t1 {
            Self.amber.withAlphaComponent(0.035 + 0.13 * s.energy).setFill(); NSRect(x: x(s.start), y: waveY, width: (s.end - s.start) * scale - 1, height: waveH).fill()
        }
        let top = loudest(m), mid = waveY + waveH / 2 - 3, n = m.waveform.count, by = max(1, Int((2.4 / scale * 20).rounded(.up)))
        NSColor(white: 0.52, alpha: 1).setFill()
        var i = max(0, Int(t0 * 20) / by * by)
        while i < min(n, Int(t1 * 20)) {
            let v = min(1, Double(m.waveform[i..<min(n, i + by)].max() ?? 0) / top), h = max(1, pow(v, 1.7) * (waveH - 16))
            NSRect(x: x(Double(i) / 20), y: mid - h / 2, width: max(1, Double(by) / 20 * scale - 0.9), height: h).fill(); i += by
        }
        if m.beatPeriod * scale > 5 {
            for (k, b) in m.beats.enumerated() where b > t0 && b < t1 { let d = m.isDownbeat(k); (d ? Self.dim : Self.faint).setFill(); NSRect(x: x(b), y: waveY + waveH - (d ? 8 : 4), width: 1, height: d ? 8 : 4).fill() }
        }
        // every cut, carried down to the beat it sits on
        Self.amber.withAlphaComponent(0.5).setFill()
        for s in p.shots.dropFirst() where s.start > t0 && s.start < t1 { NSRect(x: x(s.start) - 0.5, y: stripY + stripH, width: 1, height: waveY + waveH - stripY - stripH).fill() }
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    func hit(_ q: NSPoint) -> Hit {
        guard let p = model.project else { return .none }
        if q.y < rulerH { return .time }
        if q.y < titleY - 2 { return p.chapters.firstIndex { q.x >= x($0.from) && q.x < x($0.to) }.map(Hit.chapter) ?? .time }
        if q.y < stripY - 2 {
            for ti in p.titles.reversed() { let r = titleRect(ti); if r.insetBy(dx: -4, dy: 0).contains(q) { return .title(ti.id, q.x < r.minX + 5 ? -1 : q.x > r.maxX - 5 ? 1 : 0) } }
            return .time
        }
        if q.y > stripY + stripH + 2 { return .time }
        guard let i = p.shotIndex(at: t(q.x)), t(q.x) <= p.duration else { return .none }
        for k in [i, i + 1] where k > 0 && k < p.shots.count {
            if badge(k, p.shots[k]).insetBy(dx: -2, dy: -2).contains(q) { return .badge(k) }
            // on very short shots the handle must not cover everything
            let room = min(7, min(p.shots[k].duration, p.shots[k - 1].duration) * scale * 0.3)
            if abs(q.x - x(p.shots[k].start)) < room { return .cut(k) }
        }
        return .shot(i)
    }

    override func mouseMoved(with e: NSEvent) {
        let q = convert(e.locationInWindow, from: nil), h = hit(q)
        if h != hover { hover = h; needsDisplay = true; tip(h) }
        switch h {
        case .cut: NSCursor.resizeLeftRight.set()
        case .title(_, let s): (s == 0 ? NSCursor.openHand : .resizeLeftRight).set()
        case .badge: NSCursor.pointingHand.set()
        case .shot where e.modifierFlags.contains(.option): NSCursor.openHand.set()
        default: NSCursor.arrow.set()
        }
        guard model.skimming, !model.player.playing, let p = model.project else { return }
        switch h { case .shot, .cut, .badge: model.player.skim = min(p.duration - 0.03, t(q.x)); default: model.player.skim = nil }
        place()
    }
    override func mouseExited(with e: NSEvent) { hover = .none; model.player.skim = nil; NSCursor.arrow.set(); place(); needsDisplay = true }
    private func tip(_ h: Hit) {
        guard let p = model.project else { return }
        switch h {
        case .badge(let i): toolTip = p.shots[i].transition.kind.title + ": " + p.shots[i].transition.kind.hint.lowercased()
        case .shot(let i): toolTip = p.shots[i].why.isEmpty ? nil : "\(i + 1): " + p.shots[i].why
        case .cut: toolTip = model.filling ? "Take a shot by its end and make it shorter: a new picture fills the time. ⇧ lets the neighbour get longer instead, ⌥ ignores the beat" : "Drag to move the cut, ⌥ to ignore the beat"
        default: toolTip = nil
        }
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(nil)
        let q = convert(e.locationInWindow, from: nil), m = e.modifierFlags; downX = q.x
        guard let p = model.project else { return }
        switch hit(q) {
        case .time, .none: drag = .scrub; model.player.seek(t(q.x))
        case .chapter(let k): drag = .scrub; model.player.seek(p.chapters[k].from)
        case .badge(let i): menu(transitions: i).popUp(positioning: nil, at: NSPoint(x: q.x - 10, y: q.y + 14), in: self)
        case .cut(let i): drag = .cut(i, marked: false, left: q.x < x(p.shots[i].start)); plain = m.contains(.shift)
        case .title(let id, let side):
            model.titleID = id
            if let ti = p.titles.first(where: { $0.id == id }) { drag = .title(id, side, ti, marked: false); if !model.player.playing, !(ti.start...ti.end).contains(model.player.now) { model.player.seek(ti.start + min(1.6, ti.duration * 0.6)) } }
        case .shot(let i):
            if e.clickCount == 2 { model.player.seek(p.shots[i].start); model.player.play(); return }
            if m.contains(.option), p.shots[i].cells[0].item.kind == .video, p.shots[i].single { model.select(i); drag = .slip(i, from: p.shots[i].cells[0].sourceIn, marked: false); NSCursor.closedHand.set(); return }
            if m.contains(.shift) || m.contains(.command) { model.select(i, extend: m.contains(.shift), toggle: m.contains(.command)); return }
            drag = .shot(i, moved: false)
        }
    }
    override func mouseDragged(with e: NSEvent) {
        let q = convert(e.locationInWindow, from: nil); guard let p = model.project else { return }
        if abs(q.x - downX) > 3 { autoscroll(with: e) }
        switch drag {
        case .scrub: model.player.seek(t(q.x))
        case .cut(let i, let marked, let left):
            if !marked { guard abs(q.x - downX) > 2 else { return }; model.player.pause(); model.mark(); model.trim = .init(slip: false, shot: i, was: p.shots[i].start, now: p.shots[i].start, beat: true); drag = .cut(i, marked: true, left: left) }
            plain = e.modifierFlags.contains(.shift)
            model.moveCut(i, to: t(q.x), free: e.modifierFlags.contains(.option))
        case .slip(let i, let from, let marked):
            if !marked { guard abs(q.x - downX) > 2 else { return }; model.player.pause(); model.mark(); model.trim = .init(slip: true, shot: i, was: from, now: from, beat: false); drag = .slip(i, from: from, marked: true) }
            // dragging the picture to the left shows what comes later, as if pulling the film
            model.slip(i, to: from - (q.x - downX) / scale * max(0.3, p.shots[i].cells[0].rateIn))
        case .shot(let i, let moved):
            if !moved { guard abs(q.x - downX) > 8 else { return }; drag = .shot(i, moved: true); NSCursor.closedHand.set() }
            if let j = p.shotIndex(at: t(q.x)) { carrying = (i, j, Double(q.x)); needsDisplay = true }
        case .title(let id, let side, let old, let marked):
            if !marked { guard abs(q.x - downX) > 2 else { return }; model.mark(); drag = .title(id, side, old, marked: true) }
            let d = (q.x - downX) / scale, snap = { (v: Double) -> Double in
                // titles like to begin and end with a shot
                let near = p.shots.map(\.start).min { abs($0 - v) < abs($1 - v) } ?? v; return !e.modifierFlags.contains(.option) && abs(near - v) * self.scale < 7 ? near : v }
            model.title(id) { ti in
                switch side {
                case 0: ti.start = max(0, min(p.duration - 0.5, snap(old.start + d)))
                case -1: let a = max(0, min(old.end - 0.6, snap(old.start + d))); ti.start = a; ti.duration = old.end - a
                default: ti.duration = max(0.6, snap(old.end + d) - old.start)
                }
            }
        case nil: break
        }
    }
    override func mouseUp(with e: NSEvent) {
        let d = drag; drag = nil; NSCursor.arrow.set()
        switch d {
        case .cut(let i, let marked, let left) where marked: let at = model.trim?.now; model.trim = nil; model.settleCut(i, left: left, plain: e.modifierFlags.contains(.shift)); if let at { model.player.seek(at) }; model.fetchOriginals()
        case .slip(_, _, let marked) where marked: model.trim = nil; model.fetchOriginals()
        case .cut(let i, _, _): model.select(i); model.player.seek(model.project?.shots[i].start ?? 0)
        case .shot(let i, let moved):
            if moved, let c = carrying { if e.modifierFlags.contains(.option) { model.exchange(c.from, c.to) } else { model.moveShot(c.from, to: c.to) } }
            else { model.select(i); if !model.player.playing { model.player.seek(t(downX)) } }
        case .title(_, _, _, let marked) where marked: model.project.map { p in model.nudge { $0.titles = p.titles.sorted { $0.start < $1.start } } }
        default: break
        }
        carrying = nil; needsDisplay = true
    }

    override func magnify(with e: NSEvent) {
        let q = convert(e.locationInWindow, from: nil), z = min(Self.zooms.upperBound, max(Self.zooms.lowerBound, scale * (1 + e.magnification)))
        let k = t(q.x), at = q.x - (enclosingScrollView?.contentView.bounds.minX ?? 0)
        zoom(to: z, around: k, at: at); model.zoom = z
    }
    static let zooms = 4.0...260.0
    override func scrollWheel(with e: NSEvent) {
        // a mouse wheel moves along the film, with ⌘ it zooms
        if e.modifierFlags.contains(.command) {
            let q = convert(e.locationInWindow, from: nil), z = min(Self.zooms.upperBound, max(Self.zooms.lowerBound, scale * exp(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.008 : 0.08))))
            let at = q.x - (enclosingScrollView?.contentView.bounds.minX ?? 0); zoom(to: z, around: t(q.x), at: at); model.zoom = z; return
        }
        if !e.hasPreciseScrollingDeltas, e.scrollingDeltaX == 0, let c = enclosingScrollView?.contentView {
            c.scroll(to: NSPoint(x: max(0, min(frame.width - c.bounds.width, c.bounds.minX - e.scrollingDeltaY * 28)), y: 0)); enclosingScrollView?.reflectScrolledClipView(c); return
        }
        super.scrollWheel(with: e)
    }

    // MARK: Menus

    private func add(_ m: NSMenu, _ title: String, _ icon: String? = nil, key: String = "", on: Bool = false, _ f: @escaping () -> Void) {
        let i = Pick(title: title, f); i.state = on ? .on : .off; if let icon { i.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil) }
        if !key.isEmpty { i.keyEquivalent = key; i.keyEquivalentModifierMask = [] }
        m.addItem(i)
    }
    func menu(transitions i: Int) -> NSMenu {
        let m = NSMenu(); guard let p = model.project, p.shots.indices.contains(i) else { return m }
        let opens = i > 0 && p.shots[i - 1].layout == .letters
        for k in TransitionKind.allCases where k != .into || opens { add(m, k.title, k.icon, on: p.shots[i].transition.kind == k) { [model] in model.transition(i, k) }; m.items.last?.subtitle = k.hint }
        return m
    }
    override func menu(for e: NSEvent) -> NSMenu? {
        let q = convert(e.locationInWindow, from: nil), m = NSMenu(); guard let p = model.project else { return nil }
        switch hit(q) {
        case .shot(let i):
            if !model.chosen.contains(i) { model.select(i) }
            let many = model.chosen.count > 1, s = p.shots[i]
            if !many {
                if s.layout != .letters { add(m, "Replace With…", "square.grid.3x3") { [model] in model.replacing = i } }
                if i < p.shots.count - 1 { add(m, "Add a Picture After It", "plus.rectangle") { [model] in model.add(after: i) } }
                if s.film, s.single, i < p.shots.count - 1 {
                    let j = NSMenu(), n = s.run == nil ? 1 : Director.pieces(p, of: i).count
                    for k in 1...6 { add(j, k == 1 ? "Off" : "\(k) Pieces", on: n == k) { [model] in model.leap(i, k) } }
                    let t = NSMenuItem(title: "Jump Cuts", action: nil, keyEquivalent: ""); t.image = NSImage(systemSymbolName: "forward.frame", accessibilityDescription: nil); t.submenu = j; m.addItem(t)
                }
            }
            if !many { add(m, "Try the Next Picture", "arrow.triangle.2.circlepath") { [model] in model.next(i) }; add(m, "Split Here", "scissors") { [model] in model.split(at: self.t(q.x)) }; add(m, "Add a Title Here", "textformat") { [model] in model.addTitle(at: s.start) }; m.addItem(.separator()) }
            add(m, s.locked ? "Unlock" : many ? "Lock \(model.chosen.count) Shots" : "Lock", s.locked ? "lock.open" : "lock") { [model] in let v = !s.locked; model.each { $0.locked = v } }
            if i > 0 { let t = NSMenuItem(title: "Comes In With", action: nil, keyEquivalent: ""); t.image = NSImage(systemSymbolName: "square.stack.3d.forward.dottedline", accessibilityDescription: nil); t.submenu = menu(transitions: i); m.addItem(t) }
            m.addItem(.separator())
            add(m, many ? "Remove \(model.chosen.count) Shots" : "Remove", "trash") { [model] in model.removeChosen() }
        case .badge(let i), .cut(let i): return menu(transitions: i)
        case .title(let id, _): model.titleID = id; add(m, "Remove Title", "trash") { [model] in model.removeTitle(id) }
        default: add(m, "Add a Title Here", "textformat") { [model] in model.addTitle(at: self.t(q.x)) }
        }
        return m
    }

    // MARK: Things dropped from the panels

    private func target(_ i: NSDraggingInfo) -> (Int, Int)? {
        let q = convert(i.draggingLocation, from: nil); guard let p = model.project, q.y > stripY - 14, let k = p.shotIndex(at: t(q.x)), t(q.x) <= p.duration else { return nil }
        let s = p.shots[k], u = (t(q.x) - s.start) / s.duration
        return (k, s.duration > 0.6 && s.layout == .full && u < 0.25 ? -1 : s.duration > 0.6 && s.layout == .full && u > 0.75 ? 1 : 0)
    }
    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { draggingUpdated(i) }
    override func draggingUpdated(_ i: NSDraggingInfo) -> NSDragOperation {
        guard let s = i.draggingPasteboard.string(forType: .string), Carry.item(in: s) != nil else { return [] }
        let d = target(i); if d?.0 != dropAt?.shot || d?.1 != dropAt?.side { dropAt = d.map { ($0.0, $0.1) }; needsDisplay = true }
        return d == nil ? [] : .copy
    }
    override func draggingExited(_ i: NSDraggingInfo?) { dropAt = nil; needsDisplay = true }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool {
        defer { dropAt = nil; needsDisplay = true }
        guard let d = target(i), let s = i.draggingPasteboard.string(forType: .string), let id = Carry.item(in: s), let m = model.item(id) else { return false }
        if d.1 == 0 { model.swap(d.0, m) } else { model.insert(m, at: d.0, after: d.1 > 0) }
        return true
    }
}

final class Pick: NSMenuItem {
    private let f: () -> Void
    init(title: String, _ f: @escaping () -> Void) { self.f = f; super.init(title: title, action: #selector(go), keyEquivalent: ""); target = self }
    required init(coder: NSCoder) { fatalError() }
    @objc private func go() { f() }
}
