import Foundation

/// Where the photos are. Written by the setup, kept in Application Support.
public struct NASConfig: Codable, Sendable, Equatable {
    /// Address, port and user of a NAS that is reached through SSH. No host: the photos are in a folder this Mac can open.
    public var host = ""
    public var port = 22
    public var user = ""
    public var root = ""
    /// Remounted read-only inside the session, so nothing in it can be changed.
    public var guardPath = ""
    /// Language of the titles in new films.
    public var language: FilmLanguage?
    /// Every place that was ever chosen, with the catalogue that belongs to it. Going back to one finds everything as it was.
    public var catalogues: [String: String]?
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        host = c.or(.host, ""); port = c.or(.port, 22); user = c.or(.user, ""); root = c.or(.root, ""); guardPath = c.or(.guardPath, ""); language = c.or(.language, nil); catalogues = c.or(.catalogues, nil)
    }
    public var remote: Bool { !host.isEmpty }
    /// For sentences like "Look for new files …".
    public var place: String { remote ? "on the NAS" : "in your folder" }

    static var file: URL { Catalog.support.appendingPathComponent("nas.json") }
    /// Nil until someone has gone through the setup.
    public static func saved() -> NASConfig? {
        guard let d = try? Data(contentsOf: file), let c = try? JSONDecoder().decode(NASConfig.self, from: d), !c.root.isEmpty else { return nil }
        return c
    }
    public static func load() -> NASConfig { saved() ?? NASConfig() }
    private var source: String { "\(host)|\(root)" }
    private static let first = "catalog.sqlite"
    /// The catalogue for these photos. The very first one has no list yet.
    var catalogue: String { catalogues.map { $0[source] ?? Self.first } ?? Self.first }
    /// Files of a second place get other names in the cache, even if they have the same path.
    var salt: String { catalogue == Self.first ? "" : catalogue }
    public mutating func save() throws {
        var l = catalogues ?? [:]
        // what was looked at so far belongs to the place chosen until now
        if l.isEmpty, let old = Self.saved() { l[old.source] = old.catalogue }
        if l[source] == nil { l[source] = l.isEmpty ? Self.first : "catalog-\(l.count + 1).sqlite" }
        catalogues = l; Importer.salt = salt
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        try e.encode(self).write(to: Self.file, options: .atomic)
    }
}

/// Reads from the NAS. There is no write path: the session runs in a private mount namespace where the
/// kernel presents your home folder as read-only, and the helper refuses to start if that remount fails.
public final class NASConnection: @unchecked Sendable {
    // Two operations only: read a byte range, and run ffmpeg/exiftool/find with output on stdout.
    static let helper = #"""
import sys, json, struct, subprocess, os
root = sys.argv[1]
probe = os.statvfs(root)
if not (probe.f_flag & os.ST_RDONLY):
    sys.stderr.write("KLATKA: folder is not read-only, refusing to run\n"); sys.exit(98)
os.chdir(root)
o = sys.stdout.buffer
def send(tag, b):
    o.write(struct.pack(">BQ", tag, len(b))); o.write(b); o.flush()
send(0, b"ready")
for line in sys.stdin:
    try:
        q = json.loads(line)
        if q["op"] == "read":
            with open(q["path"], "rb") as f:
                f.seek(q.get("off") or 0)
                n = q.get("len")
                send(0, f.read(n) if n else f.read())
        elif q["op"] == "run" and q["argv"][0] in ("ffmpeg", "exiftool", "find"):
            p = subprocess.run(q["argv"], input=(q.get("stdin") or "").encode(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
            if p.returncode != 0 and not p.stdout: send(1, p.stderr[-2000:] or b"failed")
            else: send(0, p.stdout)
        else: send(1, b"unknown operation")
    except Exception as e:
        send(1, str(e).encode())
"""#

    private let proc = Process()
    private let input = Pipe(), output = Pipe()
    private var out: FileHandle { output.fileHandleForReading }
    /// Set when the photos are in a folder of this Mac, or on a share that is connected in the Finder.
    private let folder: URL?

    static func real(_ path: String) -> URL? { guard let r = realpath(path, nil) else { return nil }; defer { free(r) }; return URL(fileURLWithPath: String(cString: r)) }
    static func exists(_ u: URL) -> Bool { var dir: ObjCBool = false; return FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) && dir.boolValue }

    /// A NAS may announce IPv6 addresses it doesn't answer on. With a ConnectTimeout, ssh waits for the whole of it on each of them
    /// before it tries the next, so every connection would start seconds late. If there is an IPv4 address, that one is used.
    private static func family(_ host: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        if let f = families[host] { return f }
        var hint = addrinfo(), r: UnsafeMutablePointer<addrinfo>?; hint.ai_family = AF_INET; hint.ai_socktype = SOCK_STREAM
        let found = getaddrinfo(host, nil, &hint, &r) == 0; if let r { freeaddrinfo(r) }
        if found { families[host] = ["-4"] }
        return found ? ["-4"] : []
    }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var families: [String: [String]] = [:]

    static func ssh(_ c: NASConfig) -> [String] {
        family(c.host) + ["-o", "BatchMode=yes", "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=15", "-o", "StrictHostKeyChecking=accept-new", "-p", String(c.port), "-l", c.user, c.host]
    }

    public init(_ c: NASConfig = .load()) throws {
        guard !c.root.isEmpty else { throw KlatkaError("Klatka doesn't know yet where your photos are. Open the setup.") }
        guard c.remote else {
            // the real path: rules about folders don't follow links
            guard let u = Self.real(c.root), Self.exists(u) else { throw KlatkaError("The photo folder \(c.root) is not there. Is the NAS connected in the Finder?") }
            folder = u; return
        }
        folder = nil
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let g = q(c.guardPath.isEmpty ? c.root : c.guardPath)
        let inner = "mount --bind \(g) \(g) && mount -o remount,bind,ro \(g) && exec python3 -I -u -c \(q(Self.helper)) \(q(c.root))"
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        proc.arguments = Self.ssh(c) + ["unshare --user --map-root-user --mount sh -c \(q(inner))"]
        proc.standardInput = input; proc.standardOutput = output
        try proc.run()
        guard let hello = try? reply(), hello == Data("ready".utf8) else {
            throw KlatkaError("Cannot reach the NAS at \(c.host), or it could not be opened read-only.")
        }
    }
    deinit { try? input.fileHandleForWriting.close(); if proc.isRunning { proc.terminate() } }

    private func exactly(_ n: Int) throws -> Data {
        var d = Data(capacity: n)
        while d.count < n {
            guard let c = try out.read(upToCount: min(1 << 20, n - d.count)), !c.isEmpty else { throw KlatkaError("The NAS closed the connection") }
            d.append(c)
        }
        return d
    }
    private func reply() throws -> Data {
        let h = [UInt8](try exactly(9))
        let n = h[1...8].reduce(0) { $0 << 8 | Int($1) }
        let body = try exactly(n)
        if h[0] != 0 { throw KlatkaError("NAS: " + (String(data: body, encoding: .utf8) ?? "error")) }
        return body
    }
    private func request(_ o: [String: Any]) throws -> Data {
        var d = try JSONSerialization.data(withJSONObject: o); d.append(10)
        try input.fileHandleForWriting.write(contentsOf: d)
        return try reply()
    }
    public func read(_ path: String, offset: Int? = nil, length: Int? = nil) throws -> Data {
        if let folder {
            guard let f = try? FileHandle(forReadingFrom: folder.appendingPathComponent(path)) else { throw Self.exists(folder) ? KlatkaError("NAS: \(path) can't be read") : KlatkaError("The photo folder is gone. Is the NAS still connected in the Finder?") }
            defer { try? f.close() }
            try f.seek(toOffset: UInt64(offset ?? 0)); return try (length.map { try f.read(upToCount: $0) } ?? f.readToEnd()) ?? Data()
        }
        var o: [String: Any] = ["op": "read", "path": path]
        if let offset { o["off"] = offset }
        if let length { o["len"] = length }
        return try request(o)
    }
    public func run(_ argv: [String], stdin: String = "") throws -> Data { if let folder { return try here(argv, stdin, folder) }; return try request(["op": "run", "argv": argv, "stdin": stdin]) }
}

extension NASConnection {
    static let wanted: Set<String> = ["nef", "arw", "dng", "cr2", "jpg", "jpeg", "heic", "mp4", "mov", "lrf"]
    /// All photos and videos below the folder, as paths relative to it. Thumbnails and the bin are left out.
    func files() throws -> [String] {
        guard let folder else {
            var a = ["find", ".", "-type", "d", "(", "-name", "@eaDir", "-o", "-name", "#recycle", ")", "-prune", "-o", "-type", "f", "("]
            for (i, e) in ["nef", "arw", "dng", "cr2", "jp*g", "heic", "mp4", "mov", "lrf"].enumerated() { a += (i > 0 ? ["-o"] : []) + ["-iname", "*." + e] }
            return String(decoding: try run(a + [")", "-printf", "%P\\n"]), as: UTF8.self).split(separator: "\n").map(String.init)
        }
        guard Self.exists(folder), let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { throw KlatkaError("The photo folder is not there. Is the NAS connected in the Finder?") }
        let n = folder.path.count + (folder.path.hasSuffix("/") ? 0 : 1); var r: [String] = []
        for case let u as URL in e {
            if u.lastPathComponent == "@eaDir" || u.lastPathComponent == "#recycle" { e.skipDescendants(); continue }
            if Self.wanted.contains(u.pathExtension.lowercased()), (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { r.append(String(u.path.dropFirst(n))) }
        }
        return r
    }

    static func rule(_ u: URL) -> String { "(version 1)(allow default)(deny file-write* (subpath \"" + u.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"))" }
    /// The same tools on this Mac. macOS itself forbids them to write anything into the photo folder.
    private func here(_ argv: [String], _ stdin: String, _ root: URL) throws -> Data {
        guard ["ffmpeg", "exiftool"].contains(argv[0]) else { throw KlatkaError("NAS: unknown operation") }
        var a = argv
        // the Mac's media engine instead of a software encoder
        if let i = a.firstIndex(of: "libx264") { a[i] = "h264_videotoolbox"; for k in ["-preset", "-crf"] { if let j = a.firstIndex(of: k) { a.removeSubrange(j...j + 1) } }; a.insert(contentsOf: ["-b:v", "2500k"], at: i + 1) }
        guard let tool = Shell.find(a[0]) else { throw KlatkaError("\(a[0]) is missing on this Mac") }
        a.removeFirst()
        let p = Process(), i = Pipe(), o = Pipe(), e = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec"); p.currentDirectoryURL = root
        p.arguments = ["-p", Self.rule(root), tool] + a
        p.standardInput = i; p.standardOutput = o; p.standardError = e
        try p.run()
        DispatchQueue.global().async { try? i.fileHandleForWriting.write(contentsOf: Data(stdin.utf8)); try? i.fileHandleForWriting.close() }
        final class Box: @unchecked Sendable { var d = Data() }
        let said = Box(), g = DispatchGroup(); g.enter()
        DispatchQueue.global().async { said.d = e.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        let d = o.fileHandleForReading.readDataToEndOfFile(); g.wait(); p.waitUntilExit()
        if d.isEmpty, !Self.exists(root) { throw KlatkaError("The photo folder is gone. Is the NAS still connected in the Finder?") }
        if p.terminationStatus != 0, d.isEmpty { throw KlatkaError("NAS: " + (String(data: said.d.suffix(600), encoding: .utf8) ?? "failed")) }
        return d
    }
}

/// A few connections, handed out to whoever needs one.
public final class NASPool: @unchecked Sendable {
    private var idle: [NASConnection] = []
    private let lock = NSLock(), sem: DispatchSemaphore
    public init(size: Int = 4) { sem = DispatchSemaphore(value: size) }
    public static let shared = NASPool(size: 5)
    /// Another NAS or folder was chosen.
    public func forget() { lock.lock(); idle = []; lock.unlock() }

    public func with<T>(_ body: (NASConnection) throws -> T) throws -> T {
        sem.wait(); defer { sem.signal() }
        lock.lock(); var c = idle.popLast(); lock.unlock()
        do {
            if c == nil { c = try NASConnection() }
            let r = try body(c!)
            lock.lock(); idle.append(c!); lock.unlock()
            return r
        } catch let e as KlatkaError where e.description.hasPrefix("NAS:") {
            lock.lock(); idle.append(c!); lock.unlock()
            throw e
        }
    }
}

// MARK: - Getting pixels to the Mac

public enum Fetch {
    static func cached(_ dir: String, _ name: String, _ make: () throws -> Data) throws -> URL {
        let u = Catalog.cache.appendingPathComponent(dir).appendingPathComponent(name)
        // an empty file is what an interrupted connection leaves behind: get it again
        if let s = (try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int, s > 0 { return u }
        let d = try make()
        guard d.count > 64 else { throw KlatkaError("Nothing arrived for \(name)") }
        try d.write(to: u, options: .atomic)
        return u
    }

    /// ~1600 px picture for looking at and analysing.
    public static func mid(_ m: MediaItem, pool: NASPool = .shared) throws -> URL {
        if m.isLocal && !m.isRaw { return URL(fileURLWithPath: m.path) }
        return try cached("mid", m.id + ".jpg") {
            try pool.with { c in
                if let o = m.midOffset, let l = m.midLength, l > 1000 { return try c.read(m.path, offset: o, length: l) }
                if let o = m.bigOffset, let l = m.bigLength, l > 1000 { return try ImageIOHelper.shrink(c.read(m.path, offset: o, length: l), to: 1800, orientation: 1) }
                return try ImageIOHelper.shrink(c.read(m.path), to: 1800, orientation: nil)
            }
        }
    }

    /// Full-resolution picture for the final render.
    public static func big(_ m: MediaItem, pool: NASPool = .shared) throws -> URL {
        if m.isLocal && !m.isRaw { return URL(fileURLWithPath: m.path) }
        return try cached("big", m.id + "." + (m.isRaw ? "jpg" : (m.path as NSString).pathExtension.lowercased())) {
            try pool.with { c in
                if let o = m.bigOffset, let l = m.bigLength, l > 1000 { return try c.read(m.path, offset: o, length: l) }
                return try c.read(m.path)
            }
        }
    }

    /// Small, quick-to-decode copy of a whole video, made on the NAS and streamed here.
    public static func skim(_ m: MediaItem, pool: NASPool = .shared) throws -> URL {
        try cached("skim", m.id + ".mp4") {
            let frag = ["-movflags", "frag_keyframe+empty_moov+default_base_moof", "-f", "mp4", "pipe:1"]
            let audio = ["-c:a", "aac", "-ac", "1", "-ar", "22050", "-b:a", "64k"]
            let enc = ["-c:v", "libx264", "-preset", "ultrafast", "-crf", "27", "-pix_fmt", "yuv420p"]
            var a = ["ffmpeg", "-v", "fatal", "-nostdin"]
            if let p = m.proxy {
                // DJI already recorded a small twin: stream it over and let the Mac's media engine do the work
                // its own name each time: two programs making the same copy would write into one file
                let base = Catalog.cache.appendingPathComponent("skim/\(m.id).\(UUID().uuidString.prefix(6))")
                let lrf = base.appendingPathExtension("lrf.mp4"), out = base.appendingPathExtension("tmp.mp4")
                defer { for u in [lrf, out] { try? FileManager.default.removeItem(at: u) } }
                try pool.with { try $0.read(p) }.write(to: lrf)
                try Shell.run("ffmpeg", ["-v", "error", "-y", "-hwaccel", "videotoolbox", "-i", lrf.path, "-map", "0:v:0", "-map", "0:a:0?", "-vf", "fps=6,scale=640:-2",
                                         "-c:v", "h264_videotoolbox", "-b:v", "900k", "-g", "6"] + audio + ["-movflags", "+faststart", out.path])
                return try Data(contentsOf: out)
            } else {
                // skip everything but keyframes in the container already, so the disk never reads the rest
                a += ["-threads", "4", "-discard:v", "nokey", "-skip_frame", "nokey", "-i", m.path, "-map", "0:v:0", "-map", "0:a:0?", "-vf", m.portrait ? "scale=-2:640:flags=fast_bilinear" : "scale=640:-2:flags=fast_bilinear", "-fps_mode", "passthrough", "-g", "1"]
            }
            return try pool.with { try $0.run(a + enc + audio + frag) }
        }
    }

    /// The seconds of the original that the film needs, copied without re-encoding.
    public static func clip(_ m: MediaItem, from: Double, duration: Double, pool: NASPool = .shared) throws -> (url: URL, start: Double) {
        if m.isLocal { return (URL(fileURLWithPath: m.path), 0) }
        // whole seconds, so nearby requests share a file
        let a = max(0, (from - 0.6).rounded(.down)), b = min(m.duration, (from + duration + 0.6).rounded(.up))
        let name = "\(m.id)_\(Int(a))_\(Int(b.rounded(.up)))"
        let out = Catalog.cache.appendingPathComponent("clips/\(name).mp4"), side = Catalog.cache.appendingPathComponent("clips/\(name).start")
        if FileManager.default.fileExists(atPath: out.path), let s = try? String(contentsOf: side, encoding: .utf8), let v = Double(s) { return (out, v) }
        let raw = try pool.with { c in
            try c.run(["ffmpeg", "-v", "error", "-nostdin", "-ss", String(a), "-t", String(b - a), "-i", m.path, "-map", "0:v:0", "-map", "0:a:0?",
                       "-c:v", "copy", "-c:a", "aac", "-b:a", "256k", "-copyts", "-start_at_zero", "-avoid_negative_ts", "disabled", "-f", "matroska", "pipe:1"])
        }
        guard raw.count > 50_000 else { throw KlatkaError("Empty clip from \(m.path) at \(a) s") }
        let tmp = Catalog.cache.appendingPathComponent("clips/\(name).\(UUID().uuidString.prefix(6)).tmp.mkv")
        try raw.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        // where the copied piece really begins (it snaps back to a keyframe)
        let probe = try Shell.run("ffprobe", ["-v", "error", "-select_streams", "v:0", "-show_entries", "packet=pts_time", "-read_intervals", "%+#1", "-of", "csv=p=0", tmp.path])
        let start = Double(probe.split(whereSeparator: { $0 == "\n" || $0 == "," }).first ?? "") ?? a
        _ = try Shell.run("ffmpeg", ["-v", "error", "-y", "-i", tmp.path, "-map", "0", "-c", "copy", "-tag:v", m.name.lowercased().hasSuffix("mp4") || m.name.lowercased().hasSuffix("mov") ? "hvc1" : "hvc1", "-movflags", "+faststart", out.path], fallback:
            ["-v", "error", "-y", "-i", tmp.path, "-map", "0", "-c", "copy", "-movflags", "+faststart", out.path])
        try String(start).write(to: side, atomically: true, encoding: .utf8)
        return (out, start)
    }
}

/// What comes along inside Klatka.app, for the app itself and for the `klatka` command next to it.
enum Bundled {
    private static let bin = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath().deletingLastPathComponent()
    /// Contents/Helpers, when this runs from the finished app.
    static let programs: URL? = { let u = bin.deletingLastPathComponent().appendingPathComponent("Helpers"); return NASConnection.exists(u) ? u : nil }()
    static func file(_ name: String) -> URL? {
        var l = (ProcessInfo.processInfo.environment["KLATKA_RESOURCES"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }, u = bin
        // Contents/Resources of the app, or the folders of the project it was built in
        for _ in 0..<5 { u.deleteLastPathComponent(); l += [u.appendingPathComponent("Resources"), u.appendingPathComponent("Tools")] }
        return l.map { $0.appendingPathComponent(name) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}

public enum Shell {
    /// The tools that came with the app first, then whatever is installed.
    static let paths: [String] = {
        ([Bundled.programs, Bundled.file("exiftool")].compactMap { $0.map { $0.path + "/" } }) + ["/opt/homebrew/bin/", "/usr/local/bin/", "/usr/bin/"]
    }()
    public static func find(_ tool: String) -> String? {
        paths.map { $0 + tool }.first { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: $0, isDirectory: &d) && !d.boolValue && FileManager.default.isExecutableFile(atPath: $0) }
    }
    @discardableResult public static func run(_ tool: String, _ args: [String], fallback: [String]? = nil) throws -> String {
        guard let bin = find(tool) else { throw KlatkaError("\(tool) is missing on this Mac (brew install ffmpeg)") }
        let p = Process(), o = Pipe(), e = Pipe()
        p.executableURL = URL(fileURLWithPath: bin); p.arguments = args
        p.standardOutput = o; p.standardError = e; p.standardInput = FileHandle.nullDevice
        try p.run()
        let d = o.fileHandleForReading.readDataToEndOfFile(), err = e.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            if let fallback { return try run(tool, fallback) }
            throw KlatkaError("\(tool): " + (String(data: err.suffix(600), encoding: .utf8) ?? "failed"))
        }
        return String(data: d, encoding: .utf8) ?? ""
    }
}
