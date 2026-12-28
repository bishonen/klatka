import Foundation

/// Finds out what is in the photo folder: names, dates, places, sizes. Reads only headers, writes only to the catalogue on this Mac.
/// Only folders in which something changed are listed again, so asking for new files takes about as long as connecting.
public enum Indexer {
    public struct Result: Sendable {
        public var added = 0, gone = 0, moved = 0, unreadable = 0, total = 0
        /// So many files are missing at once that the disk is probably not there. Nothing was taken out of the catalogue.
        public var missing = 0
        /// Folders that had to be listed.
        public var listed = 0
        public var fresh: [String] = []
        public var changed: Bool { added + gone + moved > 0 }
    }

    static let photo = ["-SubSecDateTimeOriginal", "-DateTimeOriginal", "-CreateDate", "-FileModifyDate", "-Model", "-LensModel", "-Orientation", "-ImageWidth", "-ImageHeight", "-GPSLatitude", "-GPSLongitude",
                        "-JpgFromRawStart", "-JpgFromRawLength", "-OtherImageStart", "-OtherImageLength"]
    static let video = ["-CreationDate", "-CreateDate", "-MediaCreateDate", "-DateTimeOriginal", "-FileModifyDate", "-Model", "-Duration", "-VideoFrameRate", "-Rotation", "-ImageWidth", "-ImageHeight", "-GPSLatitude", "-GPSLongitude", "-TransferCharacteristics"]
    static let photoExt: Set<String> = ["nef", "arw", "dng", "cr2", "jpg", "jpeg", "heic"], videoExt: Set<String> = ["mp4", "mov"]

    /// - Parameters:
    ///   - limit: only look at this many new files (for testing).
    ///   - all: list every folder, even those that look unchanged.
    ///   - trust: someone says that missing files are really gone, however many there are.
    public static func run(_ cat: Catalog, pool given: NASPool? = nil, limit: Int? = nil, all: Bool = false, trust: Bool = false, progress: @escaping (Int, Int) -> Void, cancelled: @escaping () -> Bool = { false }) throws -> Result {
        let conf = NASConfig.load(), place = conf.places.first { $0.catalogue == cat.name }, pool = given ?? .of(place.map(conf.at) ?? conf)
        // a card is always read as a whole: it is small, and the times of its folders don't change when files come and go
        let card = place?.card == true, before = all || card ? [:] : cat.folders()
        let (new, lost) = try pool.with { try $0.changed(since: before) }
        var r = Result(); r.listed = new.count
        NASConfig.note(cat.name) { $0.checked = Date().timeIntervalSince1970 }
        let known = cat.paths(); r.total = known.count
        if card, new.isEmpty { throw KlatkaError("“\(place!.title)” can't be read. macOS may be blocking it: System Settings, Privacy & Security, Files and Folders, Klatka.") }
        if new.isEmpty, lost.isEmpty { return r }

        var here = Set<String>(), proxies = Set<String>()
        for l in new.values { for p in l.files { if p.lowercased().hasSuffix(".lrf") { proxies.insert(p) } else { here.insert(p) } } }
        guard !(known.isEmpty && here.isEmpty) else { throw KlatkaError("There are no photos or videos in this folder.") }
        // files that were moved or deleted leave the catalogue (and only the catalogue)
        func folder(_ p: String) -> String { (p as NSString).deletingLastPathComponent }
        let touched = Set(new.keys).union(lost)
        var gone = known.filter { !$0.hasPrefix("/") && (before.isEmpty || touched.contains(folder($0))) && !here.contains($0) }
        // a fifth of the library missing at once means a disk isn't mounted, not that someone tidied up
        if !card, !trust, gone.count >= max(500, known.count / 5) { r.missing = gone.count; gone = [] }
        let was = cat.items(at: Array(gone))
        // another file with the same name is another picture
        var stamps: [String: String] = [:], had: [String: MediaItem] = [:], other = Set<String>()
        if card {
            for l in new.values { stamps.merge(l.stamps) { $1 } }
            for m in cat.items() where here.contains(m.path) { had[m.path] = m; if let s = stamps[m.path], !(m.stamp.map { Cards.same($0, s) } ?? false) { other.insert(m.path) } }
        }
        // pictures from chats were once put aside because they have no time; the day in their name is enough
        let skip = cat.unreadable().filter { Importer.chat($0) == nil }
        var fresh = here.filter { (!known.contains($0) || other.contains($0)) && !skip.contains($0) }.sorted()
        if let limit { fresh = Array(fresh.prefix(limit)) }

        func ext(_ p: String) -> String { (p as NSString).pathExtension.lowercased() }
        func key(_ m: MediaItem) -> String { "\(m.name)|\(Int(m.date))|\(m.width)|\(m.height)|\(Int(m.duration))" }
        var jobs: [([String], Bool)] = []
        let ph = fresh.filter { photoExt.contains(ext($0)) }, vi = fresh.filter { videoExt.contains(ext($0)) }
        for i in stride(from: 0, to: ph.count, by: 250) { jobs.append((Array(ph[i..<min(ph.count, i + 250)]), false)) }
        for i in stride(from: 0, to: vi.count, by: 40) { jobs.append((Array(vi[i..<min(vi.count, i + 40)]), true)) }
        let lock = NSLock(), total = ph.count + vi.count
        var done = 0, failure: Error?, came: [MediaItem] = [], replaced: [String] = []
        let q = OperationQueue(); q.maxConcurrentOperationCount = 5
        for (batch, isVideo) in jobs { q.addOperation {
            if cancelled() { return }
            lock.lock(); let stop = failure != nil; lock.unlock(); if stop { return }
            do {
                let args = ["exiftool", "-@", "-", "-q", "-n", "-json"] + (isVideo ? ["-api", "LargeFileSupport=1"] + video : ["-fast2"] + photo)
                let d = try pool.with { try $0.run(args, stdin: batch.joined(separator: "\n") + "\n") }
                var items = Importer.rows(d).compactMap { Importer.item($0, proxies: proxies, salt: cat.salt) }, same = 0, old: [String] = []
                if card { for i in items.indices {
                    let m = items[i]; items[i].stamp = stamps[m.path]
                    // read before stamps were kept, and still the same picture: films know it by this id
                    if let h = had[m.path], h.stamp == nil, key(h) == key(m) { items[i].id = h.id; same += 1; continue }
                    if let s = stamps[m.path] { items[i].id = Importer.id(m.path + "|" + s, cat.salt) }
                    if let h = had[m.path], h.id != items[i].id { old.append(h.id) }
                } }
                cat.put(items); cat.drop(old)
                let ok = Set(items.map(\.path)), bad = batch.filter { !ok.contains($0) }
                cat.markUnreadable(bad); cat.readable(items.filter(\.fromChat).map(\.path))
                lock.lock(); r.added += items.count - same; replaced += old; r.unreadable += bad.count; done += batch.count; came += items; let n = done; lock.unlock()
                progress(n, total)
            } catch { lock.lock(); failure = error; lock.unlock() }
        } }
        q.waitUntilAllOperationsAreFinished()
        if let failure { throw failure }
        // the same picture in another folder: it doesn't have to be looked at again
        let old = Dictionary(grouping: was, by: key); var pairs: [(old: String, new: String)] = []
        for m in came { if let o = old[key(m)], o.count == 1 { pairs.append((o[0].id, m.id)) } }
        cat.move(pairs); cat.forget(Array(gone))
        r.moved = pairs.count; r.added -= pairs.count; r.gone = gone.count - pairs.count; r.total = known.count - gone.count + came.count; r.fresh = came.map(\.id)
        if card { r.gone += replaced.count; r.total = cat.paths().count }
        // remembered only when everything in them is known; otherwise they are read again next time
        if !cancelled(), limit == nil, r.missing == 0 { cat.setFolders(new.mapValues(\.time), gone: lost) }
        return r
    }
}
