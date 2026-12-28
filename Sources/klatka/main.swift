import CoreGraphics
import Metal
import Foundation
import KlatkaCore

setbuf(stdout, nil)
var args = Array(CommandLine.arguments.dropFirst())
let cmd = args.isEmpty ? "help" : args.removeFirst()
/// --name value
func opt(_ n: String) -> String? { guard let i = args.firstIndex(of: "--" + n), i + 1 < args.count else { return nil }; return args[i + 1] }
func flag(_ n: String) -> Bool { args.contains("--" + n) }
func day(_ s: String?) -> Double? {
    guard let p = s?.split(separator: "-").compactMap({ Int($0) }), p.count == 3 else { return nil }
    var t = tm(); t.tm_year = Int32(p[0] - 1900); t.tm_mon = Int32(p[1] - 1); t.tm_mday = Int32(p[2]); return Double(timegm(&t))
}
func f(_ d: Double, _ n: Int = 2) -> String { String(format: "%.\(n)f", d) }

func picked(_ cat: Catalog) -> [MediaItem] {
    var r = cat.items(from: day(opt("from")) ?? -.greatestFiniteMagnitude, to: day(opt("to")).map { $0 + 86400 } ?? .greatestFiniteMagnitude)
    if let q = opt("folder") { let fs = q.split(separator: "|").map(String.init); r = r.filter { i in fs.contains { i.path.hasPrefix($0) } } }
    if let k = opt("kind") { r = r.filter { $0.kind.rawValue == k } }
    return Importer.dedupe(r)
}

func show(_ f: Setup.Finding) {
    print((f.ok ? "✓ " : f.minor ? "– " : "✗ ") + f.what)
    if !f.ok { print("    " + f.help.replacingOccurrences(of: "\n", with: "\n    ")); if let c = f.command { print("    → " + c) } }
}

do {
    switch cmd {
    case "setup":
        // klatka setup --host 192.168.1.20 --port 22 --user anna --root /home/anna/Photos [--language de]
        // klatka setup --root /Volumes/Photos
        var c = NASConfig.load(); let was = c
        if opt("host") != nil || opt("root") != nil { c.host = opt("host") ?? ""; c.port = opt("port").flatMap { Int($0) } ?? 22; c.user = opt("user") ?? ""; c.root = opt("root") ?? ""; c.guardPath = opt("guard") ?? "" }
        if let l = opt("language") { guard let v = FilmLanguage(rawValue: l) else { throw KlatkaError("Languages: \(FilmLanguage.allCases.map(\.rawValue).joined(separator: ", "))") }; c.language = v }
        guard !c.root.isEmpty else { throw KlatkaError("Say where the photos are:\n  klatka setup --host ADDRESS --port 22 --user NAME --root /home/NAME/Photos\n  klatka setup --root /Volumes/Photos      (a folder this Mac can open)\n  klatka folders --host ADDRESS --user NAME   shows the folders with pictures") }
        let r = Setup.check(c) { show($0) }
        guard r.allSatisfy({ $0.ok || $0.minor }) else { throw KlatkaError("Not saved. Fix what is marked with ✗ and run it again.") }
        if c != was { try c.save() }
        print("\nSaved. Next: klatka models, klatka songs, klatka index, then open Klatka.")
    case "doctor":
        guard let c = NASConfig.saved() else { throw KlatkaError("Not set up yet. Start with: klatka setup") }
        print(c.remote ? "Photos: \(c.root) on \(c.host), port \(c.port), user \(c.user)" : "Photos: \(c.root) on this Mac")
        let r = Setup.check(c) { show($0) }
        show(.init(ok: Models.ready, what: "The models are here", help: "\(Models.missing / 1_000_000) MB are missing. Run: klatka models"))
        let n = (try? Catalog().count().media) ?? 0
        show(.init(ok: n > 0, what: "The library has been read\(n > 0 ? " (\(n) files)" : "")", help: "Run: klatka index"))
        let s = Catalogue.infos().count
        show(.init(ok: s > 0, what: "There is music", help: "Run: klatka songs, or drop your own songs on Klatka"))
        if r.contains(where: { !$0.ok }) || !Models.ready { exit(1) }
    case "folders":
        var c = NASConfig.load(); if let h = opt("host") { c.host = h; c.port = opt("port").flatMap { Int($0) } ?? 22; c.user = opt("user") ?? "" }
        guard c.remote else { throw KlatkaError("klatka folders --host ADDRESS --port 22 --user NAME [--in /some/folder]") }
        let l = Setup.folders(c, in: opt("in"))
        if l.isEmpty { print("No folders with pictures found. Check the connection with: klatka setup --host … --user … --root /") }
        for x in l { print(String(repeating: " ", count: max(0, 7 - String(x.pictures).count)) + "\(x.pictures)\(x.pictures == 20000 ? "+" : " ")  \(x.path)") }
    case "models":
        nonisolated(unsafe) var last = -1
        try await Models.fetch { x, s in let p = Int(x * 20); if p != last { last = p; print("\(p * 5) %  \(s)") } }
        print("The models are ready.")
    case "songs":
        await Catalogue.start { n, t in print("\(n) of \(t) songs") }
    case "music":
        for p in args {
            let t = Date()
            let m = try MusicAnalyzer.analyze(URL(fileURLWithPath: p))
            print("\n\((p as NSString).lastPathComponent)  \(String(format: "%.1f bpm %d/4 conf %.2f key %@ valence %.2f drop %.1fs dur %.1fs (%.1fs)", m.bpm, m.meter, m.beatConfidence, m.key, m.valence, m.drop, m.duration, -t.timeIntervalSinceNow))")
            print(m.sections.map { String(format: "  %6.1f–%6.1f %@ %.2f", $0.start, $0.end, $0.label, $0.energy) }.joined(separator: "\n"))
        }
    case "import":
        // klatka import --proxies files.tsv a.json b.json …
        var prox = Set<String>()
        if let p = opt("proxies") { for l in try String(contentsOfFile: p, encoding: .utf8).split(separator: "\n") { let c = l.split(separator: "\t"); if c.count == 3, c[2].hasSuffix(".LRF") { prox.insert(String(c[2])) } } }
        let cat = try Catalog()
        print("imported", Importer.importFiles(args.filter { $0.hasSuffix(".json") }.map { URL(fileURLWithPath: $0) }, proxies: prox, into: cat), "→", cat.count())
    case "index":
        let t0 = Date()
        let r = try Indexer.run(Catalog(), limit: opt("limit").flatMap { Int($0) }, all: args.contains("--all")) { n, t in if n % 5000 < 250 || n == t { print("\(n)/\(t)  \(f(Double(n) / -t0.timeIntervalSinceNow, 0))/s") } }
        print("\(r.total) photos and videos, \(r.added) added, \(r.moved) moved, \(r.gone) gone, \(r.unreadable) without a date or unreadable, \(r.listed) folders listed, \(f(-t0.timeIntervalSinceNow, 1)) s")
        if r.missing > 0 { print("\(r.missing) files are missing at once. Is the disk there? Nothing was taken out of the catalogue.") }
    case "places":
        // klatka places [use NUMBER]
        var c = NASConfig.load(); let l = c.places
        if let i = args.firstIndex(of: "use"), i + 1 < args.count, let n = Int(args[i + 1]), l.indices.contains(n - 1) { c = c.at(l[n - 1]); try c.save(); print("now open: \(l[n - 1].title)") }
        else { for (i, p) in l.enumerated() { let n = try Catalog(p.file).count(); print("\(i + 1)  \(p.title)  \(p.whereabouts)  \(n.media) photos and videos, \(n.analysed) looked at\(p.catalogue == c.here.catalogue ? "  (open)" : "")") } }
    case "analyze":
        let cat = try Catalog()
        var items = picked(cat)
        if let q = opt("proxy") { items = items.filter { ($0.proxy != nil) == (q == "yes") } }
        // only what an older model has seen
        if args.contains("--again") { let o = cat.olderIDs(); items = items.filter { o.contains($0.id) } }
        if let l = opt("limit").flatMap({ Int($0) }) { items = Array(items.prefix(l)) }
        print("\(items.count) items")
        let t0 = Date()
        Analyzer.run(items, catalog: cat, workers: opt("workers").flatMap { Int($0) } ?? 8) { n, total, name in
            if n % 50 == 0 || n == total { print("\(n)/\(total)  \(f(Double(n) / -t0.timeIntervalSinceNow, 1))/s  \(name)") }
        }
    case "make":
        let cat = try Catalog()
        var b = Brief()
        b.title = opt("title") ?? ""; b.subtitle = opt("subtitle") ?? ""
        b.length = opt("length").flatMap(Double.init); b.late = flag("late"); b.look = opt("look") ?? "Portra"
        b.seed = opt("seed").flatMap(UInt64.init) ?? 1; b.pace = opt("pace").flatMap(Double.init) ?? 0.5
        if let l = opt("lang").flatMap(FilmLanguage.init) { b.language = l }
        if let o = opt("opening").flatMap(Opening.init) { b.opening = o }
        if let d = opt("design").flatMap(TitleDesign.init) { b.design = d }
        if let e = opt("ending").flatMap(Ending.init) { b.ending = e }
        if let x = opt("flair").flatMap(Double.init) { b.flair = x }
        if let x = opt("upright").flatMap(Upright.init) { b.upright = x }
        if let x = opt("video").flatMap(Double.init) { b.video = min(1, max(0, x)) }
        if let s = opt("size")?.split(separator: "x").compactMap({ Int($0) }), s.count == 2 { b.width = s[0]; b.height = s[1] }
        let items = picked(cat), an = cat.analyses(Set(items.map(\.id)))
        let mu = try MusicAnalyzer.analyze(URL(fileURLWithPath: opt("music")!))
        let t0 = Date()
        let d = Director(b)
        let p = try d.direct(items: items, analyses: an, music: mu, musicPath: opt("music")!)
        d.log.forEach { print($0) }
        print("directed in \(f(-t0.timeIntervalSinceNow, 1)) s: \(p.shots.count) shots, \(f(p.duration, 1)) s")
        for (k, c) in p.chapters.enumerated() { let s = p.shots.filter { $0.chapter == k }; print("  \(f(c.from, 1))–\(f(c.to, 1))  \(c.title) · \(c.sub)  [\(s.count) shots, \(s.filter { $0.item.kind == .video }.count) video, \(s.filter { $0.layout == .trio }.count) trio]") }
        if flag("list") { for s in p.shots { print("   \(f(s.start, 2)) \(f(s.duration, 2)) \(s.transition.kind.rawValue) \(s.item.path) \(s.cells[0].burst.isEmpty ? "" : "burst\(s.cells[0].burst.count)") \(s.sound > 0 ? "♪" : "") \(s.layout.rawValue)\(s.pop != nil ? " POP" : "") \(s.cells[0].play.rawValue) — \(s.why)") } }
        try p.save(URL(fileURLWithPath: opt("out") ?? "project.json"))
    case "change":
        // klatka change --project a.klatka --out b.klatka [--opening trace] [--ending prints] [--chapter 1 --move 1 | --renew video|photo|any] [--jump 12 --pieces 5 --ahead 1.5] [--shorten 9 --to 1.2]
        var p = try Project.load(URL(fileURLWithPath: opt("project")!)); let was = p, cat = try Catalog(), m = p.material
        let items = m.map { m in Importer.dedupe(cat.items(from: m.from, to: m.to + 86400)) } ?? picked(cat), an = cat.analyses(Set(items.map(\.id))), t0 = Date()
        if let o = opt("opening").flatMap(Opening.init) { try Director.reopen(&p, as: o, items: items, analyses: an) }
        if let e = opt("ending").flatMap(Ending.init) { try Director.end(&p, as: e, items: items, analyses: an) }
        if let c = opt("chapter").flatMap({ Int($0) }) {
            if let k = opt("move").flatMap({ Int($0) }) { print(Director.move(&p, chapter: c, by: k) ? "moved" : "can't move there") }
            if let k = opt("renew") { print(Director.renew(&p, shots: p.shots.indices.filter { p.shots[$0].chapter == c }, items: items, analyses: an, kind: MediaKind(rawValue: k)), "shots changed") }
        }
        if let i = opt("jump").flatMap({ Int($0) }) { print(Director.leap(&p, shot: i - 1, pieces: opt("pieces").flatMap { Int($0) } ?? 4, ahead: opt("ahead").flatMap(Double.init), analyses: an) ? "cut into pieces" : "too short for that") }
        if let i = opt("shorten").flatMap({ Int($0) }), let d = opt("to").flatMap(Double.init), p.shots.indices.contains(i - 1) { print(Director.make(room: p.shots[i - 1].start + d, &p, shot: i - 1, front: false, items: items, analyses: an).map { "new shot \($0 + 1): \(p.shots[$0].item.path)" } ?? "nothing fits there") }
        let whole = zip(p.shots, p.shots.dropFirst()).allSatisfy { abs($0.end - $1.start) < 0.002 } && p.shots.allSatisfy { $0.duration > 0.15 } && abs(p.duration - was.duration) < 0.01
        print("\(whole ? "ok" : "BROKEN"): \(was.shots.count) → \(p.shots.count) shots, \(f(p.duration, 1)) s, opens with \(Director.opening(of: p)?.rawValue ?? "no title"), ends with \(Director.ending(of: p).rawValue), \(f(-t0.timeIntervalSinceNow, 1)) s")
        try p.save(URL(fileURLWithPath: opt("out") ?? "project.json")); if !whole { exit(1) }
    case "sheet":
        // contact sheet: one frame per shot (or --times a,b,c)
        let p = try Project.load(URL(fileURLWithPath: opt("project")!))
        let r = try Renderer(project: p, final: flag("final"))
        r.previewBlocking = true // wait for the pictures
        var ts = opt("times").map { $0.split(separator: ",").compactMap { Double($0) } } ?? p.shots.map { $0.start + $0.duration * 0.55 }
        if let a = opt("skip").flatMap({ Int($0) }) { ts = Array(ts.dropFirst(a)) }
        if let n = opt("count").flatMap({ Int($0) }) { ts = Array(ts.prefix(n)) }
        try Sheet.write(ts.map { t in (r.still(at: t, width: opt("w").flatMap { Int($0) } ?? 640), flag("plain") ? "" : f(t, 1)) }, columns: opt("cols").flatMap { Int($0) } ?? 5, to: URL(fileURLWithPath: opt("out") ?? "sheet.jpg"))
    case "steady":
        // how much hand shake is there in a film's clips, and how much is left?  --file measures any video
        if let u = opt("file") { let s = Steady.measure(URL(fileURLWithPath: u), from: 0, to: opt("to").flatMap(Double.init) ?? 60); print(s.map { "jitter \(f($0.before, 2)) → \(f($0.after, 2)) ‰  edge \(f($0.margin * 100, 1)) %" } ?? "cannot tell"); break }
        let p = try Project.load(URL(fileURLWithPath: opt("project")!)), st = AssetStore(device: MTLCreateSystemDefaultDevice()!, final: true)
        var sum = (0.0, 0.0, 0)
        for (i, s) in p.shots.enumerated() where s.item.kind == .video && s.duration > 1 {
            let (a, b) = AssetStore.range(s.cells[0], s.duration)
            guard AssetStore.haveClip(s.item, a, b) else { continue }
            let t0 = Date(); let r = st.clip(s, 0, wait: true)
            if let x = r?.steady { sum = (sum.0 + x.before, sum.1 + x.after, sum.2 + 1); print("\(i)  \(f(s.start, 1))  \(s.item.name)  jitter \(f(x.before, 2)) → \(f(x.after, 2)) ‰  edge \(f(x.margin * 100, 1)) %  \(f(-t0.timeIntervalSinceNow, 1)) s") } else { print("\(i) \(s.item.name) –") }
            if sum.2 >= opt("limit").flatMap({ Int($0) }) ?? 20 { break }
        }
        print("average \(f(sum.0 / Double(max(1, sum.2)), 2)) → \(f(sum.1 / Double(max(1, sum.2)), 2))")
    case "sight":
        // the numbers the model gives for pictures and texts, to compare them with the original
        for p in args { if let i = ImageIOHelper.load(URL(fileURLWithPath: p), maxPixel: 1600) { print(Sight.shared!.embed(i).map { "\($0)" }.joined(separator: ",")) } else { print(Sight.shared!.embed(p).map { "\($0)" }.joined(separator: ",")) } }
    case "split":
        let s = try Splitter(URL(fileURLWithPath: args[0])); while let l = readLine() { print(s.encode(l).map(String.init).joined(separator: " ")) }
    case "sound":
        // measures what the effects add, compared with the same film without them
        var q = try Project.load(URL(fileURLWithPath: opt("project")!)); let t0 = Date(), m1 = try Mixer.mix(q, final: false), t1 = Date(); q.effects = 0; let m0 = try Mixer.mix(q, final: false)
        print("mixed in \(f(t1.timeIntervalSince(t0), 2)) s, again without effects in \(f(-t1.timeIntervalSinceNow, 2)) s, \(q.shots.filter { $0.sound > 0 }.count) voices")
        func db(_ v: Float) -> String { f(Double(20 * log10(max(1e-6, v))), 1) + " dB" }
        func rms(_ v: ArraySlice<Float>) -> Float { (v.map { $0 * $0 }.reduce(0, +) / Float(max(1, v.count))).squareRoot() }
        for s in q.shots.dropFirst() where s.transition.kind != .cut {
            let a = max(0, Int((s.start - 0.3) * Mixer.rate)), b = min(m0[0].count, a + Int(0.6 * Mixer.rate)), d = (a..<b).map { m1[0][$0] - m0[0][$0] }
            print("\(f(s.start, 1)) s  \(s.transition.kind.rawValue): music \(db(rms(m0[0][a..<b]))), effect \(db(rms(d[...])))")
        }
        print("peak \(db(m1.map { $0.map(abs).max()! }.max()!))")
    case "voice":
        // what Klatka hears in recordings, and what is left of them in a film
        for p in args {
            let v = try AudioFile.decode(URL(fileURLWithPath: p), rate: 48000, channels: 2), o = Voice.clean(v, rate: 48000)
            func db(_ x: [[Float]]) -> Double { 10 * log10(x[0].reduce(0.0) { $0 + Double($1 * $1) } / Double(max(1, x[0].count)) + 1e-12) }
            print((p as NSString).lastPathComponent, Voice.hear(v[0], rate: 48000).filter { $0.value > 0.15 }.sorted { $0.value > $1.value }.prefix(5).map { "\($0.key) \(f($0.value))" }.joined(separator: ", "), " \(f(db(v), 1)) dB → \(f(db(o), 1)) dB")
        }
    case "catalogue":
        // the free catalogue: --refresh loads the lists, --find words, --get fetches and listens
        let done = DispatchSemaphore(value: 0)
        let want = opt("get"), find = opt("find"), again = flag("refresh")
        Task.detached {
            let all = again || Catalogue.saved().isEmpty ? await Catalogue.refresh() : Catalogue.saved()
            print("\(all.count) songs", Dictionary(grouping: all, by: \.artist).map { "\($0.key) \($0.value.count)" }.sorted())
            if let find { for t in all where (t.title + t.artist + t.about + t.moods.map(\.rawValue).joined()).localizedCaseInsensitiveContains(find) { print("\(t.artist) - \(t.title)  \(Int(t.seconds)) s  \(t.moods.map(\.rawValue)) \(t.about.prefix(90))") } }
            if let want { for w in want.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                guard let t = all.first(where: { "\($0.artist) - \($0.title)" == w }) else { print("not found: \(w)"); continue }
                do { let u = try await Catalogue.fetch(t), i = Catalogue.listen(u); print("\(w): \(Int(i?.bpm ?? 0)) BPM, energy \(f(i?.energy ?? 0, 2)), steady \(f(i?.steady ?? 0, 2)), \(Int(i?.seconds ?? 0)) s, \(t.licence)") } catch { print("failed: \(w) \(error)") }
            } }
            done.signal()
        }
        done.wait()
    case "stress":
        // many cut-outs at once in one process, as when the editor opens a film and exports another
        let cat = try Catalog(), n = opt("count").flatMap { Int($0) } ?? 16
        let all = picked(cat).filter { $0.kind == .photo && $0.isRaw && $0.aspect > 1.2 && Cutout.info($0) == nil }
        let some = (0..<min(n, all.count)).map { all[$0 * all.count / max(1, min(n, all.count))] }
        let st = AssetStore(device: MTLCreateSystemDefaultDevice()!, final: false), t0 = Date()
        DispatchQueue.concurrentPerform(iterations: some.count) { i in st.warmUp(some[i]); print("\(some[i].name) \(f(Cutout.info(some[i])?.score ?? -1)) \(f(-t0.timeIntervalSinceNow, 1)) s") }
    case "probe":
        // how do cut-outs and 3D look on real photos? every photo of a film with a word behind it, at both ends of the move
        let src = try Project.load(URL(fileURLWithPath: opt("project")!))
        var p = Project(); p.width = 3840; p.height = 2160; p.look = src.look
        var seen = Set<String>(), t = 0.0
        for s in src.shots { for c in s.cells where c.item.kind == .photo && c.item.aspect > 1.2 && seen.insert(c.item.id).inserted {
            var x = Cell(item: c.item); x.from.zoom = 1.03; x.to.zoom = 1.08; x.parallax = 1; x.fx = c.fx; x.fy = c.fy
            p.shots.append(Shot(start: t, duration: 4, cells: [x])); p.titles.append(Title(text: opt("word") ?? "2025", start: t, duration: 3, style: .hero, behind: true, y: 0.45)); t += 4
        } }
        if let a = opt("skip").flatMap({ Int($0) }) { p.shots = Array(p.shots.dropFirst(a)) }
        if let n = opt("count").flatMap({ Int($0) }) { p.shots = Array(p.shots.prefix(n)) }
        let r = try Renderer(project: p, final: true)
        var f0: [(CGImage?, String)] = []
        let at = opt("at").map { $0.split(separator: ",").compactMap { Double($0) } } ?? [1.6]
        for s in p.shots { for a in at {
            let t0 = Date(), im = r.still(at: s.start + a, width: opt("w").flatMap { Int($0) } ?? 960), i = Cutout.info(s.item)
            let l = "\(s.item.name)  score \(f(i?.score ?? -1, 2)) vague \(f(i?.vague ?? 0, 3)) lost \(f(i?.lost ?? 0, 2)) rim \(f(i?.rim ?? 0, 1)) heads \(i?.heads ?? 0)  \(f(-t0.timeIntervalSinceNow, 1)) s"
            print(l); f0.append((im, l))
        } }
        try Sheet.write(f0, columns: opt("cols").flatMap { Int($0) } ?? 2, to: URL(fileURLWithPath: opt("out") ?? "probe.jpg"))
    case "render":
        var p = try Project.load(URL(fileURLWithPath: opt("project")!))
        if let s = opt("size")?.split(separator: "x").compactMap({ Int($0) }), s.count == 2 { p.width = s[0]; p.height = s[1] }
        p = p.sized(opt("height").flatMap(Int.init), fps: opt("fps").flatMap(Double.init))
        guard (120...4320).contains(min(p.width, p.height)), (10...120).contains(p.fps) else { throw KlatkaError("--height goes from 120 to 4320, --fps from 10 to 120") }
        let out = URL(fileURLWithPath: opt("out") ?? "film.mp4")
        var t0 = Date()
        let a = opt("from").flatMap(Double.init) ?? 0, b = opt("to").flatMap(Double.init)
        var q = p
        q.shots = p.shots.filter { $0.end > a - 1 && $0.start < (b ?? p.duration) + 1 }
        let bad = AssetStore.fetchAll(q) { n, t in if n % 20 == 0 || n == t { print("originals \(n)/\(t)  \(f(-t0.timeIntervalSinceNow, 1)) s") } }
        if !bad.isEmpty, !flag("force") { throw KlatkaError("\(bad.count) originals missing (--force renders previews instead):\n" + bad.joined(separator: "\n")) }
        t0 = Date()
        var last = 0
        try Exporter.run(p, to: out, from: a, to: b) { x in if Int(x * 10) > last { last = Int(x * 10); print("render \(last * 10)%  \(f(-t0.timeIntervalSinceNow, 1)) s") } }
        print("wrote \(out.path)")
    default:
        print("""
        Setting up
          klatka folders --host ADDRESS --port 22 --user NAME          folders with pictures on the NAS
          klatka setup --host ADDRESS --port 22 --user NAME --root /home/NAME/Photos --language en|de|pl
          klatka setup --root /Volumes/Photos                          photos in a folder this Mac can open
          klatka models                                                loads the models (about 1.4 GB, once)
          klatka songs                                                 loads a few free songs to begin with
          klatka places [use NUMBER]                                   your folders with photos; opens another one
          klatka index [--all]                                         reads names, dates and places of what is new
          klatka doctor                                                checks everything and says what is missing
        Making films without the app
          klatka analyze --from 2026-07-01 --to 2026-07-14
          klatka make --from 2026-07-01 --to 2026-07-14 --music song.mp3 --title "Summer" --out summer.klatka
                 --length 75     --late (skips the quiet start of the song)
          klatka change --project summer.klatka --out other.klatka [--opening behind|letters|simple|split|trace|beat|rewind] [--ending wall|prints|rewind|simple]
                 [--jump 12 --pieces 4 --ahead 2]  [--shorten 9 --to 1.2]  [--chapter 1 --renew video|photo|any | --move -1|1]
          klatka render --project summer.klatka --out summer.mp4
                 --height 480|720|1080|1440|2160 (the shorter side)     --fps 24|25|30|50|60
        """)
    }
} catch { print("error: \(error)"); exit(1) }
