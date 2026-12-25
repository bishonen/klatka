import Foundation
import Metal
import simd

/// Pictures as objects in a room, and a camera that moves between them: prints on a table, a gallery, a film running backwards, a map.
struct Camera {
    var p: SIMD3<Double>, yaw = 0.0, pitch = 0.0, roll = 0.0
    /// Half the height seen at distance 1.
    static let lens = 0.5
    /// Right, up, forward.
    var basis: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) {
        let f = SIMD3(sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch)), r = SIMD3(cos(yaw), 0, sin(yaw)), u = cross(r, f)
        return (r * cos(roll) + u * sin(roll), u * cos(roll) - r * sin(roll), f)
    }
    /// Where a point appears in the frame (0…1, from the top left), and how far away it is.
    func see(_ q: SIMD3<Double>, aspect A: Double) -> (x: Double, y: Double, far: Double)? {
        let (r, u, f) = basis, d = q - p, z = dot(d, f); guard z > 0.02 else { return nil }
        return (0.5 + dot(d, r) / z / Self.lens / A / 2, 0.5 - dot(d, u) / z / Self.lens / 2, z)
    }
}

struct Panel {
    var c: SIMD3<Double>, x: SIMD3<Double>, y: SIMD3<Double>
    /// Which picture of the shot; the last one is also there in full size.
    var picture: Int
    var border = 0.0, shadow = 0.0, soft = 0.1, light = 1.0, blur = 0.0, paper = 1.0, opacity = 1.0
}

extension Renderer {
    struct QuadU { var c, x, y, tex, p, v: SIMD4<Float> }
    struct SpaceU { var eye, eyeV, r, u, f, rV, uV, fV, a, b, c: SIMD4<Float> }

    /// When the last movement of a shot is over (or, for prints, begins).
    public static func mark(_ s: Shot) -> Double {
        // a shot someone has made shorter still has time for its last movement
        if s.layout == .quad { return s.mark > 0 ? max(0.1, min(s.mark, s.duration - quadDive - 0.1)) : 0 }
        if s.layout == .prints { return s.mark > s.duration ? s.mark : s.mark > 0 ? min(s.mark, max(0.4, s.duration - printDive - 0.1)) : s.duration * 0.68 }
        return s.mark > 0 ? min(s.mark, s.duration) : s.duration * 0.68
    }
    static let printDive = 0.7
    /// Which picture of a rewind is in front, counted from the first: slow, then a blur, then slow again.
    static func rewound(_ s: Shot, _ t: Double) -> Double { let q = min(1, max(0, t / mark(s))); return Double(s.tiles.count) * (0.93 * TitlePainter.sway(q) + 0.07 * (1 - pow(1 - q, 2))) }

    private static func dice(_ i: Int, _ k: Int) -> Double { let x = sin(Double(i) * 127.1 + Double(k) * 311.7) * 43758.5453; return x - x.rounded(.down) }

    func drawSpace(_ cb: MTLCommandBuffer, _ s: Shot, at t: Double, into out: MTLTexture) {
        let W = out.width, H = out.height, A = Double(W) / Double(H), n = s.tiles.count, mark = Self.mark(s)
        if s.layout == .map { drawMap(cb, s, at: t, into: out); return }
        var one = s; one.layout = .full
        // the last picture has filled the frame: from here on it is simply that picture
        let whole = s.layout == .prints ? t >= mark + Self.printDive : t >= mark
        let text = project.titles.filter { $0.style == .closing && t + s.start >= $0.start }.map { min(1, (t + s.start - $0.start) / 0.9) }.max() ?? 0
        if whole || n == 0 {
            draw(cb, shot: one, at: t, into: out, matte: Self.needsMatte(project, s), under: false)
            // the last words need a quiet ground
            if text > 0 { pass(cb, out, "shade", load: true) { e in var c = SIMD4<Float>(0, 0, 0, Float(0.70 * TitlePainter.sway(text))); e.setFragmentBytes(&c, length: 16, index: 0) } }
            return
        }
        guard let atlas = store.wall(s, aspect: A, wait: final || previewBlocking) else { draw(cb, shot: one, at: t, into: out, matte: false, under: false); return }
        let hero = temp(W, H)
        draw(cb, shot: one, at: t, into: hero, matte: false, under: false)
        let cam: (Double) -> Camera, panels: (Double) -> [Panel]
        var scene = 0.0, floor = -10.0
        switch s.layout {
        case .gallery:
            let gap = 2.15, h = 0.70, floorY = -0.98; floor = floorY
            func home(_ k: Int) -> SIMD3<Double> { k == n ? SIMD3(0, 0, -Double(k) * gap - 1.2) : SIMD3((k % 2 == 0 ? -1 : 1) * (h * A * 0.80 + 0.46 + 0.22 * Self.dice(k, 1)), 0.10 * (Self.dice(k, 2) - 0.5), -Double(k) * gap) }
            let end = home(n) + SIMD3(0, 0, 1 / Camera.lens), start = SIMD3(0.0, 0.05, 2.7)
            cam = { t in
                // slower beside a picture, faster on the way to the next
                let q = min(1, max(0, t / mark)), e = 1 - pow(1 - q, 1.75), k = e * Double(n + 1), w = k - sin(2 * .pi * k) / (2 * .pi) * 0.5, x = min(1, w / Double(n + 1)), z = start.z + (end.z - start.z) * x
                let calm = pow(1 - x, 0.6) * (1 - TitlePainter.sway((x - 0.8) / 0.2))
                return Camera(p: SIMD3(0.16 * sin(k * .pi) * calm, start.y * (1 - x), z), yaw: -0.085 * sin(k * .pi) * calm, roll: 0.012 * sin(k * .pi) * calm)
            }
            panels = { t in
                let z = cam(t).p.z
                return (0...n).reversed().compactMap { k in
                    let c = home(k), far = z - c.z; guard far > -0.6 else { return nil }
                    let turn = k == n ? 0 : (k % 2 == 0 ? 1.0 : -1.0) * 0.34, m = k == n ? 1.0 : h
                    // the last one stands as large as the frame will be
                    return Panel(c: c, x: SIMD3(cos(turn), 0, -sin(turn)) * A * m, y: SIMD3(0, m, 0), picture: k, light: exp(-max(0, far - 2.6) * 0.13), blur: max(0, min(1.6, (far - 7) * 0.2)), opacity: min(1, max(0, (far + 0.1) * 2.5)))
                }
            }
        case .rewind:
            scene = 2
            let step = 2 * A + 0.10
            cam = { t in
                let i = Self.rewound(s, t), q = min(1, max(0, t / mark)), back = TitlePainter.sway(q / 0.28) * (1 - TitlePainter.sway((q - 0.74) / 0.26))
                return Camera(p: SIMD3(-i * step, 0, 2 + 0.95 * back), yaw: 0.20 * back, roll: 0.035 * back)
            }
            panels = { t in
                let i = Self.rewound(s, t), c = Int(i.rounded())
                return (max(0, c - 5)...min(n, c + 5)).map { k in Panel(c: SIMD3(-Double(k) * step, 0, 0), x: SIMD3(A, 0, 0), y: SIMD3(0, 1, 0), picture: k) }
            }
        default:        // prints
            scene = 1
            let many = n > 14, h = many ? 0.50 : 0.62, edge = 0.055
            func land(_ k: Int) -> Double { k == n ? s.cells[0].delay : s.tiles[k].delay }
            func home(_ k: Int) -> (SIMD3<Double>, Double) {
                if k == n { return (SIMD3(0.04, 0.02, 0.014 * Double(k)), -0.052) }
                let a = Double(k) * 2.39996 + 0.7, r = many ? sqrt((Double(k) + 0.6) / Double(n)) : 0.62 + 0.38 * Self.dice(k, 3)
                return (SIMD3(cos(a) * r * 1.02 * A * (many ? 1.55 : 1), sin(a) * r * 0.80 * (many ? 1.35 : 1), 0.014 * Double(k)), (Self.dice(k, 4) - 0.5) * 0.46)
            }
            let far = many ? 4.1 : 3.35, (hc, hr) = home(n)
            cam = { t in
                let u = t / s.duration, e = TitlePainter.sway((t - mark) / Self.printDive), z = far - 0.35 * u
                let d = exp(log(z) + (log(h / Camera.lens) - log(z)) * e), rest = 1 - e
                return Camera(p: SIMD3(hc.x * e + (0.10 - 0.2 * u) * rest, hc.y * e - 0.42 * rest, hc.z * e + d), pitch: 0.13 * rest, roll: hr * e + (0.03 - 0.05 * u) * rest)
            }
            panels = { t in
                (0...n).compactMap { k in
                    let fall = 0.30, u = min(1, (t - land(k) + fall) / fall); guard u > 0 else { return nil }
                    let up = 1 - u * u, (c0, r0) = home(k), a = Double(k) * 1.9, c = c0 + SIMD3(cos(a) * 0.5 * (1 - u), sin(a) * 0.5 * (1 - u), up * 1.5), r = r0 + (1 - u) * (k % 2 == 0 ? 0.7 : -0.7)
                    return Panel(c: c, x: SIMD3(cos(r), sin(r), 0) * h * A, y: SIMD3(-sin(r), cos(r), 0) * h, picture: k, border: edge * h / 0.62, shadow: 0.62 * (1 - 0.55 * up), soft: 0.05 + 0.5 * up, light: 1, paper: 1 + 0.12 * (Self.dice(k, 5) - 0.5))
                }
            }
        }
        space(cb, cam: cam, panels: panels, at: t, atlas: atlas, grid: AssetStore.grid(s), hero: hero, full: n, scene: scene, floor: floor, light: 1 - 0.7 * TitlePainter.sway(text), into: out)
    }

    /// One picture of the room, with the shutter open for half a frame.
    func space(_ cb: MTLCommandBuffer, cam: (Double) -> Camera, panels: (Double) -> [Panel], at t: Double, atlas: MTLTexture, grid g: Int, hero: MTLTexture, full: Int, scene: Double, floor: Double, light: Double, into out: MTLTexture) {
        let dt = 0.5 / project.fps, a = cam(t - dt / 2), b = cam(t + dt / 2), m = cam(t)
        func v(_ x: SIMD3<Double>, _ w: Double = 0) -> SIMD4<Float> { SIMD4(Float(x.x), Float(x.y), Float(x.z), Float(w)) }
        let (r0, u0, f0) = a.basis, (r1, u1, f1) = b.basis, (r, u, f) = m.basis
        let was = Dictionary(panels(t - dt / 2).map { ($0.picture, $0.c) }, uniquingKeysWith: { x, _ in x }), will = Dictionary(panels(t + dt / 2).map { ($0.picture, $0.c) }, uniquingKeysWith: { x, _ in x })
        let list = panels(t)
        var q = list.map { p -> QuadU in
            let i = p.picture, G = Double(g), move = (will[i] ?? p.c) - (was[i] ?? p.c)
            return QuadU(c: v(p.c, p.opacity), x: v(p.x, p.border), y: v(p.y, p.soft), tex: SIMD4(Float(Double(i % g) / G), Float(Double(i / g) / G), Float(1 / G), Float(1 / G)),
                         p: SIMD4(Float(p.shadow), Float(p.light), Float(p.blur), Float(p.paper)), v: v(move, i == full ? 1 : 0))
        }
        if q.isEmpty { q = [QuadU(c: .zero, x: .init(1, 0, 0, 0), y: .init(0, 1, 0, 0), tex: .zero, p: .zero, v: .zero)] }
        // a fast camera needs more looks through the open shutter
        let speed = simd_length(b.p - a.p) + simd_length(f1 - f0) * 2, S = final ? (speed > 0.15 ? 24 : speed > 0.03 ? 14 : 8) : (speed > 0.15 ? 14 : speed > 0.03 ? 8 : 5)
        var su = SpaceU(eye: v(m.p), eyeV: v(b.p - a.p), r: v(r), u: v(u), f: v(f), rV: v(r1 - r0), uV: v(u1 - u0), fV: v(f1 - f0),
                        a: SIMD4(Float(Double(out.width) / Double(out.height)), Float(Camera.lens), Float(list.count), Float(S)), b: SIMD4(Float(scene), Float(floor), Float(light), 0), c: SIMD4(Float(atlas.width), Float(out.width), Float(out.height), Float(t)))
        let buf = device.makeBuffer(bytes: &q, length: MemoryLayout<QuadU>.stride * q.count)
        pass(cb, out, "space") { e in
            e.setFragmentBytes(&su, length: MemoryLayout<SpaceU>.stride, index: 0); e.setFragmentBuffer(buf, offset: 0, index: 1)
            e.setFragmentTexture(atlas, index: 0); e.setFragmentTexture(hero, index: 1)
        }
    }
}
