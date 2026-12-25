import Foundation
import Network

/// Finds out whether everything is in place, and says in plain words what to do when it isn't.
public enum Setup {
    public struct Finding: Identifiable, Sendable, Equatable {
        public var id: String { what }
        public var ok: Bool, what: String, help = "", command: String?
        /// Klatka works without it, only not as well.
        public var minor = false
        public init(ok: Bool, what: String, help: String = "", command: String? = nil, minor: Bool = false) { self.ok = ok; self.what = what; self.help = help; self.command = command; self.minor = minor }
    }
    public struct Folder: Identifiable, Sendable, Equatable {
        public var id: String { path }
        public var path: String, pictures: Int
        public var name: String { (path as NSString).lastPathComponent }
    }

    public static var ready: Bool { NASConfig.saved() != nil && Models.ready }

    // MARK: Talking to the NAS

    private static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    /// Runs a small script on the NAS. Only the setup does that; it looks, it never writes.
    private static func ask(_ c: NASConfig, _ script: String, seconds: Double = 25) -> (out: String, err: String, code: Int32) {
        let p = Process(), o = Pipe(), e = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh"); p.arguments = NASConnection.ssh(c) + ["sh -c \(quote(script))"]
        p.standardOutput = o; p.standardError = e; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return ("", "ssh does not start", -1) }
        let stop = DispatchWorkItem { p.terminate() }; DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: stop)
        final class Box: @unchecked Sendable { var d = Data() }
        let said = Box(), g = DispatchGroup(); g.enter(); DispatchQueue.global().async { said.d = e.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        let d = o.fileHandleForReading.readDataToEndOfFile(); g.wait(); p.waitUntilExit(); stop.cancel()
        return (String(decoding: d, as: UTF8.self), String(decoding: said.d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), p.terminationStatus)
    }

    /// macOS asks for access to the local network only when an app itself connects, not when it starts ssh. So Klatka knocks first.
    private static func knock(_ c: NASConfig) -> (open: Bool, denied: Bool) {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: c.port)) else { return (false, false) }
        final class State: @unchecked Sendable { var open = false, denied = false }
        let k = NWConnection(host: .init(c.host), port: port, using: .tcp), s = State(), done = DispatchSemaphore(value: 0)
        k.stateUpdateHandler = { [weak k] x in
            switch x {
            case .ready: s.open = true; s.denied = false; done.signal()
            case .failed: done.signal()
            case .waiting(let e):
                if k?.currentPath?.unsatisfiedReason == .localNetworkDenied { s.denied = true } else if case .posix(.ECONNREFUSED) = e { done.signal() }
            default: break
            }
        }
        k.start(queue: .global())
        if done.wait(timeout: .now() + 3) == .timedOut, s.denied { _ = done.wait(timeout: .now() + 25) } // the question is on screen
        k.cancel(); return (s.open, s.denied)
    }

    /// Makes a key if this Mac has none, then leaves it on the NAS. Asks for the NAS password once, in the Terminal.
    public static func keyCommand(_ c: NASConfig) -> String {
        let d = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
        let key = ["id_ed25519", "id_ecdsa", "id_rsa"].first { FileManager.default.fileExists(atPath: d.appendingPathComponent($0 + ".pub").path) }
        return (key == nil ? "ssh-keygen -t ed25519 -N '' -f ~/.ssh/id_ed25519 && " : "") + "ssh-copy-id -i ~/.ssh/\(key ?? "id_ed25519").pub -p \(c.port) \(c.user.isEmpty ? "USER" : c.user)@\(c.host)"
    }

    /// Checks one thing after the other and stops where going on makes no sense.
    @discardableResult public static func check(_ c: NASConfig, tell: (Finding) -> Void = { _ in }) -> [Finding] {
        var r: [Finding] = []
        func say(_ f: Finding) { r.append(f); tell(f) }
        if c.remote { remote(c, say) } else { local(c, say) }
        return r
    }

    private static func remote(_ c: NASConfig, _ say: (Finding) -> Void) {
        guard c.host.range(of: "^[A-Za-z0-9._:%-]+$", options: .regularExpression) != nil, !c.host.hasPrefix("-") else { say(.init(ok: false, what: "The address", help: "Only the address itself, for example 192.168.1.20 or mynas.local.")); return }
        guard c.user.range(of: "^[^\\s@:'\"-][^\\s@:'\"]*$", options: .regularExpression) != nil else { say(.init(ok: false, what: "The user name", help: "The name you log in to the NAS with.")); return }
        if knock(c).denied { say(.init(ok: false, what: "macOS lets Klatka into your network", help: "Switch Klatka on in System Settings, Privacy & Security, Local Network. Then check again.")); return }
        let hi = ask(c, "echo klatka; uname -s; echo \"$HOME\"", seconds: 15)
        guard hi.out.hasPrefix("klatka") else {
            let e = hi.err.lowercased()
            if e.contains("permission denied") || e.contains("too many authentication") {
                say(.init(ok: true, what: "The NAS answers"))
                say(.init(ok: false, what: "This Mac may log in", help: "The NAS doesn't know this Mac's key yet, or the user name is different. Run this once in the Terminal. It asks for your NAS password. The user has to be an administrator, and the personal folder has to be switched on for it.", command: keyCommand(c)))
            } else if e.contains("identification has changed") {
                say(.init(ok: false, what: "The NAS is the one from last time", help: "Its fingerprint is different from before. That is normal after a reset or with a new NAS at the same address. If that's the case, run this in the Terminal and check again.", command: "ssh-keygen -R \(c.port == 22 ? c.host : "'[\(c.host)]:\(c.port)'")"))
            } else if e.contains("could not resolve") {
                say(.init(ok: false, what: "The NAS answers", help: "Nobody knows the name \(c.host). Try the number instead: in UGOS it's under Control Panel, Network."))
            } else if e.contains("refused") {
                say(.init(ok: false, what: "The NAS answers", help: "It is there, but SSH is switched off or uses another port. In UGOS: Control Panel, Terminal, Enable SSH service. The port is shown there, too. If it offers to switch SSH off after a while, choose never."))
            } else {
                say(.init(ok: false, what: "The NAS answers", help: "No answer from \(c.host) on port \(c.port). Is the NAS on, and this Mac in the same network? macOS also has to allow it: System Settings, Privacy & Security, Local Network, Klatka." + (hi.err.isEmpty ? "" : "\n(\(hi.err.prefix(200)))")))
            }
            return
        }
        say(.init(ok: true, what: "The NAS answers")); say(.init(ok: true, what: "This Mac may log in"))

        let t = ask(c, "for t in python3 unshare find exiftool ffmpeg; do command -v $t >/dev/null 2>&1 && echo have=$t; done; ffmpeg -v error -encoders 2>/dev/null | grep -q libx264 && echo have=x264; unshare --user --map-root-user --mount true 2>/dev/null && echo have=guard").out
        func have(_ x: String) -> Bool { t.contains("have=\(x)\n") }
        say(have("ffmpeg") && have("x264") ? .init(ok: true, what: "It can read videos (ffmpeg)")
            : .init(ok: false, what: "It can read videos (ffmpeg)", help: "On a UGREEN NAS ffmpeg belongs to its media service. Installing the Theater app from the App Center should bring it. Without it, connect the photo folder in the Finder and choose “A folder”."))
        say(have("exiftool") ? .init(ok: true, what: "It can read dates and places (exiftool)")
            : .init(ok: false, what: "It can read dates and places (exiftool)", help: "exiftool belongs to UGOS, so an update of the NAS may bring it. Otherwise connect the photo folder in the Finder and choose “A folder”; Klatka has its own exiftool for that."))
        let safe = have("guard") && have("python3") && have("find")
        say(safe ? .init(ok: true, what: "It can lock the photos against changes")
            : .init(ok: false, what: "It can lock the photos against changes", help: "Klatka only works with photos it cannot change. This NAS doesn't offer the way Klatka does that (\(["python3", "find"].filter { !have($0) }.joined(separator: ", "))\(have("guard") ? "" : " unshare")). Connect the photo folder in the Finder and choose “A folder”."))
        guard !c.root.isEmpty else { return }
        let q = quote(c.root), g = quote(c.guardPath.isEmpty ? c.root : c.guardPath)
        let f = ask(c, "[ -d \(q) ] && echo there; [ -r \(q) ] && [ -x \(q) ] && echo readable").out
        guard f.contains("there") else { say(.init(ok: false, what: "The photo folder is there", help: "There is no \(c.root) on the NAS. Upper and lower case matter.")); return }
        guard f.contains("readable") else { say(.init(ok: false, what: "The photo folder can be opened", help: "\(c.user) may not read \(c.root). Give that user access in the NAS's user settings.")); return }
        say(.init(ok: true, what: "The photo folder is there"))
        guard safe else { return }
        // -w only asks whether writing would be possible; nothing is ever tried
        let lock = "mount --bind \(g) \(g) && mount -o remount,bind,ro \(g) && if [ -w \(q) ]; then echo open; else echo locked; fi"
        let l = ask(c, "unshare --user --map-root-user --mount sh -c \(quote(lock))").out
        say(l.contains("locked") ? .init(ok: true, what: "Klatka cannot change anything in it") : .init(ok: false, what: "Klatka cannot change anything in it", help: "The write protection does not work on this NAS, so Klatka won't use it. Connect the photo folder in the Finder and choose “A folder”."))
    }

    private static func local(_ c: NASConfig, _ say: (Finding) -> Void) {
        guard let u = NASConnection.real(c.root), NASConnection.exists(u) else { say(.init(ok: false, what: "The photo folder is there", help: "There is no folder \(c.root). If it is on the NAS, connect it in the Finder first (⌘K).")); return }
        guard (try? FileManager.default.contentsOfDirectory(atPath: u.path)) != nil else { say(.init(ok: false, what: "The photo folder can be opened", help: "macOS doesn't let Klatka look into it: System Settings, Privacy & Security, Files and Folders, Klatka.")); return }
        say(.init(ok: true, what: "The photo folder is there"))
        for (t, w) in [("ffmpeg", "Klatka can read videos (ffmpeg)"), ("ffprobe", "Klatka can measure videos (ffprobe)"), ("exiftool", "Klatka can read dates and places (exiftool)")] {
            say(Shell.find(t) != nil ? .init(ok: true, what: w) : .init(ok: false, what: w, help: "It is missing on this Mac.", command: "brew install \(t == "exiftool" ? "exiftool" : "ffmpeg")"))
        }
        // the sandbox answers for the folder; again nothing is tried in it
        let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        p.arguments = ["-p", NASConnection.rule(u), "/bin/sh", "-c", "[ -w \"$1\" ] && echo open || echo locked", "sh", u.path]; p.standardOutput = o
        let said = (try? p.run()) == nil ? "" : String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        say(said.contains("locked") ? .init(ok: true, what: "Klatka's helpers cannot change anything in it") : .init(ok: false, what: "Klatka's helpers cannot change anything in it", help: "macOS refused the write protection. Klatka won't go on without it."))
    }

    // MARK: Folders on the NAS

    /// Folders to choose from, with a rough number of pictures in each. No path: the usual places.
    public static func folders(_ c: NASConfig, in path: String? = nil) -> [Folder] {
        let count = "n=$(timeout 4 find \"$d\" -name '@*' -prune -o -name '#recycle' -prune -o -type f \\( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.heic' -o -iname '*.nef' -o -iname '*.arw' -o -iname '*.dng' -o -iname '*.mp4' -o -iname '*.mov' \\) -print 2>/dev/null | head -20000 | wc -l); echo \"$n $d\""
        let places = path.map { quote($0) + "/*/" } ?? "\"$HOME\"/*/ /volume[0-9]*/*/"
        let s = "for d in \(places); do d=${d%/}; case \"${d##*/}\" in @*|\\#*|home|homes|\\*) continue;; esac; [ -r \"$d\" ] || continue; ( \(count) ) & done; wait"
        let l = ask(c, s, seconds: 90).out.split(separator: "\n").compactMap { x -> Folder? in
            let p = x.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1); guard p.count == 2, let n = Int(p[0]) else { return nil }
            return Folder(path: String(p[1]), pictures: n)
        }
        // folders that are called what they are come first, whatever else is full of pictures
        func likely(_ f: Folder) -> Int { f.path.lowercased().range(of: "photo|foto|bild|pictur|zdj|dcim|camera|moments", options: .regularExpression) != nil ? 0 : 1 }
        return l.filter { $0.pictures > 0 }.sorted { (likely($0), $1.pictures) < (likely($1), $0.pictures) }
    }
}
