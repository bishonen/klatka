import AVFoundation
import KlatkaCore
import SwiftUI

/// Small pictures for grids and the timeline. Memory first, then disk, then the NAS.
final class Thumbs: @unchecked Sendable {
    static let shared = Thumbs()
    private let mem = NSCache<NSString, CGImage>()
    private let q = DispatchQueue(label: "klatka.thumbs", qos: .userInitiated, attributes: .concurrent)
    private var stack: [(String, MediaItem, Double?)] = [], running = 0
    private let lock = NSLock()
    private var waiting: [String: [(CGImage?) -> Void]] = [:]
    init() { mem.countLimit = 3000 }

    static func key(_ m: MediaItem, _ at: Double?) -> String { m.id + (at.map { "_\(Int($0 * 2))" } ?? "") }
    func cached(_ m: MediaItem, at: Double? = nil) -> CGImage? { mem.object(forKey: Self.key(m, at) as NSString) }

    func load(_ m: MediaItem, at: Double? = nil, _ done: @escaping (CGImage?) -> Void) {
        let k = Self.key(m, at)
        if let i = mem.object(forKey: k as NSString) { done(i); return }
        lock.lock()
        if waiting[k] != nil { waiting[k]!.append(done); lock.unlock(); return }
        waiting[k] = [done]
        stack.append((k, m, at))
        // far too many waiting means someone is flying through the grid: forget the oldest
        var lost: [(CGImage?) -> Void] = []
        if stack.count > 500 { lost = waiting.removeValue(forKey: stack.removeFirst().0) ?? [] }
        let go = running < 6; if go { running += 1 }
        lock.unlock()
        lost.forEach { $0(nil) }
        if go { q.async { self.work() } }
    }

    /// Newest request first: that is what's on screen.
    private func work() {
        while true {
            lock.lock()
            guard let (k, m, at) = stack.popLast() else { running -= 1; lock.unlock(); return }
            lock.unlock()
            let img = autoreleasepool { make(m, at, k) }
            if let img { mem.setObject(img, forKey: k as NSString) }
            lock.lock(); let w = waiting.removeValue(forKey: k) ?? []; lock.unlock()
            DispatchQueue.main.async { w.forEach { $0(img) } }
        }
    }

    private func make(_ m: MediaItem, _ at: Double?, _ k: String) -> CGImage? {
        let u = Catalog.cache.appendingPathComponent("thumbs/\(k).jpg")
        if let i = ImageIOHelper.load(u, maxPixel: 360) { return i }
        var img: CGImage?
        if m.kind == .photo { img = (try? Fetch.mid(m)).flatMap { ImageIOHelper.load($0, maxPixel: 320, orientation: ImageIOHelper.previewOrientation(m)) } }
        else if let s = try? Fetch.skim(m) {
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: s))
            g.appliesPreferredTrackTransform = true; g.maximumSize = CGSize(width: 320, height: 320)
            g.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600); g.requestedTimeToleranceAfter = g.requestedTimeToleranceBefore
            let sem = DispatchSemaphore(value: 0)
            g.generateCGImageAsynchronously(for: CMTime(seconds: at ?? m.duration * 0.4, preferredTimescale: 600)) { i, _, _ in img = i; sem.signal() }
            sem.wait()
        }
        if let img, let d = try? ImageIOHelper.jpeg(img, 0.8) { try? d.write(to: u) }
        return img
    }
}

struct Thumb: View {
    let item: MediaItem
    var at: Double? = nil
    /// What has to stay in view when the picture is cropped.
    var focus = CGPoint(x: 0.5, y: 0.5)
    @State private var img: CGImage?
    @State private var last = ""
    @State private var want = ""
    var body: some View {
        Color.clear.overlay {
            if let i = img ?? Thumbs.shared.cached(item, at: at) {
                GeometryReader { g in
                    let a = Double(i.width) / Double(i.height), h = max(g.size.height, g.size.width / a), w = h * a
                    Image(decorative: i, scale: 1).resizable().frame(width: w, height: h)
                        .offset(x: min(0, max(g.size.width - w, g.size.width / 2 - focus.x * w)), y: min(0, max(g.size.height - h, g.size.height / 2 - focus.y * h)))
                }
            } else { Rectangle().fill(Ink.well) }
        }
        .clipped()
        .task(id: Thumbs.key(item, at)) { if last != item.id { img = nil; last = item.id }; let k = Thumbs.key(item, at); want = k; Thumbs.shared.load(item, at: at) { if want == k, let i = $0 { img = i } } }
    }
}

/// A thumbnail that runs through its video while the mouse moves over it.
struct SkimThumb: View {
    let item: MediaItem
    /// The second it shows while nobody points at it.
    var start: Double? = nil
    /// Called with the second under the mouse.
    var pick: ((Double?) -> Void)? = nil
    @State private var at: Double?
    @State private var width = 100.0
    var body: some View {
        let t = Thumb(item: item, at: at ?? start).background { GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { width = $1 } } }.contentShape(.rect)
            .overlay(alignment: .bottomLeading) { if let at, pick != nil { Text(clock(at)).font(Ink.edge(9)).foregroundStyle(.black).padding(.horizontal, 4).padding(.vertical, 2).background(Ink.amber).clipShape(.rect(cornerRadius: 3)).padding(3).allowsHitTesting(false) } }
            .onContinuousHover { h in
                guard item.kind == .video else { return }
                // long clips in finer steps, so every moment can be reached
                let n = min(24, max(8, (item.duration / 2).rounded()))
                if case .active(let q) = h { let k = (max(0, min(0.999, q.x / max(1, width))) * n).rounded(.down); at = item.duration * (k + 0.5) / n } else { at = nil }
            }
        if let pick { t.onTapGesture { pick(at ?? start) } } else { t }
    }
}

/// Neutral greys so colours in the picture can be judged; amber like the edge print on film stock.
enum Ink {
    static let base = Color(white: 0.085), panel = Color(white: 0.118), well = Color(white: 0.17), line = Color(white: 0.22)
    static let text = Color(white: 0.92), dim = Color(white: 0.60), faint = Color(white: 0.40)
    static let amber = Color(red: 1.0, green: 0.66, blue: 0.22)
    static func serif(_ s: CGFloat, _ w: Font.Weight = .semibold) -> Font { .system(size: s, weight: w, design: .serif) }
    static func edge(_ s: CGFloat) -> Font { .system(size: s, weight: .bold, design: .monospaced) }
}
