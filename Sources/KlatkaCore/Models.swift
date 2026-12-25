import CryptoKit
import Accelerate
import CoreImage
import CoreML
import Foundation

/// The models that look at the pictures. They come from their makers' pages once and work without a network afterwards.
public enum Models {
    static let dir = Catalog.support.appendingPathComponent("Models")

    /// Compiles an .mlpackage once and keeps the result next to it.
    public static func load(_ name: String, units: MLComputeUnits = .all) throws -> MLModel {
        let c = MLModelConfiguration(); c.computeUnits = units
        return try MLModel(contentsOf: compiled(name), configuration: c)
    }
    static func has(_ name: String) -> Bool { [".mlmodelc", ".mlpackage"].contains { FileManager.default.fileExists(atPath: dir.appendingPathComponent(name + $0).path) } }
    private static let building = NSLock()
    private static func compiled(_ name: String) throws -> URL {
        building.lock(); defer { building.unlock() }
        let src = dir.appendingPathComponent(name + ".mlpackage"), out = dir.appendingPathComponent(name + ".mlmodelc")
        if !FileManager.default.fileExists(atPath: out.path) {
            guard FileManager.default.fileExists(atPath: src.path) else { throw KlatkaError("The model \(name) is missing. Open the setup in Klatka, it will fetch it.") }
            let tmp = try MLModel.compileModel(at: src)
            try? FileManager.default.moveItem(at: tmp, to: out)
        }
        return out
    }

    // MARK: Fetching

    struct Part { var url: String, to: String, size: Int, sha: String?, unpack: Unpack = .none; enum Unpack { case none, gz, zip, aar } }
    /// Always these exact versions; anything else is refused.
    static let parts: [Part] = {
        func hf(_ repo: String, _ rev: String, _ name: String, _ f: [(Int, String)]) -> [Part] {
            zip(["Manifest.json", "Data/com.apple.CoreML/model.mlmodel", "Data/com.apple.CoreML/weights/weight.bin"], f).map { Part(url: "https://huggingface.co/\(repo)/resolve/\(rev)/\(name).mlpackage/\($0)", to: "\(name).mlpackage/\($0)", size: $1.0, sha: $1.1) }
        }
        return hf("apple/coreml-depth-anything-v2-small", "cfef6f6f2a70783dedc0bfae40cecbc2052285d3", "DepthAnythingV2SmallF16", [
            (617, "2883ae290c48fe916dc5ececac03a7d847fa277165a49ef5652fa1d2b9cb55f7"), (399_433, "44ac97a3efcfd52113183fb2862ff59cd0368e9ec2e30a90a54980dd11407042"), (49_419_072, "fa60d9b6a155734f59029ebb882fd54e549bfaee3539c1a9cbd2cbbab64a0fed")])
        + hf("FluidInference/siglip2-base-patch16-256-coreml", "524a5a7d666f23002853831915cf1cc13734f73f", Sight.pictures, [
            (617, "964a40aa63c2d201a30f0aeab68aef8abc95c854a34f4cae533051cd99996e72"), (140_042, "702fdc0b557984e16e4bbcce4eec3568f08a7459bd3c27c770a487823bda808b"), (184_692_800, "da086438b60ada3566f8c91bd8a632462f28d344186e7f60cb5abd223d2e99a8")])
        + hf("FluidInference/siglip2-base-patch16-256-coreml", "524a5a7d666f23002853831915cf1cc13734f73f", Sight.words, [
            (617, "a5dfacf23259261d32c5af26c5cfe4c41a44f0584739b2ef10e70c7f11c2a620"), (128_779, "69fce0f538fbe78c45b953e1cc396fb912d701c6f985ac825bdec92833aca452"), (564_620_224, "9a52dd8222973b6b4cdf55983689bb2fa18a27fcd20b83f8d8fb89de544530b5")])
        + hf("mlboydaisuke/LaMa-CoreML", "5ed76e3799ab4cad31381750d29880c267477e18", "LaMa", [
            (617, "c814fff3cedf827c044094545ef80b0280b6cb8dd0e5c0bcf69fd31921191e58"), (1_101_809, "06a100ef99e0fd16326a3a8c4a687d13f7b26f544ea906a75338932d8554f953"), (215_544_960, "d0541f6044a94cd4982bfdac074fc1ccfe11d8f1f590c299d6b5071b501fc184")])
        + [Part(url: "https://huggingface.co/ajx91/BiRefNet_HR-matting-CoreML/resolve/98ab4588110ef5af6ede40ae0932258a16d12497/BiRefNetHRMatting-1.aar", to: "BiRefNetHRMatting.mlpackage", size: 410_454_503, sha: "8211ce1eca570ec99f9e2a0c94ef6ad550774b67869d762c925d9c4e547df4ae", unpack: .aar),
           Part(url: "https://huggingface.co/google/siglip2-base-patch16-256/resolve/3f9f96cb90da5dbc758b01813f2f6f1aee24c1ab/tokenizer.model", to: Sight.vocabulary, size: 4_241_003, sha: "61a7b147390c64585d6c3543dd6fc636906c9af3865a5548f27f31aee1d4c8e2"),
           // the list of towns is made anew every day
           Part(url: "https://download.geonames.org/export/dump/cities500.zip", to: "cities500.txt", size: 13_000_000, sha: nil, unpack: .zip)]
    }()
    private static func here(_ p: Part) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.appendingPathComponent(p.to).path) { return true }
        guard let m = p.to.components(separatedBy: ".mlpackage").first, m != p.to else { return false }
        return fm.fileExists(atPath: dir.appendingPathComponent(m + ".mlmodelc").path)
    }
    public static var ready: Bool { parts.allSatisfy(here) }
    /// What is still to be loaded, in bytes.
    public static var missing: Int { parts.filter { !here($0) }.reduce(0) { $0 + $1.size } }

    /// Loads what is missing, checks every file and prepares the models for this Mac.
    public static func fetch(progress: @escaping @Sendable (Double, String) -> Void) async throws {
        let todo = parts.filter { !here($0) }, all = Double(max(1, todo.reduce(0) { $0 + $1.size })); var done = 0.0
        for p in todo {
            let was = done
            let f = try await Download.file(p.url) { progress(min(0.97, (was + $0) / all * 0.97), "\(Int((was + $0) / 1e6)) of \(Int(all / 1e6)) MB") }
            defer { try? FileManager.default.removeItem(at: f) }
            try install(p, f); done += Double(p.size)
        }
        progress(0.98, "Preparing the models for this Mac")
        for m in Set(parts.compactMap { $0.to.contains(".mlpackage") ? $0.to.components(separatedBy: ".mlpackage")[0] : nil }) { _ = try compiled(m) }
        progress(1, "")
    }

    private static func install(_ p: Part, _ f: URL) throws {
        if let want = p.sha {
            let h = try FileHandle(forReadingFrom: f); defer { try? h.close() }; var s = SHA256()
            while let d = try h.read(upToCount: 4 << 20), !d.isEmpty { s.update(data: d) }
            guard s.finalize().map({ String(format: "%02x", $0) }).joined() == want else { throw KlatkaError("\(p.to) arrived damaged. Try again.") }
        }
        let fm = FileManager.default, out = dir.appendingPathComponent(p.to), work = dir.appendingPathComponent("work-\(UUID().uuidString.prefix(6))")
        try fm.createDirectory(at: work, withIntermediateDirectories: true); defer { try? fm.removeItem(at: work) }
        try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        var made = f
        switch p.unpack {
        case .none: break
        case .gz:
            let gz = work.appendingPathComponent("x.txt.gz"); try fm.copyItem(at: f, to: gz)
            try Shell.run("gunzip", [gz.path]); made = work.appendingPathComponent("x.txt")
        case .zip:
            try Shell.run("ditto", ["-x", "-k", f.path, work.path]); made = work.appendingPathComponent(p.to)
        case .aar:
            try Shell.run("aa", ["extract", "-d", work.path, "-i", f.path])
            guard let e = fm.enumerator(at: work, includingPropertiesForKeys: nil), let m = e.compactMap({ $0 as? URL }).first(where: { $0.pathExtension == "mlpackage" }) else { throw KlatkaError("\(p.to) could not be unpacked") }
            made = m
        }
        guard fm.fileExists(atPath: made.path) else { throw KlatkaError("\(p.to) could not be unpacked") }
        try? fm.removeItem(at: out); try fm.moveItem(at: made, to: out)
    }
}

/// One file from the web, with progress. A broken connection continues where it stopped.
final class Download: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private var done: CheckedContinuation<URL, Error>?, said: (Double) -> Void, result: Result<URL, Error>?
    private init(_ s: @escaping (Double) -> Void) { said = s }

    static func file(_ s: String, progress: @escaping (Double) -> Void) async throws -> URL {
        var rest: Data?
        for turn in 1... {
            let d = Download(progress), session = URLSession(configuration: .ephemeral, delegate: d, delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            do {
                return try await withCheckedThrowingContinuation { c in
                    d.done = c
                    if let rest { session.downloadTask(withResumeData: rest).resume(); return }
                    var r = URLRequest(url: URL(string: s)!, timeoutInterval: 60); r.setValue(Catalogue.agent, forHTTPHeaderField: "User-Agent")
                    session.downloadTask(with: r).resume()
                }
            } catch {
                rest = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
                if turn >= 4 || error is KlatkaError { throw error is KlatkaError ? error : KlatkaError("\(URL(string: s)?.host ?? s): \(error.localizedDescription)") }
                try await Task.sleep(for: .seconds(Double(turn) * 2))
            }
        }
        throw KlatkaError("unreachable")
    }
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didWriteData n: Int64, totalBytesWritten w: Int64, totalBytesExpectedToWrite e: Int64) {
        // a fast line delivers thousands of pieces a second
        if Date().timeIntervalSince(told) > 0.15 { told = Date(); said(Double(w)) }
    }
    private var told = Date.distantPast
    func urlSession(_ s: URLSession, downloadTask t: URLSessionDownloadTask, didFinishDownloadingTo u: URL) {
        let code = (t.response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { result = .failure(KlatkaError("\(t.originalRequest?.url?.host ?? "The server") answered \(code)")); return }
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent("klatka-\(UUID().uuidString)")
        result = Result { try FileManager.default.moveItem(at: u, to: keep); return keep }
    }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) {
        done?.resume(with: e.map { .failure($0) } ?? result ?? .failure(KlatkaError("Nothing arrived"))); done = nil
    }
}
