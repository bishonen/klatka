import CryptoKit
import Foundation
import SQLite3

public enum MediaKind: String, Codable, Sendable { case photo, video }

public struct MediaItem: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    /// Relative to the NAS photo root, or absolute for files on this Mac.
    public var path: String
    public var kind: MediaKind
    /// Wall-clock time where it was taken, stored as if it were UTC, so days group correctly.
    public var date: Double
    public var width: Int
    public var height: Int
    public var orientation: Int = 1
    public var duration: Double = 0
    public var fps: Double = 0
    public var lat: Double?
    public var lon: Double?
    public var camera: String = ""
    public var lens: String = ""
    public var hdr: Bool = false
    /// Byte ranges of the JPEGs inside a RAW file.
    public var bigOffset: Int?
    public var bigLength: Int?
    public var midOffset: Int?
    public var midLength: Int?
    /// DJI low-resolution twin.
    public var proxy: String?
    /// On a card: size and time of the file, because another one may get its name later.
    public var stamp: String?

    public var isLocal: Bool { path.hasPrefix("/") }
    public var name: String { (path as NSString).lastPathComponent }
    public var folder: String { (path as NSString).deletingLastPathComponent }
    /// The first folder; nothing for files that lie in no folder.
    public var album: String { let p = path.split(separator: "/"); return p.count > 1 ? String(p[0]) : "" }
    public var isRaw: Bool { ["nef", "arw", "dng", "cr2"].contains((path as NSString).pathExtension.lowercased()) }
    public var portrait: Bool { height > width }
    /// Sent in a chat: smaller than the original, and often taken by somebody else.
    public var fromChat: Bool { name.contains("-WA") && Importer.chat(name) != nil }
    public var aspect: Double { height > 0 ? Double(width) / Double(height) : 1.5 }
}

public struct Face: Codable, Hashable, Sendable {
    /// Normalised, origin top-left.
    public var x: Double, y: Double, w: Double, h: Double
    public var quality: Double
    public var smile: Bool
    public var eyesOpen: Bool
    public var yaw: Double
    public var area: Double { w * h }
    public var cx: Double { x + w / 2 }
    public var cy: Double { y + h / 2 }
}

public struct Box: Codable, Hashable, Sendable {
    public var x: Double, y: Double, w: Double, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    public var area: Double { w * h }
    public var cx: Double { x + w / 2 }
    public var cy: Double { y + h / 2 }
    public func union(_ o: Box) -> Box {
        let x0 = min(x, o.x), y0 = min(y, o.y)
        return Box(x: x0, y: y0, w: max(x + w, o.x + o.w) - x0, h: max(y + h, o.y + o.h) - y0)
    }
}

/// What one picture, or one moment of a video, looks like.
public struct Look: Codable, Hashable, Sendable {
    public var aesthetic: Double = 0
    public var utility: Bool = false
    public var faces: [Face] = []
    public var people: Int = 0
    public var focus: Box = .init(x: 0.3, y: 0.3, w: 0.4, h: 0.4)
    public var labels: [String: Double] = [:]
    public var luma: Double = 0.5
    public var contrast: Double = 0.2
    public var saturation: Double = 0.3
    /// Average colour, sRGB.
    public var rgb: [Double] = [0.5, 0.5, 0.5]
    public var sharpness: Double = 0.5
}

public struct VideoMoment: Codable, Hashable, Sendable {
    public var time: Double
    public var look: Look
    /// Subject movement after removing the camera's, 0…1
    public var motion: Double = 0
    /// Camera movement in frame widths per second.
    public var panX: Double = 0
    public var panY: Double = 0
    public var shake: Double = 0
    public var loudness: Double = -60
    /// laughter, speech, singing, cheering, music, water, …
    public var sounds: [String: Double] = [:]
}

public struct Analysis: Codable, Sendable {
    public var version = 1
    public var look = Look()
    public var moments: [VideoMoment] = []
    public init() {}
}

// MARK: - Store

public final class Catalog: @unchecked Sendable {
    /// Until version 2 the app was called Kadr. Films know their songs by path, so a folder with the old name stays where it is.
    private static func home(_ s: String) -> URL {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(s), old = d.appendingPathComponent("Kadr"), new = d.appendingPathComponent("Klatka")
        // Core ML makes a folder of its own called "klatka" among the caches; only one with our things in it counts
        func ours(_ u: URL) -> Bool { ["nas.json", "Films", "thumbs"].contains { FileManager.default.fileExists(atPath: u.appendingPathComponent($0).path) } }
        return ours(old) && !ours(new) ? old : new
    }
    public static let support: URL = {
        let u = home("Library/Application Support")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    public static let cache: URL = {
        let u = home("Library/Caches")
        for d in ["mid", "big", "skim", "clips", "thumbs", "depth", "matte", "cut"] {
            try? FileManager.default.createDirectory(at: u.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        return u
    }()

    /// Keeps the working copies on this Mac below a limit; whatever is needed again is fetched again.
    public static func trimCache(limit most: Int = 40_000_000_000) {
        // never more than a third of what would be free without them
        let free = (try? cache.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage.map { Int($0) } ?? most * 3
        var files: [(URL, Int, Date)] = [], sum = 0
        for d in ["mid", "big", "skim", "clips"] {
            for u in (try? FileManager.default.contentsOfDirectory(at: cache.appendingPathComponent(d), includingPropertiesForKeys: [.fileSizeKey, .contentAccessDateKey])) ?? [] {
                guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentAccessDateKey]) else { continue }
                files.append((u, v.fileSize ?? 0, v.contentAccessDate ?? .distantPast)); sum += v.fileSize ?? 0
            }
        }
        let limit = min(most, (free + sum) / 3)
        guard sum > limit else { return }
        let kept = Cards.kept()
        for f in files.sorted(by: { $0.2 < $1.2 }) where sum > limit * 8 / 10 && !kept.contains(Storage.id(f.0.lastPathComponent)) { try? FileManager.default.removeItem(at: f.0); sum -= f.1 }
    }

    private var db: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var inherited = false
    /// The file's name; it is also what tells the pictures of two folders apart.
    public let name: String
    var salt: String { NASConfig.salt(name) }

    public init(_ file: URL? = nil) throws {
        let url = file ?? Catalog.support.appendingPathComponent(NASConfig.load().catalogue); name = url.lastPathComponent
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw KlatkaError("Cannot open the catalog") }
        // first of all: if any statement of a list is refused because of a lock, the rest of the list never runs
        sqlite3_busy_timeout(db, 20000)
        exec("PRAGMA journal_mode=WAL"); exec("PRAGMA synchronous=NORMAL")
        exec("""
        CREATE TABLE IF NOT EXISTS media(id TEXT PRIMARY KEY, path TEXT, kind TEXT, date REAL, data BLOB);
        CREATE INDEX IF NOT EXISTS media_date ON media(date);
        CREATE TABLE IF NOT EXISTS seen(id TEXT PRIMARY KEY, data BLOB, emb BLOB, model INTEGER);
        CREATE TABLE IF NOT EXISTS unreadable(path TEXT PRIMARY KEY);
        CREATE TABLE IF NOT EXISTS dirs(path TEXT PRIMARY KEY, time INTEGER);
        CREATE TABLE IF NOT EXISTS moved(old TEXT PRIMARY KEY, new TEXT);
        CREATE TABLE IF NOT EXISTS out(id TEXT PRIMARY KEY);
        """)
        // the table of version 2, made with another model
        run("SELECT 1 FROM sqlite_master WHERE name='analysis'", []) { _ in self.inherited = true }
    }
    deinit { sqlite3_close(db) }

    @discardableResult func exec(_ sql: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func run(_ sql: String, _ bind: [Any?], row: ((OpaquePointer) -> Void)? = nil) {
        lock.lock(); defer { lock.unlock() }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else {
            FileHandle.standardError.write(Data("sqlite: \(String(cString: sqlite3_errmsg(db)))\n".utf8)); return
        }
        defer { sqlite3_finalize(st) }
        for (i, v) in bind.enumerated() {
            let k = Int32(i + 1)
            switch v {
            case let s as String: sqlite3_bind_text(st, k, s, -1, transient)
            case let d as Double: sqlite3_bind_double(st, k, d)
            case let n as Int64: sqlite3_bind_int64(st, k, n)
            case let d as Data: _ = d.withUnsafeBytes { sqlite3_bind_blob(st, k, $0.baseAddress, Int32(d.count), transient) }
            default: sqlite3_bind_null(st, k)
            }
        }
        var rc = sqlite3_step(st)
        while rc == SQLITE_ROW { row?(st); rc = sqlite3_step(st) }
        if rc != SQLITE_DONE { FileHandle.standardError.write(Data("sqlite: \(String(cString: sqlite3_errmsg(db)))\n".utf8)) }
    }

    private static func blob(_ st: OpaquePointer, _ c: Int32) -> Data? {
        guard let p = sqlite3_column_blob(st, c) else { return nil }
        return Data(bytes: p, count: Int(sqlite3_column_bytes(st, c)))
    }

    public func put(_ items: [MediaItem]) {
        lock.lock(); defer { lock.unlock() }
        let enc = JSONEncoder()
        exec("BEGIN")
        for i in items {
            run("INSERT OR REPLACE INTO media VALUES(?,?,?,?,?)", [i.id, i.path, i.kind.rawValue, i.date, try? enc.encode(i)])
        }
        exec("COMMIT")
    }

    public func items(from: Double = -.greatestFiniteMagnitude, to: Double = .greatestFiniteMagnitude) -> [MediaItem] {
        var out: [Data] = []
        run("SELECT data FROM media WHERE date>=? AND date<? ORDER BY date", [from, to]) { if let d = Self.blob($0, 0) { out.append(d) } }
        return Self.parallelDecode(out)
    }

    public func item(_ id: String) -> MediaItem? {
        var r: MediaItem?
        run("SELECT data FROM media WHERE id=?", [id]) { if let d = Self.blob($0, 0) { r = try? JSONDecoder().decode(MediaItem.self, from: d) } }
        return r
    }

    public func count() -> (media: Int, analysed: Int) {
        var a = 0, b = 0
        run("SELECT count(*) FROM media", []) { a = Int(sqlite3_column_int64($0, 0)) }
        run("SELECT count(*) FROM seen WHERE model=\(Sight.version)", []) { b = Int(sqlite3_column_int64($0, 0)) }
        return (a, b)
    }

    public func setAnalysis(_ id: String, _ a: Analysis, embedding: [Float]) {
        let e = embedding.withUnsafeBytes { Data($0) }
        run("INSERT OR REPLACE INTO seen VALUES(?,?,?,\(Sight.version))", [id, try? JSONEncoder().encode(a), e])
    }

    public func paths() -> Set<String> {
        var s = Set<String>()
        run("SELECT path FROM media", []) { s.insert(String(cString: sqlite3_column_text($0, 0))) }
        return s
    }
    public func forget(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN"); for p in paths { run("DELETE FROM media WHERE path=?", [p]); run("DELETE FROM unreadable WHERE path=?", [p]) }; exec("COMMIT")
    }
    /// Entries whose file was replaced by another one of the same name.
    func drop(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN"); for i in ids { run("DELETE FROM media WHERE id=?", [i]) }; exec("COMMIT")
    }
    func items(at paths: [String]) -> [MediaItem] {
        var out: [Data] = []
        lock.lock(); defer { lock.unlock() }
        for p in paths { run("SELECT data FROM media WHERE path=?", [p]) { if let d = Self.blob($0, 0) { out.append(d) } } }
        return Self.parallelDecode(out)
    }

    // MARK: Folders, so that only what changed is read again

    func folders() -> [String: Int64] {
        var r: [String: Int64] = [:]
        run("SELECT path,time FROM dirs", []) { r[String(cString: sqlite3_column_text($0, 0))] = sqlite3_column_int64($0, 1) }
        return r
    }
    func setFolders(_ now: [String: Int64], gone: [String]) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN"); for g in gone { run("DELETE FROM dirs WHERE path=?", [g]) }; for (p, t) in now { run("INSERT OR REPLACE INTO dirs VALUES(?,?)", [p, t]) }; exec("COMMIT")
    }
    /// The same file in another folder: what was seen in it stays, and films can follow.
    func move(_ l: [(old: String, new: String)]) {
        guard !l.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN")
        for (a, b) in l {
            run("INSERT OR IGNORE INTO seen SELECT ?,data,emb,model FROM seen WHERE id=?", [b, a])
            if inherited { run("INSERT OR IGNORE INTO analysis SELECT ?,data,emb FROM analysis WHERE id=?", [b, a]) }
            run("INSERT OR IGNORE INTO out SELECT ? FROM out WHERE id=?", [b, a])
            run("INSERT OR REPLACE INTO moved VALUES(?,?)", [a, b]); run("UPDATE moved SET new=? WHERE new=?", [b, a])
        }
        exec("COMMIT")
    }
    public func moved() -> [String: String] {
        var r: [String: String] = [:]
        run("SELECT old,new FROM moved", []) { r[String(cString: sqlite3_column_text($0, 0))] = String(cString: sqlite3_column_text($0, 1)) }
        return r
    }

    // MARK: Pictures that never go into a film

    public func out() -> Set<String> { var s = Set<String>(); run("SELECT id FROM out", []) { s.insert(String(cString: sqlite3_column_text($0, 0))) }; return s }
    public func setOut(_ ids: [String], _ on: Bool) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN"); for i in ids { run(on ? "INSERT OR IGNORE INTO out VALUES(?)" : "DELETE FROM out WHERE id=?", [i]) }; exec("COMMIT")
    }
    /// They are looked at anew the next time they are needed.
    public func unsee(_ ids: [String]) {
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN"); for i in ids { run("DELETE FROM seen WHERE id=?", [i]) }; exec("COMMIT")
    }
    public func seen(_ id: String) -> (Analysis, [Float])? {
        var r: (Analysis, [Float])?
        run("SELECT data,emb FROM seen WHERE id=? AND model=\(Sight.version)", [id]) { st in
            if let d = Self.blob(st, 0), let a = try? JSONDecoder().decode(Analysis.self, from: d) { r = (a, Self.blob(st, 1)?.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } ?? []) }
        }
        return r
    }
    /// Files without a usable date or header: not asked about again.
    public func unreadable() -> Set<String> {
        var s = Set<String>()
        run("SELECT path FROM unreadable", []) { s.insert(String(cString: sqlite3_column_text($0, 0))) }
        return s
    }
    public func markUnreadable(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN"); for p in paths { run("INSERT OR IGNORE INTO unreadable VALUES(?)", [p]) }; exec("COMMIT")
    }

    func readable(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        exec("BEGIN"); for p in paths { run("DELETE FROM unreadable WHERE path=?", [p]) }; exec("COMMIT")
    }

    /// What an older model has seen. Faces, colours and sounds are still right, only the numbers for its content have to be made again.
    func older(_ id: String) -> Analysis? {
        var r: Analysis?
        func look(_ sql: String) { run(sql, [id]) { if let d = Self.blob($0, 0) { r = try? JSONDecoder().decode(Analysis.self, from: d) } } }
        look("SELECT data FROM seen WHERE id=? AND model<>\(Sight.version) AND length(emb)>0")
        if r == nil, inherited { look("SELECT data FROM analysis WHERE id=? AND length(emb)>0") }
        return r
    }
    public func olderIDs() -> Set<String> {
        var s = Set<String>()
        run("SELECT id FROM seen WHERE model<>\(Sight.version) AND length(emb)>0", []) { s.insert(String(cString: sqlite3_column_text($0, 0))) }
        if inherited { run("SELECT id FROM analysis WHERE length(emb)>0", []) { s.insert(String(cString: sqlite3_column_text($0, 0))) } }
        return s.subtracting(analysedIDs())
    }
    public func analysedIDs() -> Set<String> {
        var s = Set<String>()
        run("SELECT id FROM seen WHERE model=\(Sight.version)", []) { s.insert(String(cString: sqlite3_column_text($0, 0))) }
        return s
    }

    public func analyses(_ ids: Set<String>? = nil) -> [String: (Analysis, [Float])] {
        var keys: [String] = [], blobs: [Data] = [], embs: [[Float]] = []
        run("SELECT id,data,emb FROM seen WHERE model=\(Sight.version)", []) { st in
            let id = String(cString: sqlite3_column_text(st, 0))
            if let ids, !ids.contains(id) { return }
            guard let d = Self.blob(st, 1) else { return }
            keys.append(id); blobs.append(d)
            embs.append(Self.blob(st, 2)?.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } ?? [])
        }
        let dec: [Analysis] = Self.parallelDecode(blobs)
        guard dec.count == keys.count else { return [:] }
        return Dictionary(uniqueKeysWithValues: keys.indices.map { (keys[$0], (dec[$0], embs[$0])) })
    }

    static func parallelDecode<T: Decodable & Sendable>(_ d: [Data]) -> [T] {
        let chunk = 1000, n = (d.count + chunk - 1) / chunk
        var parts = [[T]](repeating: [], count: n)
        let l = NSLock()
        DispatchQueue.concurrentPerform(iterations: n) { c in
            let dec = JSONDecoder()
            let r = d[(c * chunk)..<min(d.count, (c + 1) * chunk)].compactMap { try? dec.decode(T.self, from: $0) }
            l.lock(); parts[c] = r; l.unlock()
        }
        return parts.flatMap { $0 }
    }
}

// MARK: - Importing exiftool output

public enum Importer {
    /// Phones write UTC into their videos; the clock on the wall was most likely the one of this Mac.
    static let zone = TimeZone.current

    nonisolated(unsafe) public internal(set) static var salt = NASConfig.load().salt

    public static func id(_ path: String, _ salt: String = Importer.salt) -> String {
        SHA256.hash(data: Data((salt + path).utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    /// "2026:10:24 10:04:57.76+02:00" → wall-clock seconds
    static func parse(_ s: String?) -> Double? {
        guard let s, s.count >= 19 else { return nil }
        let n = s.prefix(19).split { !$0.isNumber }.compactMap { Int($0) }
        guard n.count == 6, n[0] > 1990, (1...12).contains(n[1]), (1...31).contains(n[2]) else { return nil }
        return wall(n) + (s.dropFirst(19).first == "." ? Double("0" + s.dropFirst(19).prefix { $0 == "." || $0.isNumber }) ?? 0 : 0)
    }
    static func wall(_ n: [Int]) -> Double {
        var t = tm(); t.tm_year = Int32(n[0] - 1900); t.tm_mon = Int32(n[1] - 1); t.tm_mday = Int32(n[2])
        t.tm_hour = Int32(n[3]); t.tm_min = Int32(n[4]); t.tm_sec = Int32(n[5])
        return Double(timegm(&t))
    }
    static let nameDate = try! NSRegularExpression(pattern: #"(20\d\d)[-_]?(\d\d)[-_]?(\d\d)[-_T ]?(\d\d)[-_.]?(\d\d)[-_.]?(\d\d)"#)
    static func fromName(_ name: String) -> Double? {
        guard let m = nameDate.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return nil }
        let n = (1...6).map { Int((name as NSString).substring(with: m.range(at: $0)))! }
        guard (2000...2100).contains(n[0]), (1...12).contains(n[1]), (1...31).contains(n[2]), n[3] < 24, n[4] < 60, n[5] < 60 else { return nil }
        return wall(n)
    }

    static let chatName = try! NSRegularExpression(pattern: #"^(?:IMG|VID)-(20\d\d)(\d\d)(\d\d)-WA(\d+)"#)
    /// WhatsApp takes the time out of pictures and leaves only the day, in the name.
    static func chat(_ path: String) -> (day: Double, n: Int)? {
        let name = (path as NSString).lastPathComponent
        guard name.contains("-WA"), let m = chatName.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return nil }
        let n = (1...4).compactMap { Int((name as NSString).substring(with: m.range(at: $0))) }
        guard n.count == 4, (1...12).contains(n[1]), (1...31).contains(n[2]) else { return nil }
        return (wall([n[0], n[1], n[2], 0, 0, 0]), n[3])
    }

    static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap(Double.init) }

    /// Tolerates a file that is still being written.
    static func rows(_ url: URL) -> [[String: Any]] { (try? Data(contentsOf: url)).map(rows) ?? [] }
    static func rows(_ data: Data) -> [[String: Any]] {
        var d = data
        guard !d.isEmpty else { return [] }
        if let a = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] { return a }
        guard let s = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1), let r = s.range(of: "\n},", options: .backwards) else { return [] }
        d = Data((s[..<r.lowerBound] + "\n}]").utf8)
        return (try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
    }

    public static func item(_ r: [String: Any], proxies: Set<String>, salt: String = Importer.salt) -> MediaItem? {
        guard var path = r["SourceFile"] as? String else { return nil }
        if path.hasPrefix("./") { path.removeFirst(2) }
        let ext = (path as NSString).pathExtension.lowercased(), name = (path as NSString).lastPathComponent
        let video = ["mp4", "mov"].contains(ext)
        let s = { (k: String) in r[k] as? String }
        var date: Double?
        if video {
            date = fromName(name) ?? parse(s("CreationDate")) ?? parse(s("DateTimeOriginal"))
            if date == nil, let utc = parse(s("MediaCreateDate")) ?? parse(s("CreateDate")) {
                // Nikon writes local time, everything else UTC
                let nikon = (s("Model") ?? "").contains("NIKON")
                date = nikon ? utc : utc + Double(zone.secondsFromGMT(for: Date(timeIntervalSince1970: utc)))
            }
        } else {
            date = parse(s("SubSecDateTimeOriginal")) ?? parse(s("DateTimeOriginal")) ?? fromName(name) ?? parse(s("CreateDate"))
        }
        if date == nil, let c = chat(name) {
            // the file was written when the message came, if nobody copied it later; otherwise the middle of the day, in the order of the numbers
            let t = parse(s("FileModifyDate")).flatMap { $0 >= c.day && $0 < c.day + 86400 ? $0 : nil }
            date = t ?? c.day + 43200 + Double(c.n % 2000) * 10
        }
        guard let date else { return nil }
        var w = Int(num(r["ImageWidth"]) ?? 0), h = Int(num(r["ImageHeight"]) ?? 0)
        let ori = Int(num(r["Orientation"]) ?? 1), rot = Int(num(r["Rotation"]) ?? 0)
        if (5...8).contains(ori) || (video && (rot == 90 || rot == 270)) { swap(&w, &h) }
        var m = MediaItem(id: id(path, salt), path: path, kind: video ? .video : .photo, date: date, width: w, height: h)
        m.orientation = video ? rot : ori   // EXIF tag for stills, clockwise degrees for video
        m.duration = num(r["Duration"]) ?? 0
        m.fps = num(r["VideoFrameRate"]) ?? 0
        if let la = num(r["GPSLatitude"]), let lo = num(r["GPSLongitude"]), abs(la) + abs(lo) > 0.01 { m.lat = la; m.lon = lo }
        m.camera = s("Model") ?? (name.hasPrefix("DJI_") ? "DJI" : "")
        if m.camera.isEmpty, chat(name) != nil { m.camera = "WhatsApp" }
        m.lens = s("LensModel") ?? ""
        let tf = Int(num(r["TransferCharacteristics"]) ?? 1)
        m.hdr = tf == 18 || tf == 16
        m.bigOffset = num(r["JpgFromRawStart"]).map { Int($0) }; m.bigLength = num(r["JpgFromRawLength"]).map { Int($0) }
        m.midOffset = num(r["OtherImageStart"]).map { Int($0) }; m.midLength = num(r["OtherImageLength"]).map { Int($0) }
        if video {
            let p = (path as NSString).deletingPathExtension + ".LRF"
            if proxies.contains(p) { m.proxy = p }
        }
        return m
    }

    public static func importFiles(_ urls: [URL], proxies: Set<String>, into cat: Catalog) -> Int {
        var n = 0
        for u in urls {
            let items = rows(u).compactMap { item($0, proxies: proxies) }
            cat.put(items); n += items.count
        }
        return n
    }

    /// The same shot often lives in several folders. Keep one: largest, then the shortest path.
    public static func dedupe(_ items: [MediaItem]) -> [MediaItem] {
        var best: [String: MediaItem] = [:], order: [String] = []
        for i in items {
            let stem = ((i.name as NSString).deletingPathExtension).replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression).lowercased()
            let digits = String(stem.filter(\.isNumber).suffix(4))
            // phone copies of camera shots keep the capture time but get renamed
            let key = "\(i.kind.rawValue)|\(i.camera.contains("NIKON") ? "nikon" + digits : stem)|\(Int(i.date))"
            if let b = best[key] {
                if (i.width * i.height, -i.path.count) > (b.width * b.height, -b.path.count) { best[key] = i }
            } else { best[key] = i; order.append(key) }
        }
        return order.map { best[$0]! }
    }
}
