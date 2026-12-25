import Accelerate
import AVFoundation
import Foundation

/// Takes the wobble out of hand-held video. Measures how the whole picture moves from frame to frame,
/// separates what someone meant (a pan) from what their hands did, and gives back the difference.
public struct Steady: Codable, Sendable {
    /// Source times and what to add to a source position there: shift in picture widths / heights, scale, rotation.
    var t: [Double] = [], x: [Float] = [], y: [Float] = [], s: [Float] = [], r: [Float] = []
    /// How much of the picture's edge is needed for it.
    public var margin = 0.0
    /// Average frame-to-frame jitter before, and what is left of it, in thousandths of the width.
    public var before = 0.0, after = 0.0

    func at(_ time: Double) -> SIMD4<Float> {
        guard !t.isEmpty else { return .zero }
        var lo = 0, hi = t.count - 1
        while lo < hi { let m = (lo + hi + 1) / 2; if t[m] <= time + 0.002 { lo = m } else { hi = m - 1 } }
        return .init(x[lo], y[lo], s[lo], r[lo])
    }

    static let limit = 0.030
    static let version = 3

    static func path(_ url: URL, from a: Double, to b: Double) -> Steady? {
        let dir = Catalog.cache.appendingPathComponent("steady")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)-\(url.deletingLastPathComponent().lastPathComponent)_\(Int(a * 10))_\(Int(b * 10)).v\(version)")
        if let d = try? Data(contentsOf: f) { return try? JSONDecoder().decode(Steady.self, from: d) }
        let s = measure(url, from: a, to: b)
        try? JSONEncoder().encode(s ?? Steady()).write(to: f)
        return s
    }

    // MARK: Measuring

    struct Level { var w: Int, h: Int, px: [Float] }

    static func pyramid(_ p: [Float], _ w: Int, _ h: Int) -> [Level] {
        var l = [Level(w: w, h: h, px: p)]
        for _ in 0..<2 {
            let a = l.last!, W = a.w / 2, H = a.h / 2
            var o = [Float](repeating: 0, count: W * H)
            for y in 0..<H { for x in 0..<W { let i = 2 * y * a.w + 2 * x; o[y * W + x] = (a.px[i] + a.px[i + 1] + a.px[i + a.w] + a.px[i + a.w + 1]) / 4 } }
            l.append(Level(w: W, h: H, px: o))
        }
        return l
    }

    /// Shift, scale and rotation that carry frame `a` into frame `b`. Moving people count for little: most of the picture decides.
    static func align(_ a: [Level], _ b: [Level]) -> (x: Double, y: Double, s: Double, r: Double, sure: Double) {
        var p = [0.0, 0.0, 0.0, 0.0], sure = 0.0
        for l in stride(from: a.count - 1, through: 0, by: -1) {
            let A = a[l], B = b[l], w = A.w, h = A.h, cx = Double(w) / 2, cy = Double(h) / 2
            if l < a.count - 1 { p[0] *= 2; p[1] *= 2 }
            // points with something to hold on to, spread over the picture
            var pts: [(Int, Int, Float, Float)] = []
            let cell = max(8, w / 20)
            for gy in stride(from: 3, to: h - cell, by: cell) { for gx in stride(from: 3, to: w - cell, by: cell) {
                var best: [(Float, Int, Int, Float, Float)] = []
                for y in stride(from: gy, to: min(h - 3, gy + cell), by: l == 0 ? 2 : 1) { for x in stride(from: gx, to: min(w - 3, gx + cell), by: l == 0 ? 2 : 1) {
                    let i = y * w + x, dx = (A.px[i + 1] - A.px[i - 1]) / 2, dy = (A.px[i + w] - A.px[i - w]) / 2, g = dx * dx + dy * dy
                    if g > 9 { best.append((g, x, y, dx, dy)) }
                } }
                best.sort { $0.0 > $1.0 }
                for q in best.prefix(10) { pts.append((q.1, q.2, q.3, q.4)) }
            } }
            guard pts.count > 40 else { continue }
            var res = [Double](repeating: 0, count: pts.count)
            for it in 0..<(l == 0 ? 7 : 10) {
                var ok = 0
                for (k, q) in pts.enumerated() {
                    let X = Double(q.0) - cx, Y = Double(q.1) - cy
                    let u = Double(q.0) + p[0] + p[2] * X - p[3] * Y, v = Double(q.1) + p[1] + p[3] * X + p[2] * Y
                    guard u >= 1, v >= 1, u < Double(w - 2), v < Double(h - 2) else { res[k] = .nan; continue }
                    let ix = Int(u), iy = Int(v), fx = Float(u) - Float(ix), fy = Float(v) - Float(iy), j = iy * w + ix
                    let s = (B.px[j] * (1 - fx) + B.px[j + 1] * fx) * (1 - fy) + (B.px[j + w] * (1 - fx) + B.px[j + w + 1] * fx) * fy
                    res[k] = Double(s - A.px[q.1 * w + q.0]); ok += 1
                }
                guard ok > 30 else { break }
                let v = res.filter { !$0.isNaN }.sorted(), mid = v[v.count / 2]
                let dev = v.map { abs($0 - mid) }.sorted()[v.count / 2], c = max(3.0, 2.2 * dev)
                var H = [Double](repeating: 0, count: 16), g = [0.0, 0.0, 0.0, 0.0], good = 0.0
                for (k, q) in pts.enumerated() where !res[k].isNaN {
                    let e = res[k] - mid, z = e / c, wt = 1 / ((1 + z * z) * (1 + z * z))
                    if wt > 0.4 { good += 1 }
                    let X = Double(q.0) - cx, Y = Double(q.1) - cy, gx = Double(q.2), gy = Double(q.3)
                    let J = [gx, gy, gx * X + gy * Y, -gx * Y + gy * X]
                    for m in 0..<4 { g[m] += wt * J[m] * e; for n in m..<4 { H[m * 4 + n] += wt * J[m] * J[n] } }
                }
                for m in 0..<4 { for n in 0..<m { H[m * 4 + n] = H[n * 4 + m] }; H[m * 4 + m] *= 1.0001 }
                sure = good / Double(ok)
                guard let d = solve(H, g) else { break }
                for m in 0..<4 { p[m] -= d[m] }
                if it > 2, abs(d[0]) + abs(d[1]) < 0.004 { break }
            }
        }
        return (p[0], p[1], p[2], p[3], sure)
    }
    private static func solve(_ A: [Double], _ b: [Double]) -> [Double]? {
        var m = A, v = b
        for i in 0..<4 {
            guard let q = (i..<4).max(by: { abs(m[$0 * 4 + i]) < abs(m[$1 * 4 + i]) }), abs(m[q * 4 + i]) > 1e-9 else { return nil }
            if q != i { for k in 0..<4 { m.swapAt(i * 4 + k, q * 4 + k) }; v.swapAt(i, q) }
            for r in 0..<4 where r != i { let f = m[r * 4 + i] / m[i * 4 + i]; for k in i..<4 { m[r * 4 + k] -= f * m[i * 4 + k] }; v[r] -= f * v[i] }
        }
        return (0..<4).map { v[$0] / m[$0 * 4 + $0] }
    }

    public static func measure(_ url: URL, from a: Double, to b: Double) -> Steady? {
        let asset = AVURLAsset(url: url), sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var track: AVAssetTrack?
        Task.detached { track = try? await asset.loadTracks(withMediaType: .video).first; sem.signal() }
        sem.wait()
        guard let track, let rd = try? AVAssetReader(asset: asset) else { return nil }
        let N = track.naturalSize, W = N.width >= N.height ? 320 : 180 / 4 * 4, H = max(64, Int((Double(W) * N.height / N.width / 4).rounded()) * 4)
        let o = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H])
        o.alwaysCopiesSampleData = false
        rd.timeRange = CMTimeRange(start: CMTime(seconds: max(0, a), preferredTimescale: 90000), end: CMTime(seconds: b, preferredTimescale: 90000))
        rd.add(o); guard rd.startReading() else { return nil }
        var out = Steady(), last: [Level]?, X = [Double](), Y = X, S = X, R = X, lost = 0
        while let sb = o.copyNextSampleBuffer() {
            guard let pb = CMSampleBufferGetImageBuffer(sb) else { continue }
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            let bpr = CVPixelBufferGetBytesPerRowOfPlane(pb, 0), base = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
            var px = [Float](repeating: 0, count: W * H)
            for y in 0..<H { for x in 0..<W { px[y * W + x] = Float(base[y * bpr + x]) } }
            CVPixelBufferUnlockBaseAddress(pb, .readOnly)
            // a touch of blur keeps noise from pulling
            let now = pyramid(Cutout.box(px, W, H, 1), W, H)
            var d = (x: 0.0, y: 0.0, s: 0.0, r: 0.0, sure: 1.0)
            if let last { d = align(last, now) }
            if d.sure < 0.35 || abs(d.x) > Double(W) * 0.12 || abs(d.y) > Double(H) * 0.12 || abs(d.r) > 0.1 || abs(d.s) > 0.1 { d = (0, 0, 0, 0, 0); lost += 1 }
            out.t.append(CMSampleBufferGetPresentationTimeStamp(sb).seconds)
            X.append((X.last ?? 0) + d.x / Double(W)); Y.append((Y.last ?? 0) + d.y / Double(H)); S.append((S.last ?? 0) + d.s); R.append((R.last ?? 0) + d.r)
            last = now
        }
        let n = out.t.count
        guard n > 12, lost * 4 < n else { return nil }
        let dt = (out.t[n - 1] - out.t[0]) / Double(n - 1)
        /// What the camera was meant to do. Little movement overall means: hold still.
        func intent(_ v: [Double], _ small: Double) -> [Double] {
            let range = v.max()! - v.min()!, sigma = (range < small ? 2.6 : 0.62) / dt, k = Int(sigma * 2.6)
            // continue the line past both ends, so it doesn't bend there
            let m = min(n - 1, max(4, Int(0.4 / dt))), a0 = (v[m] - v[0]) / Double(m), a1 = (v[n - 1] - v[n - 1 - m]) / Double(m)
            return (0..<n).map { i in
                var s = 0.0, w = 0.0
                for j in -k...k { let q = i + j, g = exp(-Double(j * j) / (2 * sigma * sigma)); s += g * (q < 0 ? v[0] + a0 * Double(q) : q >= n ? v[n - 1] + a1 * Double(q - n + 1) : v[q]); w += g }
                return s / w
            }
        }
        let sx = intent(X, 0.03), sy = intent(Y, 0.04), ss = intent(S, 0.02), sr = intent(R, 0.02)
        func soft(_ v: Double, _ l: Double) -> Double { l * tanh(v / l) }
        let asp = Double(W) / Double(H)
        for i in 0..<n {
            let x = soft(X[i] - sx[i], limit), y = soft(Y[i] - sy[i], limit), s = soft(S[i] - ss[i], 0.02), r = soft(R[i] - sr[i], 0.022)
            out.x.append(Float(x)); out.y.append(Float(y)); out.s.append(Float(s)); out.r.append(Float(r))
            let zoomed: Double = abs(s) / 2, turned: Double = abs(r) / 2
            let mx: Double = abs(x) + zoomed + turned / asp
            let my: Double = abs(y) + zoomed + turned * asp
            out.margin = max(out.margin, max(mx, my))
        }
        func jitter(_ v: [Double]) -> Double {
            var sum = 0.0
            for i in 2..<n { let bend: Double = v[i] - 2 * v[i - 1] + v[i - 2]; sum += abs(bend) }
            return sum / Double(n - 2) * 1000
        }
        out.before = jitter(X) + jitter(Y) / asp
        let restX = zip(X, out.x).map { (a: Double, b: Float) -> Double in a - Double(b) }, restY = zip(Y, out.y).map { (a: Double, b: Float) -> Double in a - Double(b) }
        out.after = jitter(restX) + jitter(restY) / asp
        out.margin = min(0.045, out.margin)
        // a gimbal already did the work: don't pay for it with sharpness
        if out.before < 0.14 || out.after > out.before * 0.75 { var none = Steady(); none.before = out.before; none.after = out.before; return none }
        return out
    }
}
