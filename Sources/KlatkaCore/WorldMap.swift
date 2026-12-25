import CoreGraphics
import Foundation
import Metal
import simd

/// The journey from one place to the next: a dark, quiet map, a camera that leans over it, a line that finds its way.
enum WorldMap {
    struct Country: Decodable { var pl, de, en: String, x, y: Double, rank: Int, rings: [[Double]] }
    struct World: Decodable { var countries: [Country], lakes: [[Double]], rivers: [[Double]]? }
    static let world: World? = {
        for u in [Bundled.file("world.json"), Catalog.support.appendingPathComponent("Models/world.json")].compactMap({ $0 }) {
            if let d = try? Data(contentsOf: u), let w = try? JSONDecoder().decode(World.self, from: d) { return w }
        }
        return nil
    }()

    /// Mercator, turned and scaled so that the journey is always equally long on the table.
    struct Frame {
        let a, b: SIMD2<Double>, mid: SIMD2<Double>, scale: Double
        static func merc(_ lat: Double, _ lon: Double) -> SIMD2<Double> { let p = min(84, max(-80, lat)) * .pi / 180; return SIMD2(lon * .pi / 180, log(tan(.pi / 4 + p / 2))) }
        init(_ r: Route) {
            let p = Self.merc(r.from.lat, r.from.lon), q = Self.merc(r.to.lat, r.to.lon)
            mid = (p + q) / 2; // a short trip is shown a little smaller, so that there is something around it to recognise
            let l = simd_length(q - p); scale = 2.5 / max(0.004, l + 0.09 * exp(-l / 0.16)); a = (p - mid) * scale; b = (q - mid) * scale
        }
        func at(_ lat: Double, _ lon: Double) -> SIMD2<Double> { (Self.merc(lat, lon) - mid) * scale }
    }
    static let half = SIMD2(4.6, 3.6)

    private static let cond = NSCondition()
    nonisolated(unsafe) private static var sheets: [String: MTLTexture] = [:], order: [String] = [], busy = Set<String>()
    private static func key(_ r: Route, _ final: Bool, _ l: FilmLanguage) -> String { "\(r.from.lat),\(r.from.lon)-\(r.to.lat),\(r.to.lon)\(final)\(l)" }

    static func prepare(_ s: Shot, aspect A: Double, store: AssetStore) {
        guard let r = s.route, !has(r, store) else { return }
        DispatchQueue.global(qos: .userInitiated).async { _ = sheet(r, store: store, wait: true); store.onArrival?() }
    }
    static func has(_ r: Route, _ store: AssetStore) -> Bool { cond.lock(); defer { cond.unlock() }; return sheets[key(r, store.final, language)] != nil }
    static func ready(_ s: Shot, aspect: Double, store: AssetStore) -> Bool {
        guard let r = s.route, world != nil else { return true }
        if has(r, store) { return true }
        prepare(s, aspect: aspect, store: store); return false
    }
    nonisolated(unsafe) static var language = FilmLanguage.pl

    static func sheet(_ r: Route, store: AssetStore, wait: Bool) -> MTLTexture? {
        let k = key(r, store.final, language)
        cond.lock()
        while busy.contains(k) { if !wait { cond.unlock(); return nil }; cond.wait() }
        if let t = sheets[k] { cond.unlock(); return t }
        busy.insert(k); cond.unlock()
        let t = paint(r, width: store.final ? 8192 : 4096).flatMap { store.texture($0) }
        cond.lock(); busy.remove(k)
        if let t { sheets[k] = t; order.append(k); while order.count > 4 { sheets[order.removeFirst()] = nil } }
        cond.broadcast(); cond.unlock()
        return t
    }

    private static func paint(_ r: Route, width W: Int) -> CGImage? {
        guard let world else { return nil }
        let F = Frame(r), H = Int(Double(W) * half.y / half.x), k = Double(W) / (2 * half.x), u = Double(W) / 8192
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        func P(_ lat: Double, _ lon: Double) -> CGPoint { let q = F.at(lat, lon); return CGPoint(x: (q.x + half.x) * k, y: (q.y + half.y) * k) }
        let all = CGRect(x: 0, y: 0, width: W, height: H)
        func path(_ rings: [[Double]]) -> CGPath {
            let p = CGMutablePath()
            for r in rings {
                let pts = stride(from: 0, to: r.count - 1, by: 2).map { P(r[$0 + 1], r[$0]) }
                guard pts.count > 2, CGRect(x: pts.map(\.x).min()!, y: pts.map(\.y).min()!, width: pts.map(\.x).max()! - pts.map(\.x).min()!, height: pts.map(\.y).max()! - pts.map(\.y).min()!).intersects(all) else { continue }
                p.addLines(between: pts); p.closeSubpath()
            }
            return p
        }
        func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
        c.setFillColor(rgb(0.082, 0.118, 0.146)); c.fill(all)
        let lands = world.countries.map { ($0, path($0.rings)) }.filter { !$0.1.isEmpty }, whole = CGMutablePath(); lands.forEach { whole.addPath($0.1) }
        // the sea, engraved: fine lines that follow the coast
        c.setLineJoin(.round)
        for (w, a) in [(150.0, 0.018), (104, 0.024), (66, 0.032), (36, 0.045), (14, 0.075)] { c.addPath(whole); c.setStrokeColor(rgb(0.62, 0.78, 0.86, a)); c.setLineWidth(w * u); c.strokePath() }
        // a grid as on sea charts
        c.setStrokeColor(rgb(0.7, 0.85, 0.9, 0.05)); c.setLineWidth(2 * u)
        let step = F.scale > 30 ? 1.0 : F.scale > 9 ? 2 : F.scale > 4 ? 5 : 10
        for l in stride(from: -180.0, to: 181, by: step) { c.move(to: P(-75, l)); c.addLine(to: P(82, l)) }
        for l in stride(from: -70.0, to: 82, by: step) { c.move(to: P(l, -180)); c.addLine(to: P(l, 180)) }
        c.strokePath()
        c.saveGState(); c.setShadow(offset: CGSize(width: 10 * u, height: -14 * u), blur: 46 * u, color: CGColor(gray: 0, alpha: 0.75)); c.addPath(whole); c.setFillColor(rgb(0.235, 0.236, 0.226)); c.fillPath(); c.restoreGState()
        let goal = P(r.to.lat, r.to.lon), home = P(r.from.lat, r.from.lon)
        for (_, p) in lands where p.contains(goal) {
            c.addPath(p); c.setFillColor(rgb(0.335, 0.312, 0.262)); c.fillPath()
            // light along its border, fading inwards
            c.saveGState(); c.addPath(p); c.clip(); for (w, a) in [(120.0, 0.035), (72, 0.05), (34, 0.08)] { c.addPath(p); c.setStrokeColor(rgb(1, 0.80, 0.46, a)); c.setLineWidth(w * u); c.strokePath() }; c.restoreGState()
        }
        for (_, p) in lands { c.addPath(p) }
        c.setStrokeColor(rgb(0.93, 0.90, 0.82, 0.30)); c.setLineWidth(3.2 * u); c.strokePath()
        c.addPath(path(world.lakes)); c.setFillColor(rgb(0.082, 0.118, 0.146)); c.fillPath()
        // rivers and towns, so that a short journey also has a landscape
        for r in world.rivers ?? [] {
            let pts = stride(from: 0, to: r.count - 1, by: 2).map { P(r[$0 + 1], r[$0]) }.filter { all.insetBy(dx: -400, dy: -400).contains($0) }
            if pts.count > 1 { c.addLines(between: pts) }
        }
        c.setStrokeColor(rgb(0.42, 0.60, 0.70, 0.34)); c.setLineWidth(4 * u); c.strokePath()
        var placed = [goal, home]
        let box = [F.mid.x - half.x / F.scale, F.mid.x + half.x / F.scale].map { $0 * 180 / .pi }, lats = [F.mid.y - half.y / F.scale, F.mid.y + half.y / F.scale].map { (2 * atan(exp($0)) - .pi / 2) * 180 / .pi }
        for (la, lo, name) in Places.shared.towns(lats[0]...lats[1], box[0]...box[1], most: 400) where placed.count < 46 {
            let q = P(la, lo); guard placed.allSatisfy({ hypot($0.x - q.x, ($0.y - q.y) * 1.5) > 420 * u }), whole.contains(q) else { continue }
            placed.append(q)
            let t = TitlePainter.line(Places.local[language.rawValue]?[name] ?? name, .small, 54 * u, tracking: 2 * u)
            c.setFillColor(rgb(0.93, 0.90, 0.82, 0.50)); c.fillEllipse(in: CGRect(x: q.x - 7 * u, y: q.y - 7 * u, width: 14 * u, height: 14 * u))
            c.setFillColor(rgb(0.93, 0.90, 0.82, 0.56)); for g in t.letters { c.saveGState(); c.translateBy(x: q.x + 20 * u + g.x, y: q.y - t.cap / 2); c.addPath(g.path); c.fillPath(); c.restoreGState() }
        }
        // names of countries, spaced wide
        for (l, p) in lands where l.rank <= (F.scale > 12 ? 7 : F.scale > 5 ? 5 : 3) {
            let name = (language == .pl ? l.pl : language == .de ? l.de : l.en).uppercased(), q = P(l.y, l.x), box = p.boundingBox
            guard all.insetBy(dx: 120 * u, dy: 60 * u).contains(q), hypot(q.x - goal.x, q.y - goal.y) > 260 * u, hypot(q.x - home.x, q.y - home.y) > 260 * u, placed.allSatisfy({ hypot($0.x - q.x, ($0.y - q.y) * 2) > 230 * u }) else { continue }
            let size = min(74, max(34, Double(box.width) / u / Double(max(4, name.count)) * 0.62)) * u, t = TitlePainter.line(name, .sans, size, tracking: size * 0.42)
            guard t.width < box.width * 1.15 else { continue }
            c.setFillColor(rgb(0.93, 0.90, 0.82, 0.34))
            for g in t.letters { c.saveGState(); c.translateBy(x: q.x - t.width / 2 + g.x, y: q.y - t.cap / 2); c.addPath(g.path); c.fillPath(); c.restoreGState() }
        }
        return c.makeImage()
    }

    // MARK: The camera and the line

    /// How far the line has come, 0…1.
    static func way(_ s: Shot, _ t: Double) -> Double { TitlePainter.sway((t - 0.12 * s.duration) / (max(0.2, Renderer.mark(s) - 0.12 * s.duration))) }

    static func camera(_ s: Shot, _ F: Frame, _ t: Double) -> Camera {
        let d = s.duration, t = min(t, d), e = way(s, t), m = Renderer.mark(s)
        // it starts close, rises to see the whole way, and comes down on the goal; at the very end it falls into it
        let fall = pow(max(0, (t - (d - 0.45)) / 0.45), 2.4), far = 2.15 + 1.45 * sin(.pi * min(1, max(0, e))) - 0.25 * TitlePainter.ease((t - m) / max(0.3, d - m))
        let look = F.a + (F.b - F.a) * min(1, e * 1.04), tilt = 0.58 * (1 - fall), z = far * exp(-2.9 * fall)
        return Camera(p: SIMD3(look.x, look.y - z * sin(tilt), z * cos(tilt)), pitch: tilt, roll: 0.02 * (1 - 2 * e) * (1 - fall))
    }

    /// Line, dots and names, drawn sharp in the size of the frame.
    static func overlay(_ s: Shot, _ r: Route, _ F: Frame, cam: Camera, design: TitleDesign, at t: Double, width W: Int, height H: Int, device: MTLDevice) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: W, height: H, mipmapped: false); d.usage = [.shaderRead]; d.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: d), let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let w = Double(W), h = Double(H), A = w / h, u = min(w, h * 16 / 9) / 1920, e = way(s, t), leave = 1 - pow(max(0, min(1, (t - (s.duration - 0.45)) / 0.3)), 2)
        func see(_ p: SIMD2<Double>, _ z: Double = 0) -> CGPoint? { cam.see(SIMD3(p.x, p.y, z), aspect: A).map { CGPoint(x: $0.x * w, y: (1 - $0.y) * h) } }
        func arc(_ k: Double) -> (SIMD2<Double>, Double) { (F.a + (F.b - F.a) * k, 0.46 * 4 * k * (1 - k)) }
        let amber = CGColor(srgbRed: 1, green: 0.72, blue: 0.30, alpha: 1), cream = TitlePainter.cream
        c.setAlpha(leave); c.beginTransparencyLayer(auxiliaryInfo: nil)
        func stroke(_ to: Double, ground: Bool) { let p = CGMutablePath(); var on = false; for i in 0...80 { let k = to * Double(i) / 80, (q, z) = arc(k); if let x = see(q, ground ? 0 : z) { if on { p.addLine(to: x) } else { p.move(to: x); on = true } } }; c.addPath(p) }
        c.setLineCap(.round); c.setLineJoin(.round)
        // the way over the ground, dotted, and its shadow
        c.saveGState(); stroke(1, ground: true); c.setStrokeColor(cream.copy(alpha: 0.28)!); c.setLineWidth(2 * u); c.setLineDash(phase: 0, lengths: [1 * u, 9 * u]); c.strokePath(); c.restoreGState()
        if e > 0.001 {
            stroke(e, ground: true); c.setStrokeColor(CGColor(gray: 0, alpha: 0.30)); c.setLineWidth(8 * u); c.strokePath()
            stroke(e, ground: false); c.setStrokeColor(amber.copy(alpha: 0.20)!); c.setLineWidth(17 * u); c.strokePath()
            stroke(e, ground: false); c.setStrokeColor(amber); c.setLineWidth(4.6 * u); c.strokePath()
        }
        func dot(_ p: CGPoint, _ r: Double, _ col: CGColor) { c.setFillColor(col); c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)) }
        if e > 0.001, e < 0.999, let p = { let (q, z) = arc(e); return see(q, z) }() { dot(p, 19 * u, amber.copy(alpha: 0.25)!); dot(p, 8.5 * u, cream) }
        /// A name beside its dot, on the side away from the line.
        func stop(_ x: Route.Stop, _ at: SIMD2<Double>, _ other: SIMD2<Double>, since: Double, big: Bool, sub: String) {
            guard since > 0, let p = see(at) else { return }
            let a = TitlePainter.ease(since / 0.5)
            for k in 0..<2 where big { let v = (since - Double(k) * 0.28) / 0.95; if v > 0, v < 1 { let r = (12 + 95 * TitlePainter.ease(v)) * u; c.setStrokeColor(amber.copy(alpha: 0.75 * (1 - v))!); c.setLineWidth(3 * u); c.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r * 0.84, width: 2 * r, height: 1.68 * r)) } }
            dot(p, 13 * u * a, CGColor(gray: 0, alpha: 0.5)); dot(p, 9 * u * a, big ? amber : cream)
            let modern = design == .modern, face: TitlePainter.Face = modern ? .compressed : design == .editorial ? .serifItalic : design == .quiet ? .small : .serif, size = (big ? (modern ? 150 : 112) : (modern ? 74 : 56)) * u
            let l = TitlePainter.line(modern || design == .quiet ? x.name.uppercased() : x.name, face, design == .quiet ? size * 0.5 : size, tracking: design == .quiet ? size * 0.14 : 0), right = at.x >= other.x - 0.2
            var x0 = right ? p.x + 34 * u : p.x - 34 * u - l.width; x0 = min(w - l.width - 40 * u, max(40 * u, x0))
            let y0 = p.y - l.cap * 0.5 + (sub.isEmpty ? 0 : 12 * u)
            c.saveGState(); c.setShadow(offset: .zero, blur: 20 * u, color: CGColor(gray: 0, alpha: 0.8)); c.clip(to: CGRect(x: x0 - 60 * u, y: y0 - l.down * 1.2 - (sub.isEmpty ? 0 : 60 * u), width: l.width + 120 * u, height: l.up * 1.25 + l.down * 1.2 + 90 * u))
            for g in l.letters { let k = TitlePainter.ease((since - 0.05 - Double(g.glyph) * 0.022) / 0.55); if k <= 0 { continue }; c.saveGState(); c.setFillColor(cream.copy(alpha: min(1, k * 1.5))!); c.translateBy(x: x0 + g.x, y: y0 - (1 - k) * l.up * 0.7); c.addPath(g.path); c.fillPath(); c.restoreGState() }
            if !sub.isEmpty { let q = TitlePainter.line(sub, .sans, 34 * u, tracking: 4.5 * u), k = TitlePainter.ease((since - 0.2) / 0.5); c.setFillColor(cream.copy(alpha: 0.85 * k)!); for g in q.letters { c.saveGState(); c.translateBy(x: (right ? x0 + 3 * u : x0 + l.width - q.width) + g.x, y: y0 - 40 * u - l.down * 0.55); c.addPath(g.path); c.fillPath(); c.restoreGState() } }
            c.restoreGState()
        }
        let land = Renderer.mark(s) - 0.12
        let km = NumberFormatter(); km.numberStyle = .decimal; km.locale = language.locale
        stop(r.from, F.a, F.b, since: t - 0.08, big: false, sub: "")
        let run = TitlePainter.ease((t - land - 0.15) / 0.8)
        stop(r.to, F.b, F.a, since: t - land, big: true, sub: r.km > 0 ? "\(km.string(from: NSNumber(value: Int((Double(r.km) * run).rounded()))) ?? "") KM" : "")
        c.endTransparencyLayer()
        guard let data = c.data else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0, withBytes: data, bytesPerRow: W * 4)
        return tex
    }
}

extension Renderer {
    func drawMap(_ cb: MTLCommandBuffer, _ s: Shot, at t: Double, into out: MTLTexture) {
        guard let r = s.route, let map = WorldMap.sheet(r, store: store, wait: final || previewBlocking) else { pass(cb, out, "solid") { e in var c = SIMD4<Float>(0.004, 0.005, 0.006, 0.5); e.setFragmentBytes(&c, length: 16, index: 0) }; return }
        let F = WorldMap.Frame(r), W = out.width, H = out.height, h = WorldMap.half
        let o = temp(W, H)
        space(cb, cam: { WorldMap.camera(s, F, $0) }, panels: { _ in [Panel(c: .zero, x: SIMD3(h.x, 0, 0), y: SIMD3(0, h.y, 0), picture: 0)] }, at: t, atlas: map, grid: 1, hero: map, full: -1, scene: 3, floor: -10, light: 1, into: o)
        guard let line = WorldMap.overlay(s, r, F, cam: WorldMap.camera(s, F, t), design: project.design, at: t, width: W, height: H, device: device) else { pass(cb, out, "copy") { $0.setFragmentTexture(o, index: 0) }; return }
        pass(cb, out, "titles") { e in var u = SIMD4<Float>(0, 0, 0, Float(W) / Float(H)); e.setFragmentTexture(o, index: 0); e.setFragmentTexture(line, index: 1); e.setFragmentTexture(o, index: 2); e.setFragmentBytes(&u, length: 16, index: 0) }
    }
}
