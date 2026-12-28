import Foundation

/// What Klatka keeps on this Mac, what it is for, and what happens when it goes. Nothing here ever touches the photo folder.
public enum Storage {
    public struct Kind: Identifiable, Sendable {
        public let id: String, title: String, about: String, after: String, folders: [String]
    }
    /// Working copies, in the cache folder. Each file starts with the id of the picture it belongs to.
    public static let kinds: [Kind] = [
        .init(id: "previews", title: "Previews", about: "Photos in medium size and small copies of videos. Used for searching, choosing and editing.", after: "They are fetched again when needed. Editing starts slower until then.", folders: ["mid", "skim"]),
        .init(id: "originals", title: "Originals for your films", about: "Full-size photos and the seconds of video that appear in films.", after: "They are fetched again when you open or export a film. What films took from memory cards stays, because it may exist nowhere else.", folders: ["big", "clips"]),
        .init(id: "made", title: "Worked out on this Mac", about: "Thumbnails, depth, cut-out people and steadied video.", after: "It is worked out again when needed, which takes a while for films with many cut-outs.", folders: ["thumbs", "depth", "matte", "cut", "steady"]),
    ]
    public struct Report: Sendable {
        /// Bytes for each picture, for each kind.
        public var items: [String: [String: Int]] = [:]
        public var kinds: [String: Int] = [:]
        public var models = 0, oldModels = 0, music = 0, films = 0, catalogues: [String: Int] = [:]
        public var total: Int { kinds.values.reduce(0, +) + models + oldModels + music + films + catalogues.values.reduce(0, +) }
        public func bytes(_ id: String) -> Int { items[id]?.values.reduce(0, +) ?? 0 }
    }

    private static func size(_ u: URL) -> Int {
        guard let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey]) else { return 0 }
        if v.isDirectory != true { return v.totalFileAllocatedSize ?? 0 }
        return list(u).reduce(0) { $0 + size($1) }
    }
    private static func list(_ u: URL) -> [URL] { (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey])) ?? [] }
    static func id(_ name: String) -> String { String(name.prefix { $0.isHexDigit }) }

    /// Models of version 2. Only the old app still needs them.
    static var oldModels: [URL] { list(Catalog.support.appendingPathComponent("Models")).filter { $0.lastPathComponent.hasPrefix("mobileclip") || $0.lastPathComponent.hasPrefix("bpe_simple") } }

    public static func scan() -> Report {
        var r = Report()
        for k in kinds { for d in k.folders { for u in list(Catalog.cache.appendingPathComponent(d)) { let n = size(u); r.kinds[k.id, default: 0] += n; r.items[id(u.lastPathComponent), default: [:]][k.id, default: 0] += n } } }
        r.oldModels = oldModels.reduce(0) { $0 + size($1) }
        r.models = size(Catalog.support.appendingPathComponent("Models")) - r.oldModels
        r.music = size(Catalog.support.appendingPathComponent("Music")); r.films = size(Catalog.support.appendingPathComponent("Films"))
        for u in list(Catalog.support) where u.lastPathComponent.hasPrefix("catalog") { let n = u.lastPathComponent; r.catalogues[String(n.prefix(upTo: n.range(of: ".sqlite")?.upperBound ?? n.endIndex)), default: 0] += size(u) }
        return r
    }

    /// The working copies of one picture.
    public static func copies(_ id: String) -> [URL] { kinds.flatMap(\.folders).flatMap { d in list(Catalog.cache.appendingPathComponent(d)).filter { self.id($0.lastPathComponent) == id } } }

    /// Deletes working copies: of one kind, of some pictures, or everything but some pictures. Returns the bytes that are free now.
    @discardableResult public static func clear(kinds which: Set<String>? = nil, only: Set<String>? = nil, except: Set<String> = []) -> Int {
        var n = 0; let root = Catalog.cache.standardizedFileURL.path + "/", kept = which?.contains("originals") ?? true ? Cards.kept() : []
        for k in kinds where which?.contains(k.id) ?? true { for d in k.folders { for u in list(Catalog.cache.appendingPathComponent(d)) {
            let i = id(u.lastPathComponent)
            // only what lies in Klatka's own cache folder, whatever the names say
            guard u.standardizedFileURL.path.hasPrefix(root), only?.contains(i) ?? true, !except.contains(i), k.id != "originals" || !kept.contains(i) else { continue }
            let s = size(u); if (try? FileManager.default.removeItem(at: u)) != nil { n += s }
        } } }
        return n
    }
    public static func clearOldModels() { for u in oldModels { try? FileManager.default.trashItem(at: u, resultingItemURL: nil) } }
}

/// What a film is made of.
public struct Usage: Identifiable, Sendable {
    public var id: URL { url }
    public let url: URL, name: String, changed: Date, seconds: Double, shots: Int, song: String?, place: String?
    /// Every picture in it, with the first moment it appears.
    public let pictures: [String: Double]
    public let cover: MediaItem?
    public init?(_ u: URL, places: [Place]) {
        guard let p = try? Project.load(u) else { return nil }
        var at: [String: Double] = [:], n: [String: Int] = [:]
        for s in p.shots { for c in s.cells + s.tiles { for m in [c.item] + c.burst where at[m.id] == nil { at[m.id] = s.start + (s.cells.contains(c) ? c.delay : 0); if n.values.reduce(0, +) < 40, let x = Place.of(m, in: places) { n[x.catalogue, default: 0] += 1 } } } }
        url = u; name = u.deletingPathExtension().lastPathComponent; seconds = p.duration; shots = p.shots.count; song = p.musicPath; pictures = at
        changed = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        place = n.max { $0.value < $1.value }?.key; cover = p.shots.first?.cells.first?.item
    }
}

extension Project {
    /// Pictures that moved to another folder are found there.
    @discardableResult public mutating func follow(_ moved: [String: String], _ find: (String) -> MediaItem?) -> Int {
        guard !moved.isEmpty else { return 0 }
        var n = 0
        func new(_ m: inout MediaItem) { if let i = moved[m.id], let x = find(i) { m = x; n += 1 } }
        func each(_ c: inout [Cell]) { for k in c.indices { new(&c[k].item); for b in c[k].burst.indices { new(&c[k].burst[b]) } } }
        for i in shots.indices { each(&shots[i].cells); each(&shots[i].tiles) }
        for i in bench.indices { for k in bench[i].indices { new(&bench[i][k]) } }
        return n
    }
}

/// What Klatka thinks of one picture, in numbers a person can read.
public struct Verdict: Sendable {
    public var words: [(String, Double)] = [], kept: String?
    public init(_ m: MediaItem, _ a: Analysis, _ e: [Float]) {
        let ax = Director.Axes(), n = Sight.size; guard ax.whole, e.count >= n else { kept = a.look.utility ? "It can't be opened, or it is a document or a screenshot." : nil; return }
        // of a video, its best moment counts
        let k = a.moments.indices.max { a.moments[$0].look.aesthetic < a.moments[$1].look.aesthetic } ?? 0, v = Array(e[min(k * n, e.count - n)..<min(k * n, e.count - n) + n])
        words = [("Joy", ax.joy(v)), ("Landscape", ax.scenic(v)), ("Tenderness", ax.tender(v)), ("Action", ax.action(v)), ("Composition", max(0, min(1, 0.5 + a.look.aesthetic * 0.5)))]
        // a video is only left out if every moment of it is
        let all = stride(from: 0, to: e.count - n + 1, by: n).map { Array(e[$0..<$0 + n]) }, way = " Klatka leaves it out unless you pin it under Material."
        if all.allSatisfy(ax.isPrivate) { kept = "It may be private." + way } else if all.allSatisfy({ ax.isPrivate($0) || ax.isJunk($0) }) { kept = "It looks like a document, a screen or a snapshot of a thing." + way } else if a.look.utility, a.look.faces.isEmpty { kept = "It looks like a document or a screenshot." } else if min(m.width, m.height) < 700 { kept = "It is too small for a film." }
    }
}
