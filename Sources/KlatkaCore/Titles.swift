import AppKit
import CoreText
import Foundation
import Metal

/// Draws a film's lettering. Every letter is a shape, not a glyph snapped to pixels, so slow zooms stay smooth.
enum TitlePainter {
    struct Letter { let path: CGPath; let x: CGFloat; let w: CGFloat; let glyph: Int }
    struct Line { let letters: [Letter]; let width: CGFloat; let cap: CGFloat; let up: CGFloat; let down: CGFloat; let box: CGRect }
    enum Face { case heavy, compressed, serif, serifItalic, sans, small, thin }

    static func font(_ f: Face, _ s: CGFloat) -> CTFont {
        func named(_ n: String) -> CTFont? { let c = CTFontCreateWithName(n as CFString, s, nil); return (CTFontCopyPostScriptName(c) as String) == n ? c : nil }
        func serif(_ w: NSFont.Weight, italic: Bool = false) -> CTFont {
            var d = NSFont.systemFont(ofSize: s, weight: w).fontDescriptor.withDesign(.serif) ?? NSFont.systemFont(ofSize: s, weight: w).fontDescriptor
            if italic { d = d.withSymbolicTraits(d.symbolicTraits.union(.italic)) }
            return (NSFont(descriptor: d, size: s) ?? NSFont.systemFont(ofSize: s, weight: w)) as CTFont
        }
        switch f {
        case .heavy: return named("AvenirNextCondensed-Heavy") ?? NSFont.systemFont(ofSize: s, weight: .black, width: .condensed) as CTFont
        case .compressed: return NSFont.systemFont(ofSize: s, weight: .black, width: .compressed) as CTFont
        case .serif: return serif(.semibold)
        case .serifItalic: return serif(.regular, italic: true)
        case .sans: return named("AvenirNext-DemiBold") ?? NSFont.systemFont(ofSize: s, weight: .semibold) as CTFont
        case .small: return named("AvenirNext-Medium") ?? NSFont.systemFont(ofSize: s, weight: .medium) as CTFont
        case .thin: return named("AvenirNext-Regular") ?? NSFont.systemFont(ofSize: s, weight: .light) as CTFont
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: Line] = [:]
    static func line(_ s: String, _ f: Face, _ size: CGFloat, tracking: CGFloat = 0) -> Line {
        let key = "\(s)|\(f)|\(size)|\(tracking)"
        lock.lock(); defer { lock.unlock() }
        if let l = known[key] { return l }
        let ft = font(f, size)
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): ft, NSAttributedString.Key(kCTKernAttributeName as String): tracking]))
        var out: [Letter] = [], n = 0, box = CGRect.null
        for r in CTLineGetGlyphRuns(l) as! [CTRun] {
            let c = CTRunGetGlyphCount(r); var g = [CGGlyph](repeating: 0, count: c), p = [CGPoint](repeating: .zero, count: c), a = [CGSize](repeating: .zero, count: c)
            CTRunGetGlyphs(r, CFRange(), &g); CTRunGetPositions(r, CFRange(), &p); CTRunGetAdvances(r, CFRange(), &a)
            // letters missing from the font come from another one
            let rf = (CTRunGetAttributes(r) as NSDictionary)[kCTFontAttributeName as String].map { $0 as! CTFont } ?? ft
            for i in 0..<c {
                if let q = CTFontCreatePathForGlyph(rf, g[i], nil) { out.append(Letter(path: q, x: p[i].x, w: a[i].width - tracking, glyph: n)); box = box.union(q.boundingBox.offsetBy(dx: p[i].x, dy: 0)) }
                n += 1
            }
        }
        let res = Line(letters: out, width: CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) - tracking, cap: CTFontGetCapHeight(ft), up: CTFontGetAscent(ft), down: CTFontGetDescent(ft), box: box.isNull ? .zero : box)
        if known.count > 200 { known = [:] }
        known[key] = res
        return res
    }

    /// How long the pen travels along a letter.
    static func length(_ p: CGPath) -> CGFloat {
        var sum: CGFloat = 0, at = CGPoint.zero, first = CGPoint.zero
        p.applyWithBlock { e in
            let q = e.pointee.points
            func curve(_ n: Int, _ f: (CGFloat) -> CGPoint) { for i in 1...n { let x = f(CGFloat(i) / CGFloat(n)); sum += hypot(x.x - at.x, x.y - at.y); at = x } }
            let a = at
            switch e.pointee.type {
            case .moveToPoint: at = q[0]; first = at
            case .addLineToPoint: curve(1) { _ in q[0] }
            case .addQuadCurveToPoint: let b = q[0], c = q[1]; curve(8) { t in let s = 1 - t; return CGPoint(x: s * s * a.x + 2 * s * t * b.x + t * t * c.x, y: s * s * a.y + 2 * s * t * b.y + t * t * c.y) }
            case .addCurveToPoint: let b = q[0], c = q[1], d = q[2]; curve(12) { t in let s = 1 - t; return CGPoint(x: s * s * s * a.x + 3 * s * s * t * b.x + 3 * s * t * t * c.x + t * t * t * d.x, y: s * s * s * a.y + 3 * s * s * t * b.y + 3 * s * t * t * c.y + t * t * t * d.y) }
            case .closeSubpath: curve(1) { _ in first }
            @unknown default: break
            }
        }
        return sum
    }

    static func ease(_ x: Double) -> Double { let t = min(1, max(0, x)); return 1 - pow(1 - t, 4) }
    static func sway(_ x: Double) -> Double { let t = min(1, max(0, x)); return t * t * t * (t * (t * 6 - 15) + 10) }
    static let cream = CGColor(srgbRed: 1, green: 0.985, blue: 0.955, alpha: 1)

    enum Part { case fill, outline }

    /// Size of a big title so that it fills the frame, and its width.
    static func heroLine(_ text: String, _ d: TitleDesign, w: CGFloat, h: CGFloat, big: Bool) -> (Line, CGFloat) {
        let face: Face = d == .modern ? .compressed : d == .editorial ? .serif : d == .quiet ? .thin : .heavy
        let t = d == .editorial || d == .quiet ? text : text.uppercased()
        var s = d == .quiet ? h * 0.085 : h * (big ? 0.62 : 0.30)
        let track: CGFloat = d == .quiet ? 0.32 : d == .editorial ? -0.02 : -0.006
        var l = line(d == .quiet ? text.uppercased() : t, face, s, tracking: s * track)
        let room = w * (d == .quiet ? 0.7 : big ? 0.90 : 0.80), fit = room / max(1, l.width)
        if fit < 1 || (big && d != .quiet && text.count <= 5) { s *= min(fit, d == .modern ? 1.7 : 1.35); l = line(d == .quiet ? text.uppercased() : t, face, s, tracking: s * track) }
        // never taller than the frame can bear
        if l.cap > h * 0.74 { s *= h * 0.74 / l.cap; l = line(t, face, s, tracking: s * track) }
        return (l, s)
    }

    /// Baseline of a big title. Wherever it is asked to stand, no letter leaves the picture.
    static func base(_ ti: Title, _ l: Line, _ h: CGFloat) -> CGFloat {
        let y = h * CGFloat(1 - ti.y) - l.cap / 2, room = h * 0.045
        return max(room - min(0, l.box.minY), min(h - room - max(l.cap, l.box.maxY), y))
    }

    static func draw(_ ti: Title, _ part: Part = .fill, design: TitleDesign, at t: Double, width W: Int, height H: Int, device: MTLDevice, zoom: (scale: Double, x: Double, y: Double)? = nil) -> MTLTexture? {
        // the GPU may still be reading last frame's text, so every frame gets its own
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: W, height: H, mipmapped: false)
        d.usage = [.shaderRead]; d.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: d),
              let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.setShouldAntialias(true); c.setAllowsAntialiasing(true)
        let w = CGFloat(W), h = CGFloat(H), u = min(w, h * 16 / 9) / 1920
        let design = ti.design ?? design
        let leave = ti.motion == .hold ? 1 : min(1, max(0, (ti.duration - t) / 0.6)), gone = 1 - ease(leave)

        /// Letters come up from behind an invisible edge, one after another, and leave the same way.
        func rise(_ l: Line, x: CGFloat, y: CGFloat, delay: Double, step: Double, each: Double, alpha: CGFloat = 1, soft: Bool = false) {
            c.saveGState()
            if !soft { c.clip(to: CGRect(x: x - l.up, y: y - l.down * 1.05, width: l.width + 2 * l.up, height: l.up * 1.12 + l.down * 1.05)) }
            for q in l.letters {
                let a = ease((t - delay - Double(q.glyph) * step) / each)
                if a <= 0 { continue }
                let k = CGFloat(1 - a), out = CGFloat(gone)
                c.saveGState()
                c.setFillColor(cream.copy(alpha: alpha * CGFloat(min(1, a * 1.6)) * (1 - out))!)
                c.translateBy(x: x + q.x, y: y - (soft ? l.cap * 0.25 : l.up * 1.1) * k)
                c.addPath(q.path); c.fillPath()
                c.restoreGState()
            }
            c.restoreGState()
        }
        func rule(_ x0: CGFloat, _ x1: CGFloat, _ y: CGFloat, _ thick: CGFloat, delay: Double, alpha: CGFloat) {
            let a = CGFloat(sway((t - delay) / 0.8)); if a <= 0 { return }
            c.setFillColor(cream.copy(alpha: alpha * (1 - CGFloat(gone)))!); c.fill(CGRect(x: x0, y: y - thick / 2, width: (x1 - x0) * a, height: thick))
        }
        /// The year as a fine line, and where in it we are.
        func months(_ r: Ruler, x0: CGFloat, x1: CGFloat, y: CGFloat) {
            let n = r.labels.count; guard n > 1 else { return }
            let a = CGFloat(ease((t - 0.15) / 0.7) * (1 - gone)); if a <= 0 { return }
            func X(_ m: Double) -> CGFloat { x0 + (x1 - x0) * CGFloat(max(0, min(Double(n), m)) / Double(n)) }
            let now = r.from + (r.to - r.from) * sway((t - 0.35) / 1.3)
            c.setFillColor(cream.copy(alpha: 0.30 * a)!); c.fill(CGRect(x: x0, y: y - 0.75 * u, width: x1 - x0, height: 1.5 * u))
            c.setFillColor(cream.copy(alpha: 0.95 * a)!); c.fill(CGRect(x: x0, y: y - 1.25 * u, width: X(now) - x0, height: 2.5 * u))
            for i in 0..<n {
                let on = now >= Double(i) && now < Double(i + 1)
                c.setFillColor(cream.copy(alpha: (on ? 0.95 : 0.35) * a)!); c.fill(CGRect(x: X(Double(i)) - 0.75 * u, y: y - 5 * u, width: 1.5 * u, height: 10 * u))
                let l = line(r.labels[i], on ? .sans : .small, 15 * u, tracking: 1.5 * u)
                for q in l.letters { c.saveGState(); c.setFillColor(cream.copy(alpha: (on ? 1 : 0.5) * a)!); c.translateBy(x: (X(Double(i)) + X(Double(i + 1))) / 2 - l.width / 2 + q.x, y: y - 26 * u); c.addPath(q.path); c.fillPath(); c.restoreGState() }
            }
            c.setFillColor(cream.copy(alpha: a)!); c.fillEllipse(in: CGRect(x: X(now) - 5.5 * u, y: y - 5.5 * u, width: 11 * u, height: 11 * u))
        }

        if part == .fill, !(ti.style == .hero && ti.behind), zoom == nil { c.setShadow(offset: .zero, blur: 22 * u, color: CGColor(gray: 0, alpha: 0.42)); c.beginTransparencyLayer(auxiliaryInfo: nil) }

        switch ti.style {
        case .hero:
            let (l, s) = heroLine(ti.text, design, w: w, h: h, big: ti.behind || zoom != nil)
            let k = CGFloat(zoom?.scale ?? 1 + 0.03 * t / max(1, ti.duration))
            let ax = zoom.map { w * CGFloat($0.x) } ?? w / 2, ay = zoom.map { h * CGFloat(1 - $0.y) } ?? h / 2
            c.saveGState()
            c.translateBy(x: ax, y: ay); c.scaleBy(x: k, y: k); c.translateBy(x: -ax, y: -ay)
            let x = (w - l.box.width) / 2 - l.box.minX, y = base(ti, l, h)
            if zoom != nil {
                c.setFillColor(CGColor(gray: 1, alpha: 1))
                for q in l.letters { c.saveGState(); c.translateBy(x: x + q.x, y: y); c.addPath(q.path); c.fillPath(); c.restoreGState() }
            } else if part == .outline {
                c.setStrokeColor(cream.copy(alpha: CGFloat(ease((t - 0.7) / 0.9) * (1 - gone)) * 0.92)!); c.setLineWidth(max(1.5, 3 * u) / k); c.setLineJoin(.round)
                for q in l.letters { c.saveGState(); c.translateBy(x: x + q.x, y: y); c.addPath(q.path); c.strokePath(); c.restoreGState() }
            } else if design == .quiet {
                rise(l, x: x, y: y, delay: 0.15, step: 0.05, each: 1.0, soft: true)
                rule(w / 2 - 60 * u, w / 2 + 60 * u, y - s * 0.75, 2 * u, delay: 0.6, alpha: 0.8)
            } else if ti.motion == .trace {
                // every letter draws its own outline, then fills with light
                for q in l.letters {
                    let from = 0.05 + Double(q.glyph) * 0.10, len = length(q.path), a = sway((t - from) / 1.25), full = ease((t - from - 1.0) / 0.7)
                    guard a > 0 else { continue }
                    c.saveGState(); c.translateBy(x: x + q.x, y: y)
                    if full > 0 { c.setFillColor(cream.copy(alpha: CGFloat(full * (1 - gone)))!); c.addPath(q.path); c.fillPath() }
                    if full < 1 {
                        c.setStrokeColor(cream.copy(alpha: CGFloat((1 - full) * (1 - gone)))!); c.setLineWidth(max(1.8, 4.6 * u) / k); c.setLineCap(.round); c.setLineJoin(.round)
                        c.setLineDash(phase: 0, lengths: [len * CGFloat(a), len * 2]); c.addPath(q.path); c.strokePath()
                    }
                    c.restoreGState()
                }
            } else if ti.motion == .beat {
                for (i, q) in l.letters.enumerated() {
                    let from = ti.steps.isEmpty ? 0.05 + Double(i) * 0.22 : ti.steps[min(i, ti.steps.count - 1)] + Double(max(0, i - ti.steps.count + 1)) * 0.06, a = (t - from) / 0.26
                    guard a > 0 else { continue }
                    let e = CGFloat(ease(a)), z = 1 + (1 - e) * 0.55, b = q.path.boundingBox, alpha = CGFloat(min(1, a * 3)) * CGFloat(1 - gone)
                    c.saveGState(); c.translateBy(x: x + q.x + b.midX, y: y + l.cap / 2 - CGFloat(gone) * l.up * 0.3); c.scaleBy(x: z, y: z); c.translateBy(x: -b.midX, y: -l.cap / 2)
                    c.setFillColor(cream.copy(alpha: alpha)!); c.addPath(q.path); c.fillPath(); c.restoreGState()
                }
            } else {
                rise(l, x: x, y: y, delay: 0.05, step: 0.075, each: 0.95)
            }
            c.restoreGState()
            if !ti.sub.isEmpty, zoom == nil {
                let sl = line(ti.sub.uppercased(), .sans, 27 * u, tracking: 9 * u)
                rise(sl, x: (w - sl.width) / 2, y: ti.behind ? h * 0.085 : y - s * (design == .quiet ? 1.35 : 0.42), delay: ti.motion == .trace ? 1.3 : ti.motion == .beat ? (ti.steps.last ?? 0.8) + 0.15 : 0.65, step: 0.018, each: 0.7)
            }
        case .counter:
            // the date runs along; when it is fast, only the change is seen
            guard let k = ti.steps.lastIndex(where: { $0 <= t }), k < ti.labels.count else { break }
            let since = t - ti.steps[k], next = k + 1 < ti.steps.count ? ti.steps[k + 1] : ti.duration, slow = min(1, (next - ti.steps[k]) / 0.5), a = ease(since / 0.22) * slow + (1 - slow)
            let part = ti.labels[k].components(separatedBy: "|"), face: Face = design == .modern ? .compressed : design == .editorial ? .serif : design == .quiet ? .small : .heavy
            let l = line(part[0].uppercased(), face, (design == .quiet ? 58 : 132) * u, tracking: (design == .quiet ? 14 : 2) * u), env = CGFloat(min(1, t / 0.3) * leave), y = h * 0.075
            c.saveGState(); c.clip(to: CGRect(x: 0, y: y - 8 * u, width: w, height: l.up * 1.1 + 8 * u))
            for q in l.letters { c.saveGState(); c.setFillColor(cream.copy(alpha: env * CGFloat(0.35 + 0.65 * a))!); c.translateBy(x: (w - l.width) / 2 + q.x, y: y + l.cap * 1.0 * CGFloat(1 - a)); c.addPath(q.path); c.fillPath(); c.restoreGState() }
            c.restoreGState()
            if part.count > 1 { let q = line(part[1], .sans, 25 * u, tracking: 9 * u); c.setFillColor(cream.copy(alpha: env * 0.9)!); for g in q.letters { c.saveGState(); c.translateBy(x: (w - q.width) / 2 + g.x, y: y + max(l.cap, l.box.maxY) + 20 * u); c.addPath(g.path); c.fillPath(); c.restoreGState() } }
        case .chapter:
            let left = w * 0.052, foot = ti.ruler == nil ? h * 0.085 : h * 0.125
            switch design {
            case .classic:
                let l = line(ti.text, .serif, 92 * u, tracking: -0.6 * u)
                rise(l, x: ti.right ? w - left - l.width : left, y: foot + (ti.sub.isEmpty ? 0 : 48 * u), delay: 0.05, step: 0.026, each: 0.75)
                if !ti.sub.isEmpty { let sl = line(ti.sub.uppercased(), .sans, 22 * u, tracking: 5 * u); rise(sl, x: ti.right ? w - left - sl.width : left + 3 * u, y: foot, delay: 0.32, step: 0.012, each: 0.6) }
            case .modern:
                var l = line(ti.text.uppercased(), .compressed, 178 * u, tracking: 1 * u)
                if l.width > w * 0.7 { l = line(ti.text.uppercased(), .compressed, 178 * u * w * 0.7 / l.width, tracking: 1 * u) }
                let parts = ti.sub.uppercased().components(separatedBy: " · ").map { line($0, .sans, 22 * u, tracking: 3.5 * u) }
                let left = ti.right ? w - left - l.width - (ti.sub.isEmpty ? 0 : 52 * u + (parts.map(\.width).max() ?? 0)) : left
                rise(l, x: left, y: foot, delay: 0, step: 0.03, each: 0.7)
                if !ti.sub.isEmpty {
                    let sx = left + l.width + 30 * u
                    rule(sx, sx + 2 * u, foot + l.cap / 2, l.cap, delay: 0.25, alpha: 0.85)
                    var y = foot + l.cap - 17 * u
                    for (i, part) in parts.enumerated() { rise(part, x: sx + 22 * u, y: y, delay: 0.35 + 0.12 * Double(i), step: 0.012, each: 0.6); y -= 34 * u }
                }
            case .editorial:
                let l = line(ti.text, .serifItalic, 128 * u, tracking: -1.5 * u), y = foot + (ti.sub.isEmpty ? 0 : 54 * u), sl = line(ti.sub, .small, 25 * u, tracking: 1.2 * u)
                let sx = ti.right ? w - left - sl.width - 94 * u : left, left = ti.right ? w - left - l.width : left
                rise(l, x: left, y: y, delay: 0.1, step: 0.03, each: 0.95)
                if !ti.sub.isEmpty { rule(sx + 3 * u, sx + 74 * u, foot + 7 * u, 2 * u, delay: 0.35, alpha: 0.9); rise(sl, x: sx + 94 * u, y: foot, delay: 0.5, step: 0.012, each: 0.7) }
            case .quiet:
                let l = line(ti.text.uppercased(), .small, 40 * u, tracking: 13 * u)
                rise(l, x: (w - l.width) / 2, y: foot + 40 * u, delay: 0.1, step: 0.03, each: 0.9, soft: true)
                if !ti.sub.isEmpty { let sl = line(ti.sub.lowercased(), .thin, 23 * u, tracking: 3 * u); rise(sl, x: (w - sl.width) / 2, y: foot, delay: 0.5, step: 0.012, each: 0.8, alpha: 0.85, soft: true) }
            }
            if let r = ti.ruler { months(r, x0: left, x1: w - left, y: h * 0.068) }
        case .closing:
            let face: Face = design == .modern ? .compressed : design == .quiet ? .small : design == .editorial ? .serifItalic : .serif
            let s = (design == .modern ? 250 : design == .quiet ? 50 : 160) * u
            let l = line(design == .modern || design == .quiet ? ti.text.uppercased() : ti.text, face, s, tracking: design == .quiet ? 14 * u : 0)
            rise(l, x: (w - l.width) / 2, y: h * 0.5 - l.cap * 0.3, delay: 0.1, step: 0.04, each: 1.0, soft: design == .quiet)
            if !ti.sub.isEmpty { let sl = line(ti.sub.uppercased(), .sans, 22 * u, tracking: 6 * u); rise(sl, x: (w - sl.width) / 2, y: h * 0.5 - l.cap * 0.3 - 62 * u, delay: 0.6, step: 0.012, each: 0.7) }
            // the film in numbers, counting up one after another
            let n = ti.counts.count
            if n > 0 {
                let nf = NumberFormatter(); nf.numberStyle = .decimal; nf.locale = WorldMap.language.locale
                let narrow = w < h, per = narrow ? 2 : n, wide = min(w * 0.86, (narrow ? 420 : 330) * u * CGFloat(per)), y0 = h * 0.5 - l.cap * 0.3 - (ti.sub.isEmpty ? 90 : 175) * u
                for (i, k) in ti.counts.enumerated() {
                    let from = 0.9 + Double(i) * 0.28, a = ease((t - from) / 1.3), show = CGFloat(ease((t - from) / 0.5) * (1 - gone)); guard show > 0 else { continue }
                    let row = i / per, col = i % per, cx = w / 2 + (CGFloat(col) - CGFloat(min(per, n - row * per) - 1) / 2) * wide / CGFloat(per), y = y0 - CGFloat(row) * 180 * u
                    let v = line(nf.string(from: NSNumber(value: Int((Double(k.value) * a).rounded()))) ?? "", design == .modern ? .compressed : design == .quiet ? .small : design == .editorial ? .serif : .heavy, (design == .quiet ? 54 : 96) * u, tracking: 1 * u), b = line(k.label.uppercased(), .sans, 21 * u, tracking: 5 * u)
                    c.setFillColor(cream.copy(alpha: show)!)
                    for q in v.letters { c.saveGState(); c.translateBy(x: cx - v.width / 2 + q.x, y: y - v.cap - (1 - show) * 14 * u); c.addPath(q.path); c.fillPath(); c.restoreGState() }
                    c.setFillColor(cream.copy(alpha: show * 0.72)!)
                    for q in b.letters { c.saveGState(); c.translateBy(x: cx - b.width / 2 + q.x, y: y - v.cap - 46 * u); c.addPath(q.path); c.fillPath(); c.restoreGState() }
                }
            }
        }
        if part == .fill, !(ti.style == .hero && ti.behind), zoom == nil { c.endTransparencyLayer() }
        guard let data = c.data else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0, withBytes: data, bytesPerRow: W * 4)
        return tex
    }

    /// One letter as a window: its box, a point well inside the ink, and for 24 heights the widest piece of ink there (middle and half width, in the box).
    struct Window { let box: Box; let inside: (Double, Double); let rows: [(x: Double, r: Double)] }

    /// Where the letters of a big title are, in fractions of the frame (origin top-left), and a point inside a stroke to fly through.
    static func windows(_ ti: Title, _ design: TitleDesign, aspect A: Double) -> [Window] {
        let h: CGFloat = 1080, w = h * CGFloat(A), (l, _) = heroLine(ti.text, ti.design ?? design, w: w, h: h, big: true)
        let x = (w - l.box.width) / 2 - l.box.minX, y = base(ti, l, h)
        return l.letters.compactMap { q in
            let b = q.path.boundingBox; guard b.width > 2 else { return nil }
            // the roomiest spot inside the ink
            var best = (0.0, b.midX, b.midY)
            for i in 1..<28 { for j in 1..<28 {
                let p = CGPoint(x: b.minX + b.width * CGFloat(i) / 28, y: b.minY + b.height * CGFloat(j) / 28)
                guard q.path.contains(p) else { continue }
                var r = CGFloat(2)
                while r < b.height, (0..<16).allSatisfy({ let a = CGFloat($0) * .pi / 8; return q.path.contains(CGPoint(x: p.x + cos(a) * r, y: p.y + sin(a) * r)) }) { r += 2 }
                if Double(r) > best.0 { best = (Double(r), p.x, p.y) }
            } }
            let bx = (x + q.x + b.minX) / w, by = 1 - (y + b.maxY) / h
            let rows: [(x: Double, r: Double)] = (0..<24).map { j in
                let py = b.maxY - b.height * (CGFloat(j) + 0.5) / 24
                var top = (0.5, 0.0), from: Int?
                for i in 0...60 {
                    let ink = i < 60 && q.path.contains(CGPoint(x: b.minX + b.width * (CGFloat(i) + 0.5) / 60, y: py))
                    if ink, from == nil { from = i }
                    if !ink, let f = from { let r = Double(i - f) / 120; if r > top.1 { top = (Double(f + i) / 120, r) }; from = nil }
                }
                return (top.0, top.1)
            }
            return Window(box: Box(x: Double(bx), y: Double(by), w: Double(b.width / w), h: Double(b.height / h)), inside: (Double((x + q.x + best.1) / w), Double(1 - (y + best.2) / h)), rows: rows)
        }
    }
}
