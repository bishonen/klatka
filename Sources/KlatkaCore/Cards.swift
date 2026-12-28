import Foundation

/// Memory cards and folders that are used once. What is on them now is all there is: nothing from last time stays on the list,
/// and a film keeps its copies, because the originals may be gone tomorrow.
public enum Cards {
    /// Whatever is plugged in and has the folder that cameras make.
    public static func mounted() -> [URL] {
        (FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeIsLocalKey], options: [.skipHiddenVolumes]) ?? []).filter { v in
            var d: ObjCBool = false
            return v.path.hasPrefix("/Volumes/") && (try? v.resourceValues(forKeys: [.volumeIsLocalKey]))?.volumeIsLocal != false
                && FileManager.default.fileExists(atPath: v.appendingPathComponent("DCIM").path, isDirectory: &d) && d.boolValue
        }.sorted { $0.path < $1.path }
    }
    public static func name(_ v: URL) -> String { v.lastPathComponent.trimmingCharacters(in: .whitespaces) }
    /// The place for a card: one that is known already if it shows all of it, otherwise a new one.
    public static func place(_ volume: URL, in l: [Place]) -> Place {
        let dcim = volume.appendingPathComponent("DCIM").path, subs = ((try? FileManager.default.contentsOfDirectory(atPath: dcim)) ?? []).filter { !$0.hasPrefix(".") }
        if let p = l.first(where: { $0.host.isEmpty && $0.root == dcim }) ?? l.first(where: { p in p.host.isEmpty && subs.count == 1 && p.root == dcim + "/" + subs[0] }) { return p }
        var p = Place(); p.root = dcim; return p
    }

    /// Size and time of a file. A camera that starts counting again gives a new picture an old name.
    static func stamp(_ s: stat) -> String { "\(s.st_size)-\(s.st_mtimespec.tv_sec)" }
    /// Cards keep local time, so a journey shifts the times of all files by whole quarters of an hour.
    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let x = a.split(separator: "-").compactMap { Int($0) }, y = b.split(separator: "-").compactMap { Int($0) }
        guard x.count == 2, y.count == 2, x[0] == y[0] else { return false }
        let d = abs(x[1] - y[1]), r = d % 900; return d <= 50400 && (r <= 2 || r >= 898)
    }
    /// Before something is read: is this still the file that was chosen?
    static func check(_ m: MediaItem, _ p: Place) throws {
        guard p.card else { return }
        guard p.there else { throw KlatkaError("\(m.name) is on “\(p.title)”, which isn't connected.") }
        var s = stat(); let gone = KlatkaError("\(m.name) is no longer on “\(p.title)”.")
        guard lstat(p.root + "/" + m.path, &s) == 0 else { throw gone }
        if let t = m.stamp, !same(t, stamp(s)) { throw gone }
    }

    /// Pictures that films took from cards. Their copies are the only ones that are sure to exist, so they are never tidied away.
    public static func kept() -> Set<String> {
        let l = NASConfig.load().places; guard l.contains(where: \.card) else { return [] }
        var r = Set<String>()
        for u in (try? FileManager.default.contentsOfDirectory(at: Catalog.support.appendingPathComponent("Films"), includingPropertiesForKeys: nil)) ?? [] {
            guard let p = try? Project.load(u) else { continue }
            for s in p.shots { for c in s.cells + s.tiles { for m in [c.item] + c.burst where !r.contains(m.id) && Place.of(m, in: l)?.card == true { r.insert(m.id) } } }
        }
        return r
    }
    /// Pictures of which there is a full copy on this Mac.
    public static func here() -> Set<String> {
        var r = Set<String>()
        for d in ["big", "clips"] { for n in (try? FileManager.default.contentsOfDirectory(atPath: Catalog.cache.appendingPathComponent(d).path)) ?? [] { r.insert(Storage.id(n)) } }
        return r
    }
}

extension Place {
    /// Only what is on it now counts, and nothing is expected to come back.
    public var card: Bool { host.isEmpty && (once || Self.camera(root)) }
    static func camera(_ root: String) -> Bool { root.hasPrefix("/Volumes/") && root.uppercased().split(separator: "/").dropFirst(2).first == "DCIM" }
    /// The card or folder can be opened right now. A NAS is asked when something is needed from it.
    public var there: Bool { !host.isEmpty || NASConnection.exists(URL(fileURLWithPath: root)) }
    /// The disk it is on, if it is one that can be taken out.
    public var volume: URL? { let p = root.split(separator: "/").map(String.init); return host.isEmpty && p.count > 1 && p[0] == "Volumes" ? URL(fileURLWithPath: "/Volumes/" + p[1]) : nil }
}
