import Accelerate
import CoreGraphics
import CoreML
import Foundation

/// Google's SigLIP 2: pictures and words in one space, so "kid on a swing" finds a kid on a swing. Runs on this Mac.
public final class Sight: @unchecked Sendable {
    static let pictures = "siglip2-base-patch16-256-image-fp16", words = "siglip2-base-patch16-256-text-fp16", vocabulary = "siglip2-tokenizer.model"
    /// Goes up when the model changes: pictures seen by an older one are looked at again.
    static let version = 2
    /// Numbers per picture.
    public static let size = 768

    public static let shared = try? Sight()
    /// Two locks, so that a search doesn't wait for pictures being looked at.
    private let looking = NSLock()
    private var eye: MLModel?
    private lazy var text: MLModel? = try? Models.load(Self.words)
    private lazy var splitter: Splitter? = try? Splitter(Models.dir.appendingPathComponent(Self.vocabulary))
    private let lock = NSLock()
    /// What words mean to the model never changes, so the answers are kept: loading the half gigabyte that knows words takes seconds.
    private static let notes = Catalog.cache.appendingPathComponent("words-\(version).plist")
    private lazy var cache: [String: Data] = (try? PropertyListDecoder().decode([String: Data].self, from: Data(contentsOf: Self.notes))) ?? [:]
    private var saving = false

    init() throws { guard Models.has(Self.pictures), Models.has(Self.words) else { throw KlatkaError("The models are missing. Open the setup in Klatka, it will fetch them.") } }
    /// Loaded when the first picture comes: a start without new pictures doesn't need it.
    private func image() -> MLModel? {
        looking.lock(); defer { looking.unlock() }
        if eye == nil { eye = try? Models.load(Self.pictures) }
        return eye
    }

    private static func unit(_ v: [Float]) -> [Float] { let n = sqrt(vDSP.sumOfSquares(v)); return n > 0 ? vDSP.divide(v, n) : v }
    private static func ask(_ m: MLModel, _ a: MLMultiArray) -> [Float] {
        guard let name = m.modelDescription.inputDescriptionsByName.keys.first, let f = try? MLDictionaryFeatureProvider(dictionary: [name: MLFeatureValue(multiArray: a)]),
              let r = try? m.prediction(from: f), let out = r.featureNames.first, let v = r.featureValue(for: out)?.multiArrayValue, v.count == size else { return [] }
        return unit(MLShapedArray<Float>(converting: v).scalars)
    }

    public func embed(_ img: CGImage) -> [Float] {
        let N = Self.side, w = img.width, h = img.height
        guard w > 1, h > 1, let a = try? MLMultiArray(shape: [1, 3, N as NSNumber, N as NSNumber], dataType: .float32) else { return [] }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        px.withUnsafeMutableBytes { p in
            CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?
                .draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        // The whole picture, squeezed into a square, first across and then down. The model was trained on pictures made
        // smaller in exactly this way, and Core Graphics does it differently enough to change what it sees.
        let X = Self.mix(w), Y = Self.mix(h); var rows = [Float](repeating: 0, count: N * h * 3)
        px.withUnsafeBufferPointer { p in rows.withUnsafeMutableBufferPointer { r in
            for y in 0..<h { for x in 0..<N {
                var R: Float = 0, G: Float = 0, B: Float = 0, q = p.baseAddress! + (y * w + X[x].from) * 4
                for k in X[x].by { R += k * Float(q[0]); G += k * Float(q[1]); B += k * Float(q[2]); q += 4 }
                let o = (y * N + x) * 3; r[o] = R; r[o + 1] = G; r[o + 2] = B
            } }
        } }
        a.withUnsafeMutableBufferPointer(ofType: Float.self) { f, _ in rows.withUnsafeBufferPointer { r in
            for y in 0..<N { for x in 0..<N { for c in 0..<3 {
                var v: Float = 0, o = (Y[y].from * N + x) * 3 + c
                for k in Y[y].by { v += k * r[o]; o += N * 3 }
                f[(c * N + y) * N + x] = v / 127.5 - 1
            } } }
        } }
        return image().map { Self.ask($0, a) } ?? []
    }
    private static let side = 256
    /// Which pixels of a row of `n` go into each of the 256, and how much each counts: a triangle as wide as the reduction.
    private static func mix(_ n: Int) -> [(from: Int, by: [Float])] {
        let s = Double(n) / Double(side), reach = max(1, s)
        return (0..<side).map { i in
            let c = (Double(i) + 0.5) * s, a = max(0, Int((c - reach + 0.5).rounded(.down))), b = min(n, Int((c + reach + 0.5).rounded(.down)))
            let k = (a..<max(a + 1, b)).map { max(0, 1 - abs((Double($0) + 0.5 - c) / reach)) }, sum = max(1e-9, k.reduce(0, +))
            return (a, k.map { Float($0 / sum) })
        }
    }

    public func embed(_ s: String) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[s], c.count == Self.size * 4 { return c.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }
        guard let text, let splitter, let a = try? MLMultiArray(shape: [1, 64], dataType: .int32) else { return [] }
        let t = splitter.encode(s)
        a.withUnsafeMutableBufferPointer(ofType: Int32.self) { b, _ in for i in 0..<64 { b[i] = i < t.count ? Int32(t[i]) : 0 } }
        let v = Self.ask(text, a)
        if !v.isEmpty { cache[s] = v.withUnsafeBufferPointer { Data(buffer: $0) }; save() }
        return v
    }

    /// Writes the notes down a little later, many at once. Searches are kept too, up to a few hundred.
    private func save() {
        if saving { return }; saving = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) { [self] in
            lock.lock(); let now = cache.count > 600 ? [:] : cache; saving = false; lock.unlock()
            try? PropertyListEncoder().encode(now).write(to: Self.notes, options: .atomic)
        }
    }

    /// How much two pictures look alike, from 0 to 1. The model's own numbers crowd together near the top; this spreads them,
    /// so that 0.7 is the same day, 0.86 the same scene and 0.93 nearly the same picture. Measured on 300,000 pairs.
    public static func alike(_ a: [Float], _ b: [Float]) -> Double {
        let x = dot(a, b); guard let k = scale.firstIndex(where: { x < $0.0 }), k > 0 else { return x <= 0 ? 0 : 1 }
        let (x0, y0) = scale[k - 1], (x1, y1) = scale[k]; return y0 + (y1 - y0) * (x - x0) / (x1 - x0)
    }
    private static let scale = [(0, 0), (0.704, 0.5), (0.751, 0.6), (0.805, 0.7), (0.851, 0.78), (0.9, 0.86), (0.912, 0.88), (0.938, 0.92), (0.945, 0.93), (0.975, 0.97), (1.0, 1.0)]

    public static func dot(_ a: [Float], _ b: [Float]) -> Double { a.count == b.count && !a.isEmpty ? Double(vDSP.dot(a, b)) : 0 }
}

/// Cuts text into the pieces the model knows (a SentencePiece vocabulary, joined pair by pair, best score first).
public final class Splitter {
    private var ids: [String: (id: Int, score: Float)] = [:], bytes = [Int](repeating: 3, count: 256)

    public init(_ url: URL) throws {
        let d = try Data(contentsOf: url); ids.reserveCapacity(260_000)
        // the file is a list of pieces: 1 = text, 2 = score, 3 = kind
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            var i = 0, id = 0
            func number() -> Int { var v = 0, s = 0; while i < b.count { let x = Int(b[i]); i += 1; v |= (x & 127) << s; s += 7; if x < 128 { break } }; return v }
            func skip(_ wire: Int) { switch wire { case 0: _ = number(); case 1: i += 8; case 2: let n = number(); i += n; case 5: i += 4; default: i = b.count } }
            while i < b.count {
                let tag = number()
                guard tag == 10 else { skip(tag & 7); continue }
                let end = number() + i; var piece = "", score: Float = 0, kind = 1
                while i < min(end, b.count) {
                    let t = number()
                    switch t {
                    case 10: let n = number(); piece = String(decoding: b[i..<min(b.count, i + n)], as: UTF8.self); i += n
                    case 21: score = b.loadUnaligned(fromByteOffset: i, as: Float.self); i += 4
                    case 24: kind = number()
                    default: skip(t & 7)
                    }
                }
                i = end
                if kind == 1 { ids[piece] = (id, score) } else if kind == 6, let x = UInt8(piece.dropFirst(3).dropLast(), radix: 16) { bytes[Int(x)] = id }
                id += 1
            }
        }
        guard ids.count > 100_000 else { throw KlatkaError("The word list of the model is damaged. Open the setup, it will fetch it again.") }
    }

    /// At most 64 numbers, the last one says "end".
    public func encode(_ s: String) -> [Int] {
        let t = s.lowercased().precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: "\u{2581}")
        var w = t.unicodeScalars.map { String($0) }
        while w.count > 1 {
            var best = -Float.infinity, at = -1
            for i in 0..<w.count - 1 { if let p = ids[w[i] + w[i + 1]], p.score > best { best = p.score; at = i } }
            if at < 0 { break }
            w.replaceSubrange(at...at + 1, with: [w[at] + w[at + 1]])
        }
        return Array(w.flatMap { p in ids[p].map { [$0.id] } ?? p.utf8.map { bytes[Int($0)] } }.prefix(63)) + [1]
    }
}
