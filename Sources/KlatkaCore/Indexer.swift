import Foundation

/// Finds out what is on the NAS: names, dates, places, sizes. Reads only headers, writes only to the catalogue on this Mac.
public enum Indexer {
    public struct Result: Sendable { public var added = 0, gone = 0, unreadable = 0, total = 0 }

    static let photo = ["-SubSecDateTimeOriginal", "-DateTimeOriginal", "-CreateDate", "-Model", "-LensModel", "-Orientation", "-ImageWidth", "-ImageHeight", "-GPSLatitude", "-GPSLongitude",
                        "-JpgFromRawStart", "-JpgFromRawLength", "-OtherImageStart", "-OtherImageLength"]
    static let video = ["-CreationDate", "-CreateDate", "-MediaCreateDate", "-DateTimeOriginal", "-Model", "-Duration", "-VideoFrameRate", "-Rotation", "-ImageWidth", "-ImageHeight", "-GPSLatitude", "-GPSLongitude", "-TransferCharacteristics"]
    static let photoExt: Set<String> = ["nef", "arw", "dng", "cr2", "jpg", "jpeg", "heic"], videoExt: Set<String> = ["mp4", "mov"]

    /// - Parameter limit: only look at this many new files (for testing).
    public static func run(_ cat: Catalog, pool: NASPool = .shared, limit: Int? = nil, progress: @escaping (Int, Int) -> Void, cancelled: @escaping () -> Bool = { false }) throws -> Result {
        var paths: [String] = [], proxies = Set<String>()
        for p in try pool.with({ try $0.files() }) { if p.hasSuffix(".LRF") { proxies.insert(p) } else { paths.append(p) } }
        var r = Result(); r.total = paths.count
        guard !paths.isEmpty else { throw KlatkaError("There are no photos or videos in this folder.") }
        let known = cat.paths(), here = Set(paths)
        // files that were moved or deleted on the NAS leave the catalogue (and only the catalogue)
        let gone = known.filter { !$0.hasPrefix("/") && !here.contains($0) }
        // a fifth of the library missing at once means a disk isn't mounted, not that someone tidied up
        if gone.count < max(500, known.count / 5) { cat.forget(Array(gone)); r.gone = gone.count }
        let skip = cat.unreadable()
        var new = paths.filter { !known.contains($0) && !skip.contains($0) }.sorted()
        if let limit { new = Array(new.prefix(limit)) }

        func ext(_ p: String) -> String { (p as NSString).pathExtension.lowercased() }
        var jobs: [([String], Bool)] = []
        let ph = new.filter { photoExt.contains(ext($0)) }, vi = new.filter { videoExt.contains(ext($0)) }
        for i in stride(from: 0, to: ph.count, by: 250) { jobs.append((Array(ph[i..<min(ph.count, i + 250)]), false)) }
        for i in stride(from: 0, to: vi.count, by: 40) { jobs.append((Array(vi[i..<min(vi.count, i + 40)]), true)) }
        let lock = NSLock(), total = ph.count + vi.count
        var done = 0, failure: Error?
        let q = OperationQueue(); q.maxConcurrentOperationCount = 5
        for (batch, isVideo) in jobs { q.addOperation {
            if cancelled() { return }
            lock.lock(); let stop = failure != nil; lock.unlock(); if stop { return }
            do {
                let args = ["exiftool", "-@", "-", "-q", "-n", "-json"] + (isVideo ? ["-api", "LargeFileSupport=1"] + video : ["-fast2"] + photo)
                let d = try pool.with { try $0.run(args, stdin: batch.joined(separator: "\n") + "\n") }
                let items = Importer.rows(d).compactMap { Importer.item($0, proxies: proxies) }
                cat.put(items)
                let ok = Set(items.map(\.path)), bad = batch.filter { !ok.contains($0) }
                cat.markUnreadable(bad)
                lock.lock(); r.added += items.count; r.unreadable += bad.count; done += batch.count; let n = done; lock.unlock()
                progress(n, total)
            } catch { lock.lock(); failure = error; lock.unlock() }
        } }
        q.waitUntilAllOperationsAreFinished()
        if let failure { throw failure }
        return r
    }
}
