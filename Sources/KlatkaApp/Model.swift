import AVFoundation
import Combine
import KlatkaCore
import SwiftUI
import UniformTypeIdentifiers

/// A film on disk, as shown in the list.
struct Film: Identifiable, Equatable {
    var id: URL { url }
    let url: URL, name: String, changed: Date, length: Double, shots: Int, cover: MediaItem?, coverAt: Double?
    static func == (a: Film, b: Film) -> Bool { a.url == b.url && a.changed == b.changed }
}

struct Suggestion: Identifiable { let id = UUID(); let title: String, sub: String; let from: Double, to: Double; let cover: MediaItem; let count: Int }

@MainActor final class Model: ObservableObject {
    enum Mode { case material, board, film }
    @Published var mode = Mode.material
    @Published var status = "Opening your library…"
    @Published var busy: (String, Double)?
    @Published var error: String?
    @Published var seeing = false

    // Library
    var catalog: Catalog?
    /// What films can be made of; `everything` also has what is kept out and what turned out to be documents.
    @Published var items: [MediaItem] = []
    @Published var everything: [MediaItem] = []
    @Published var out: Set<String> = []
    /// Pictures that came through a chat.
    @Published var chats: Set<String> = []
    /// Folders that were ever open, and the one that is.
    @Published var places: [Place] = []
    @Published var here: Place?
    /// Memory cards that are in the reader.
    @Published var cards: [URL] = []
    /// The card that is open has been taken out: only what has a copy on this Mac can still be used.
    @Published var offline = false
    var onMac: Set<String> = []
    /// So many files were not found the last time; perhaps a disk is missing, perhaps someone deleted them.
    @Published var missing = 0
    /// Counts up whenever another folder is opened: what comes back late from the old one is thrown away.
    var turn = 0
    var looking = TokenBox(), sights = TokenBox(), asked = Date.distantPast
    /// Pictures being looked at in the background.
    @Published var seeingNow: (Int, Int)?
    enum Page: String, CaseIterable { case folders = "Folders", files = "Files", films = "Films and music", storage = "Storage" }
    @Published var exploring: Page?
    @Published var suggestions: [Suggestion] = []
    @Published var albums: [(name: String, count: Int)] = []
    var analyses: [String: (Analysis, [Float])] = [:]

    // What goes into the film
    @Published var from = Date(timeIntervalSince1970: 0) { didSet { refilter() } }
    @Published var to = Date() { didSet { refilter() } }
    @Published var folders: Set<String> = [] { didSet { refilter() } }
    @Published var query = "" { didSet { searchSoon() } }
    @Published var shown: [MediaItem] = []
    @Published var must: Set<String> = []
    @Published var never: Set<String> = []
    private var hits: [String: Double]?

    // Brief
    @Published var brief = Brief()
    @Published var wholeSong = true
    @Published var seconds = 90.0
    @Published var format = "16:9"
    @Published var music: URL?
    @Published var songs: [URL] = []
    /// What Klatka heard in them, by file name.
    @Published var infos: [String: SongInfo] = [:]
    /// Free music that could be fetched.
    @Published var tracks: [Track] = []
    /// The bars of songs from the web that someone listened to, by address.
    @Published var heard: [String: [Float]] = [:]
    @Published var listing = false
    @Published var fetching: Set<String> = []
    /// The music browser is open, for the next film or for the one on screen.
    enum Browse { case next, film }
    @Published var browse: Browse? { didSet { if browse != nil { player.pause() } } }
    let listener = Listener()

    // Film
    @Published var project: Project? { didSet { player.project = project; autosave() } }
    /// Up to version 0.3 there was only this one. It is read once and never written again.
    static let lastFilm = Catalog.support.appendingPathComponent("last.kadr") // from the time before films had names
    static let filmFolder: URL = { let u = testing && !(elsewhere && Snapshot.value("--snapshot") != nil) ? FileManager.default.temporaryDirectory.appendingPathComponent("KlatkaTest-\(getpid())") : Catalog.support.appendingPathComponent("Films"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()
    @Published var films: [Film] = []
    /// Where the film on screen lives. Every change is saved there by itself.
    @Published var filmURL: URL? { didSet { if !Self.testing, !Self.elsewhere { UserDefaults.standard.set(filmURL?.path, forKey: "film") } } }
    static let testing = CommandLine.arguments.contains("--snapshot") || CommandLine.arguments.contains("--exercise")
    /// Started with a profile of its own (CFFIXED_USER_HOME). macOS doesn't keep the settings apart, so they are left alone.
    static let elsewhere = getenv("CFFIXED_USER_HOME") != nil
    private var saving: Task<Void, Never>?, dirty = false
    private func autosave() {
        saving?.cancel()
        guard dirty, let p = project, let u = filmURL else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700)); if Task.isCancelled { return }
            await Task.detached(priority: .utility) { try? p.save(u) }.value
            self?.dirty = false; self?.listFilms()
        }
    }
    /// Quitting right after a change must not lose it.
    func saveNow() { saving?.cancel(); if dirty, let p = project, let u = filmURL { try? p.save(u); dirty = false } }
    @Published var indexing: String?
    private var enough = TokenBox()
    func thatsEnough() { enough.stop = true }

    func reloaded(_ all: [MediaItem]) {
        // someone who looks at everything up to the last picture wants to see the new ones too
        let open = everything.isEmpty || to.timeIntervalSince1970 + Self.day >= (everything.last?.date ?? 0)
        everything = all; chats = Set(all.lazy.filter(\.fromChat).map(\.id))
        var n: [String: Int] = [:]
        for i in all { n[i.album, default: 0] += 1 }
        albums = n.map { ($0.key, $0.value) }.sorted { $0.0.localizedCompare($1.0) == .orderedAscending }
        if !folders.isSubset(of: n.keys) { folders.formIntersection(n.keys) }
        if open, let l = all.last, l.date > to.timeIntervalSince1970 { to = Date(timeIntervalSince1970: l.date) }
        settle()
    }
    /// Works out again which pictures can go into films.
    func settle() { items = everything.filter { !(analyses[$0.id]?.0.look.utility ?? false) && !out.contains($0.id) && (!offline || onMac.contains($0.id)) }; refilter() }
    /// The film on screen in a new state that nobody has to undo.
    func replace(_ p: Project) { dirty = true; project = p }
    func stopWork() { looking.stop = true; indexing = nil; stopSeeing(); fetchStop.stop = true; originals = nil; working = nil; listener.stop(); player.pause() }
    /// Puts the film away. It is saved.
    func close() { saveNow(); undo = []; redo = []; selected = nil; titleID = nil; project = nil; filmURL = nil; dirty = false; mode = .material; safe = nil }
    func clearLibrary() {
        turn += 1; catalog = nil; items = []; everything = []; shown = []; analyses = [:]; suggestions = []; albums = []; folders = []; out = []; chats = []; must = []; never = []; hits = nil; query = ""; missing = 0; offline = false
        status = "Opening \(here?.title ?? "your library")…"; asked = .distantPast
    }
    /// The shot the inspector shows; more can be chosen together with it.
    @Published var selected: Int? { didSet { if let i = selected { if !chosen.contains(i) { chosen = [i] }; titleID = nil } else { chosen = [] } } }
    @Published var chosen: Set<Int> = []
    @Published var titleID: UUID? { didSet { if titleID != nil, selected != nil { selected = nil } } }
    /// While a cut or the part of a clip is being changed: both sides of it are on screen.
    struct Trim: Equatable { var slip: Bool; var shot: Int; var was: Double; var now: Double; var beat: Bool; var gap: ClosedRange<Double>? }
    @Published var trim: Trim?
    @Published var zoom = 34.0
    @Published var skimming = true
    @Published var library = true
    @Published var guides = false
    @Published var theatre = false
    @Published var help = false
    /// When a shot gets shorter, a new picture takes the time instead of the shot next to it.
    @Published var filling = Model.kept("filling", [true, false]) ?? true { didSet { keep("filling", filling) } }
    /// The shot for which all of the material is on screen.
    @Published var replacing: Int? { didSet { if replacing != nil { player.pause() } } }
    /// Another beginning or ending is being made.
    @Published var trying: String?
    private var trial: (kind: String, base: Project, made: Project)?
    /// Which shots the storyboard and the timeline show; the others step back.
    @Published var only = Only.all
    /// How far a clip jumps ahead; nil goes by what is worth seeing, one to three seconds.
    @Published var ahead: Double?
    @Published var photos = true { didSet { refilter() } }
    @Published var videos = true { didSet { refilter() } }
    /// Pictures from chats, if there are any.
    @Published var fromChats = true { didSet { refilter() } }
    /// What happens in the background, in a few words.
    @Published var working: String?
    @Published var originals: (Int, Int)?
    /// About a film made from a card: may it come out, or is something still missing?
    @Published var safe: String?
    private var undo: [Project] = [], redo: [Project] = []
    let player = Player()
    private var bag = Set<AnyCancellable>()

    static let day: Double = 86400

    static weak var current: Model?
    init() {
        Self.current = self
        brief.title = ""
        player.onPlay = { [weak self] in self?.listener.pause() }
        listener.onPlay = { [weak self] in self?.player.pause() }
        if !Self.testing || CommandLine.arguments.contains("--cards") { watchCards() }
        if Setup.ready { leaveCard(); start() } else { settling = true }
    }
    /// The setup is on screen: at the first start, or because the photos are somewhere else now.
    @Published var settling = false
    /// Where the photos are, for sentences: "on the NAS", "in your folder".
    @Published var place = "on the NAS"
    func settled() { settling = false; stopWork(); if NASConfig.load().here.catalogue != here?.catalogue { close() }; clearLibrary(); start() }
    /// Klatka was closed with a card open that isn't there any more: start with the usual photos, unless the last film came from it.
    private func leaveCard() {
        let c = NASConfig.load(), h = c.here; guard h.card, !h.there, let q = c.places.first(where: { !$0.card }) else { return }
        if !Self.elsewhere, let s = UserDefaults.standard.string(forKey: "film"), let p = try? Project.load(URL(fileURLWithPath: s)), Place.of(p)?.catalogue == h.catalogue { return }
        var n = c.at(q); try? n.save(); NASPool.forget()
    }
    func start() {
        loadPlaces(); brief.language = FilmLanguage.standard
        loadSongs(); let turn = turn, card = here?.card == true
        offline = card && here?.there == false; onMac = offline ? Cards.here() : []
        let read = card && !offline && (!Self.testing || CommandLine.arguments.contains("--cards")), stop = TokenBox()
        if read { looking = stop; indexing = "Reading “\(here?.title ?? "the card")”…"; asked = Date() }
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let cat = try? Catalog() else { return }
            // a card is read before anything is shown, so nothing from last time turns up
            if read {
                var bad: String?
                do { _ = try Indexer.run(cat, progress: { n, k in Task { @MainActor in if self?.turn == turn, self?.catalog == nil { self?.indexing = "Reading \(n.formatted()) of \(k.formatted()) files" } } }, cancelled: { stop.stop }) } catch { bad = "\(error)" }
                let said = bad; await MainActor.run { if let self, self.turn == turn { self.indexing = nil; self.loadPlaces(); if let said { self.error = said } } }
            }
            let all = Importer.dedupe(cat.items())
            let an = cat.analyses()
            let out = cat.out()
            await self?.opened(cat, all, an, out, turn)
        }
    }

    private func opened(_ c: Catalog, _ all: [MediaItem], _ an: [String: (Analysis, [Float])], _ no: Set<String>, _ t: Int) {
        guard t == turn else { return }
        catalog = c; analyses = an; out = no
        if let l = all.last { to = Date(timeIntervalSince1970: l.date) }
        // start with the last year of material
        from = Date(timeIntervalSince1970: max(all.first?.date ?? 0, here?.card == true ? 0 : (all.last?.date ?? 0) - 365 * Self.day))
        reloaded(all)
        status = "\(all.count.formatted()) pictures and videos, \(all.count { an[$0.id] != nil }.formatted()) looked at"
        suggest()
        if let p = CommandLine.arguments.firstIndex(of: "--open").map({ CommandLine.arguments[$0 + 1] }) { open(URL(fileURLWithPath: p)) }
        else if let m = project?.material { adopt(m) } else if project == nil, t == 0 { reopen() }
        listFilms()
        if here?.card == true {
            if offline { status = "“\(here?.title ?? "")” is out. You see what is still on this Mac." }
            else { let few = all.filter { an[$0.id] == nil }; if !few.isEmpty, few.count <= 600, !Self.testing || CommandLine.arguments.contains("--cards") { see(few) } }
        } else if !Self.testing || CommandLine.arguments.contains("--check") { lookForNew(quiet: !all.isEmpty) }
        Task.detached(priority: .background) { Catalog.trimCache() }
    }

    /// Occasions among everything that has been looked at.
    func suggest() {
        let all = everything, an = analyses, t = turn
        let seen = all.filter { an[$0.id] != nil }, lang = brief.language
        Task.detached(priority: .utility) { [weak self] in
            var b = Brief(); b.language = lang
            let ev = Director(b).suggestions(seen, an)
            let s = ev.compactMap { e -> Suggestion? in
                guard let c = e.cands.filter({ !$0.isVideo && $0.item.aspect > 1 }).max(by: { $0.score < $1.score }) ?? e.cands.max(by: { $0.score < $1.score }) else { return nil }
                return Suggestion(title: e.title, sub: e.sub + " " + Date(timeIntervalSince1970: e.from).formatted(.dateTime.year()), from: e.from, to: e.to, cover: c.item, count: e.cands.count)
            }
            await MainActor.run { if self?.turn == t { self?.suggestions = s } }
        }
    }

    func loadSongs() {
        let d = Catalog.support.appendingPathComponent("Music")
        songs = ((try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? []).filter { ["mp3", "m4a", "wav", "flac", "aiff", "aac"].contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        if music == nil { music = songs.first { $0.lastPathComponent.contains("Enthusiast") } ?? songs.first }
        infos = Catalogue.infos()
        // songs it has never heard are listened to in the background
        let new = songs.filter { infos[$0.lastPathComponent]?.bars.isEmpty ?? true }
        hearing?.cancel()
        if !new.isEmpty { hearing = Task { for u in new { if Task.isCancelled { return }; if let i = await Task.detached(priority: .utility, operation: { Catalogue.listen(u) }).value { infos[u.lastPathComponent] = i } } } }
    }
    private var hearing: Task<Void, Never>?
    /// The list of free music: from this Mac at once, from the web when it is old or someone asks.
    func loadTracks(again: Bool = false) {
        if tracks.isEmpty { tracks = Self.mixed(Catalogue.saved()) }
        guard !listing, again || tracks.isEmpty || Catalogue.age > 30 * Self.day else { return }
        listing = true
        Task { let l = await Task.detached { await Catalogue.refresh() }.value; listing = false; if !l.isEmpty { tracks = Self.mixed(l) } }
    }
    /// Musicians take turns, so the first page isn't all by one of them.
    private static func mixed(_ l: [Track]) -> [Track] {
        var by = Dictionary(grouping: l, by: \.artist).mapValues { $0[...] }, r: [Track] = []; let names = by.keys.sorted()
        while r.count < l.count { for n in names { if let t = by[n]?.popFirst() { r.append(t) } } }
        return r
    }
    /// Someone listens to a song from the web: get its bars, unless they only skip through the list.
    func hear(_ u: URL?) async {
        guard let u, !u.isFileURL, let t = tracks.first(where: { URL(string: $0.url) == u }), heard[t.id] == nil else { return }
        try? await Task.sleep(for: .seconds(1.5)); guard !Task.isCancelled, listener.url == u else { return }
        if let b = await Task.detached(priority: .utility, operation: { await Catalogue.bars(t) }).value { heard[t.id] = b }
    }
    func fetch(_ t: Track, use: Bool) {
        guard fetching.insert(t.id).inserted else { return }
        Task {
            do { let u = try await Task.detached { try await Catalogue.fetch(t) }.value; loadSongs(); if use, browse != nil { choose(u) } }
            catch { self.error = "“\(t.title)” could not be loaded. \(error.localizedDescription)" }
            fetching.remove(t.id)
        }
    }
    /// The song someone picked in the browser: for the next film, or this film is cut again to it.
    func choose(_ u: URL) {
        let film = browse == .film; listener.stop(); browse = nil
        if film { change(song: u) } else { music = u }
    }
    func change(song u: URL) { guard let m = project?.material else { return }; adopt(m); music = u; make(again: true) }
    func anySong() {
        let l = songs.filter { $0 != music && (infos[$0.lastPathComponent]?.seconds ?? 100) > 45 }
        if let u = l.randomElement() { let play = listener.playing; music = u; if play { listener.play(u, from: infos[u.lastPathComponent]?.best ?? 0) } }
    }
    func addSong(_ u: URL) {
        let d = Catalog.support.appendingPathComponent("Music").appendingPathComponent(u.lastPathComponent)
        try? FileManager.default.createDirectory(at: d.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: d.path) { try? FileManager.default.copyItem(at: u, to: d) }
        loadSongs(); music = d
    }

    // MARK: Choosing material

    func use(_ s: Suggestion) {
        from = Date(timeIntervalSince1970: s.from); to = Date(timeIntervalSince1970: s.to); folders = []; query = ""
        brief.title = s.title; brief.subtitle = s.sub
    }

    private var inRange: [MediaItem] {
        let a = (from.timeIntervalSince1970 / Self.day).rounded(.down) * Self.day, b = ((to.timeIntervalSince1970 / Self.day).rounded(.down) + 1) * Self.day
        return items.filter { $0.date >= a && $0.date < b && (folders.isEmpty || folders.contains($0.album)) && ($0.kind == .photo ? photos : videos) && (fromChats || !chats.contains($0.id)) }
    }
    func refilter() {
        var r = inRange
        if let h = hits { r = r.filter { h[$0.id] != nil }.sorted { h[$0.id]! > h[$1.id]! } }
        shown = r
    }
    private var searchTask: Task<Void, Never>?
    private func searchSoon() {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.count < 2 { hits = nil; refilter(); return }
        let an = analyses
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return }
            let h = await Self.find(q, an)
            if Task.isCancelled { return }
            hits = h; refilter()
        }
    }
    /// Pictures that show what the words say, with how well they do.
    static func find(_ q: String, _ an: [String: (Analysis, [Float])]) async -> [String: Double] {
        await Task.detached(priority: .userInitiated) {
            guard let v = Sight.shared?.embed("a photo of " + q), !v.isEmpty else { return [:] }
            var r: [(String, Double)] = []
            for (id, x) in an where !x.1.isEmpty {
                var best = -1.0
                for k in stride(from: 0, to: x.1.count, by: Sight.size) where k + Sight.size <= x.1.count { best = max(best, Sight.dot(Array(x.1[k..<k + Sight.size]), v)) }
                r.append((id, best))
            }
            r.sort { $0.1 > $1.1 }
            let top = r.first?.1 ?? 0
            return Dictionary(uniqueKeysWithValues: r.prefix(400).filter { $0.1 > top - 0.043 })
        }.value
    }

    // MARK: Making the film

    /// `again`: a different cut of the film on screen, in the same file. Otherwise a new film.
    func make(surprise: Bool = false, again: Bool = false) {
        guard let cat = catalog, let song = music else { error = "Choose a song first: drop an audio file on the music box."; return }
        if surprise, let s = suggestions.randomElement() { use(s); brief.seed = .random(in: 1...999_999); brief.opening = .auto; brief.ending = .auto }
        player.pause(); listener.stop()
        let old = again ? stock(.film) : [], mine = (hits == nil ? inRange : shown) + (again ? own.filter { m in old.contains { $0.id == m.id } } : [])
        var b = brief
        b.must = must; b.never = never; b.length = wholeSong ? nil : seconds
        (b.width, b.height) = ["16:9": (3840, 2160), "9:16": (2160, 3840), "1:1": (2160, 2160), "4:5": (2160, 2700)][format] ?? (3840, 2160)
        let known = analyses, locked = again ? project : nil
        var mat = KlatkaCore.Material(from: from.timeIntervalSince1970, to: to.timeIntervalSince1970)
        mat.folders = folders.sorted(); mat.photos = photos; mat.videos = videos; mat.chats = fromChats; mat.brief = b
        let settings = mat
        busy = ("Looking through \(mine.count.formatted()) pictures and videos", 0)
        enough = TokenBox(); let stop = enough; stopSeeing()
        // the film before may still be getting its originals; the new one shouldn't have to queue behind them
        fetchStop.stop = true; originals = nil; working = nil
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                var an = known
                let new = mine.filter { an[$0.id] == nil }
                if !new.isEmpty {
                    Analyzer.run(new, catalog: cat, workers: 8) { n, t, name in Task { @MainActor in self?.seeing = true; self?.busy = ("Seeing \(t.formatted()) files for the first time · \(name)", Double(n) / Double(t)) } } cancelled: { stop.stop }
                    an.merge(cat.analyses(Set(new.map(\.id)))) { $1 }
                }
                await MainActor.run { self?.analyses = an; self?.seeing = false; self?.busy = ("Listening to the song", 1) }
                let mu = try MusicAnalyzer.analyze(song)
                await MainActor.run { self?.busy = ("Cutting", 1) }
                var p = try Director(b).direct(items: mine, analyses: an, music: mu, musicPath: song.path)
                // shots you locked stay where they were
                if let l = locked, l.musicPath == p.musicPath {
                    for s in l.shots where s.locked { if let i = p.shots.indices.min(by: { abs(p.shots[$0].start - s.start) < abs(p.shots[$1].start - s.start) }) { var q = s; q.start = p.shots[i].start; q.duration = p.shots[i].duration; q.chapter = p.shots[i].chapter; p.shots[i] = q } }
                }
                p.material = settings
                let done = p
                await MainActor.run { self?.busy = nil; self?.made(done, again: again) }
            } catch { await MainActor.run { self?.busy = nil; self?.error = "\(error)"; self?.fetchOriginals() } }
        }
    }

    func another() { if let m = project?.material { adopt(m) }; brief.seed = brief.seed &+ 1; make(again: true) }
    /// The same film with other choices (opening, pace, ending …); the seed stays, so most of it stays the same.
    func recut(_ change: (inout Brief) -> Void) { if let m = project?.material { adopt(m) }; change(&brief); make(again: true) }

    /// The same film with the choices that are in the panel now.
    func apply(another: Bool = false) { let b = brief; recut { let s = $0.seed; $0 = b; $0.seed = another ? s &+ 1 : s } }

    private func made(_ p: Project, again: Bool) {
        player.pause()
        if !again || filmURL == nil {
            undo = []; redo = []; project = nil
            filmURL = Self.freeName(p.title.isEmpty ? "Film" : p.title)
        }
        show(p); dirty = true; autosave()
    }

    private func show(_ p: Project) {
        if let old = project { undo.append(old) }
        redo = []
        selected = nil; titleID = nil; replacing = nil; only = .all; trial = nil; project = p; mode = .film
        player.seek(0)
        if player.view == nil || zoom > 60 { zoom = 34 }
        fetchOriginals()
    }

    /// Puts the settings a film was made with back into the panels.
    func adopt(_ m: KlatkaCore.Material) {
        from = Date(timeIntervalSince1970: m.from); to = Date(timeIntervalSince1970: m.to); folders = Set(m.folders); photos = m.photos; videos = m.videos; fromChats = m.chats ?? true
        let seed = brief.seed
        brief = m.brief; brief.seed = max(seed, m.brief.seed); must = m.brief.must; never = m.brief.never
        wholeSong = m.brief.length == nil; if let l = m.brief.length { seconds = l }
        let shape = Double(m.brief.width) / Double(m.brief.height)
        let shapes: [(Double, String)] = [(16.0 / 9, "16:9"), (9.0 / 16, "9:16"), (1, "1:1"), (0.8, "4:5")]
        format = shapes.min { abs($0.0 - shape) < abs($1.0 - shape) }!.1
        if let s = project?.musicPath, FileManager.default.fileExists(atPath: s) { music = URL(fileURLWithPath: s) }
        query = ""
    }

    // MARK: Films

    static func freeName(_ n: String) -> URL {
        let clean = n.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        // films of version 2 end in .kadr and appear in the same list
        func taken(_ n: String) -> Bool { ["klatka", "kadr"].contains { FileManager.default.fileExists(atPath: filmFolder.appendingPathComponent(n + "." + $0).path) } }
        var name = clean, k = 2
        while taken(name) { name = "\(clean) \(k)"; k += 1 }
        return filmFolder.appendingPathComponent(name + ".klatka")
    }
    /// The film that was open last time; the single film of an older version moves into the folder first.
    private func reopen() {
        let fm = FileManager.default
        if !Self.elsewhere, let s = UserDefaults.standard.string(forKey: "film") ?? UserDefaults(suiteName: "local.kadr")?.string(forKey: "film"), fm.fileExists(atPath: s) {
            // only if it was made from the folder that is open now
            let u = URL(fileURLWithPath: s); if let p = try? Project.load(u), let q = Place.of(p), q.catalogue != here?.catalogue { return }
            open(u); return
        }
        guard !Self.testing, let old = try? Data(contentsOf: Self.lastFilm), let p = try? Project.load(Self.lastFilm) else { return }
        let have = ((try? fm.contentsOfDirectory(at: Self.filmFolder, includingPropertiesForKeys: nil)) ?? []).first { (try? Data(contentsOf: $0)) == old }
        let u = have ?? Self.freeName(p.title.isEmpty ? "Film" : p.title)
        if have == nil { try? old.write(to: u) }
        open(u)
    }
    func listFilms() {
        Task.detached(priority: .utility) { [weak self] in
            let fm = FileManager.default
            let l = ((try? fm.contentsOfDirectory(at: Self.filmFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []).filter { ["klatka", "kadr"].contains($0.pathExtension) }.compactMap { u -> Film? in
                // always the same spelling of a path, or the open film would not be recognised
                let u = Self.filmFolder.appendingPathComponent(u.lastPathComponent)
                guard let p = try? Project.load(u) else { return nil }
                let d = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                // the opening picture is its poster, or the most beautiful one after a lettered opening
                let c = (p.shots.first { $0.single } ?? p.shots.first)?.cells.first
                return Film(url: u, name: u.deletingPathExtension().lastPathComponent, changed: d, length: p.duration, shots: p.shots.count, cover: c?.item, coverAt: c?.item.kind == .video ? c?.sourceIn : nil)
            }.sorted { $0.changed > $1.changed }
            await MainActor.run { if self?.films != l { self?.films = l } }
        }
    }
    func rename(_ f: Film, _ n: String) {
        let t = n.trimmingCharacters(in: .whitespaces); guard !t.isEmpty, t != f.name else { return }
        saveNow(); let u = Self.freeName(t)
        do { try FileManager.default.moveItem(at: f.url, to: u); if filmURL == f.url { filmURL = u } } catch { self.error = "\(error)" }
        listFilms()
    }
    func duplicate(_ f: Film) { saveNow(); try? FileManager.default.copyItem(at: f.url, to: Self.freeName(f.name)); listFilms() }
    /// Into the Trash, so it can be brought back.
    func discard(_ f: Film) {
        if filmURL == f.url { saving?.cancel(); player.pause(); filmURL = nil; undo = []; redo = []; selected = nil; titleID = nil; project = nil; mode = .material }
        try? FileManager.default.trashItem(at: f.url, resultingItemURL: nil); listFilms()
    }

    private static let fetching = DispatchQueue(label: "klatka.originals", qos: .utility)
    private var fetchStop = TokenBox()
    /// Gets everything in full quality, one film state after the other: a newer one replaces the older.
    func fetchOriginals() {
        guard let p = project else { return }
        fetchStop.stop = true; let stop = TokenBox(); fetchStop = stop
        originals = (0, 1); safe = nil
        // its own thread: downloads block, and must not take the places of everything else
        Self.fetching.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            if stop.stop { return }
            func show(_ f: @escaping @MainActor (Model) -> Void) { DispatchQueue.main.async { MainActor.assumeIsolated { if !stop.stop, let self { f(self) } } } }
            let bad = AssetStore.fetchAll(p, progress: { n, t in show { $0.originals = n == t ? nil : (n, t) } }, cancelled: { stop.stop })
            let card = Place.of(p).flatMap { $0.card ? $0 : nil }
            show { m in
                m.originals = nil; m.player.upgraded()
                m.safe = card.map { c in bad.isEmpty ? (c.there ? "Everything is on this Mac, “\(c.title)” can come out" : nil) : "\(bad.count) originals are missing. Connect “\(c.title)” to get them" } ?? nil
            }
            // then take the pictures apart that will move in depth, while nobody is watching the film
            var seen = Set<String>()
            let deep = p.shots.flatMap { s in s.cells.filter { $0.item.kind == .photo && $0.burst.isEmpty && ($0.parallax > 0 || p.titles.contains { t in t.behind && t.start < s.end && t.end > s.start }) }.map(\.item) }
            let todo = deep.filter { seen.insert($0.id).inserted && Cutout.info($0) == nil }
            for (n, m) in todo.enumerated() {
                while !stop.stop, DispatchQueue.main.sync(execute: { MainActor.assumeIsolated { self?.player.playing == true || self?.exporting != nil } }) { usleep(500_000) }
                if stop.stop { return }
                show { $0.working = "Preparing depth, \(n + 1) of \(todo.count)" }
                Cutout.prepare(m)
            }
            show { $0.working = nil; if !todo.isEmpty { $0.player.view?.dirty() } }
        }
    }

    // MARK: Editing

    func edit(_ change: (inout Project) -> Void) {
        guard var p = project else { return }
        undo.append(p); if undo.count > 100 { undo.removeFirst() }
        redo = []; dirty = true
        change(&p); project = p
    }
    /// Continuous changes (sliders) share one undo step.
    func nudge(_ change: (inout Project) -> Void) { guard var p = project else { return }; dirty = true; change(&p); project = p }
    func mark() { if let p = project { undo.append(p); if undo.count > 100 { undo.removeFirst() }; redo = [] } }
    var canUndo: Bool { !undo.isEmpty }
    var canRedo: Bool { !redo.isEmpty }
    func undoLast() { guard let p = undo.popLast(), let c = project else { return }; redo.append(c); restore(p) }
    func redoLast() { guard let p = redo.popLast(), let c = project else { return }; undo.append(c); restore(p) }
    private func restore(_ p: Project) { dirty = true; let k = selected; project = p; selected = k.flatMap { p.shots.indices.contains($0) ? $0 : nil }; fetchOriginals() }

    // --- choosing
    func select(_ i: Int, extend: Bool = false, toggle: Bool = false) {
        if extend, let a = selected { let r = Set(min(a, i)...max(a, i)); chosen = r } else if toggle, let a = selected {
            if chosen.contains(i), chosen.count > 1 { chosen.remove(i); if a == i { let k = chosen; selected = k.min(); chosen = k } } else { chosen.insert(i) }
        } else { chosen = [i]; selected = i }
    }
    func selectAll() { guard let p = project else { return }; if selected == nil { selected = 0 }; chosen = Set(p.shots.indices) }
    /// Applies a change to every chosen shot, as one step.
    func each(_ f: @escaping (inout Shot) -> Void) { let k = chosen; edit { p in for i in k where p.shots.indices.contains(i) { f(&p.shots[i]) } } }

    // --- pictures
    func item(_ id: String) -> MediaItem? { items.first { $0.id == id } ?? project?.bench.joined().first { $0.id == id } }
    private func recast(_ p: inout Project, _ i: Int, _ m: MediaItem, at: Double? = nil) {
        let old = p.shots[i].item, c = p.shots[i].chapter
        Director.recast(&p, shot: i, with: m, analysis: analyses[m.id], at: at)
        if p.bench.indices.contains(c) { p.bench[c].removeAll { $0.id == m.id }; if old.id != m.id, !p.bench[c].contains(where: { $0.id == old.id }) { p.bench[c].append(old) } }
    }
    func swap(_ i: Int, _ m: MediaItem, at: Double? = nil) {
        guard project?.shots.indices.contains(i) == true else { return }
        edit { recast(&$0, i, m, at: at) }; selected = i; fetchOriginals()
    }
    /// The next picture the director had in reserve; pressing again goes on through all of them.
    func next(_ i: Int, back: Bool = false) {
        guard let p = project, p.shots.indices.contains(i), p.bench.indices.contains(p.shots[i].chapter), let m = back ? p.bench[p.shots[i].chapter].last : p.bench[p.shots[i].chapter].first else { return }
        edit { p in
            let old = p.shots[i].item, c = p.shots[i].chapter
            Director.recast(&p, shot: i, with: m, analysis: analyses[m.id])
            p.bench[c].removeAll { $0.id == m.id || $0.id == old.id }; if back { p.bench[c].insert(old, at: 0) } else { p.bench[c].append(old) }
        }
        fetchOriginals()
    }
    /// A new picture between two others: it gets half of the time of the shot it is dropped on.
    func insert(_ m: MediaItem, at i: Int, after: Bool) {
        guard let p = project, p.shots.indices.contains(i), let x = middle(p, i) else { return }
        edit { p in cut(&p, i, x); recast(&p, after ? i + 1 : i, m); p.shots[after ? i + 1 : i].why = "you put this in" }
        selected = after ? i + 1 : i; fetchOriginals()
    }

    // --- order
    /// What is in a shot moves, the rhythm stays: start, length, transition and chapter belong to the place in the song.
    private func fill(_ slot: Shot, _ c: Shot) -> Shot { var n = c; n.start = slot.start; n.duration = slot.duration; n.transition = slot.transition; n.chapter = slot.chapter; n.pulses = slot.pulses; return n }
    func exchange(_ a: Int, _ b: Int) {
        guard a != b else { return }
        edit { p in let x = p.shots[a], y = p.shots[b]; p.shots[a] = fill(x, y); p.shots[b] = fill(y, x) }
        selected = b; fetchOriginals()
    }
    func moveShot(_ a: Int, to b: Int) {
        guard a != b, let p = project, p.shots.indices.contains(a), p.shots.indices.contains(b) else { return }
        edit { p in
            let slots = p.shots; var order = Array(slots.indices); order.remove(at: a); order.insert(a, at: b)
            for (k, o) in order.enumerated() where k != o { p.shots[k] = fill(slots[k], slots[o]) }
        }
        selected = b; fetchOriginals()
    }

    // --- time
    func beat(_ t: Double) -> Double { ((project?.music?.beats.min { abs($0 - t) < abs($1 - t) } ?? t) * (project?.fps ?? 30)).rounded() / (project?.fps ?? 30) }
    /// Moves the cut between shot i-1 and i, onto the next beat unless `free`.
    func moveCut(_ i: Int, to t: Double, free: Bool = false) {
        guard let p = project, i > 0, i < p.shots.count else { return }
        let x = free ? (t * p.fps).rounded() / p.fps : beat(t), lo = p.shots[i - 1].start + 0.3, hi = p.shots[i].end - 0.3
        guard x > lo, x < hi, abs(x - p.shots[i].start) > 0.001 else { return }
        nudge { p in p.shots[i].duration = p.shots[i].end - x; p.shots[i].start = x; p.shots[i - 1].duration = x - p.shots[i - 1].start }
        if trim != nil { trim!.now = x; trim!.beat = !free }
    }
    /// Another part of the same clip, in the same place of the film.
    func slip(_ i: Int, to s: Double) {
        nudge { p in guard p.shots.indices.contains(i) else { return }; let c = p.shots[i].cells[0], used = c.sourceTime(p.shots[i].duration, p.shots[i].duration) - c.sourceIn
            p.shots[i].cells[0].sourceIn = max(0, min(max(0, c.item.duration - used - 0.05), s)) }
        if trim != nil, let c = project?.shots[i].cells[0] { trim!.now = c.sourceIn }
    }
    func removeChosen() {
        let k = chosen.sorted(by: >); guard !k.isEmpty, let n = project?.shots.count, k.count < n else { return }
        edit { p in for i in k { take(&p, i) } }
        chosen = []; selected = nil
    }
    func remove(_ i: Int) { edit { take(&$0, i) }; selected = nil }
    private func take(_ p: inout Project, _ i: Int) {
        defer { if p.shots.indices.contains(max(0, i - 1)) { p.shots[max(0, i - 1)].stretch() } }
        guard p.shots.count > 1, p.shots.indices.contains(i) else { return }
        let s = p.shots.remove(at: i)
        // a flight into the letters needs the letters
        if s.layout == .letters, p.shots.indices.contains(i), p.shots[i].transition.kind == .into { p.shots[i].transition = Transition() }
        if i > 0 { p.shots[i - 1].duration += s.duration } else { p.shots[0].start = 0; p.shots[0].duration += s.duration }
    }

    // --- how long a shot lasts
    /// Anything shorter isn't worth a picture of its own.
    static let least = 0.4
    /// Whether the time a shot gives up goes to a new picture. A picture that already fills such a gap just gets longer.
    func fills(_ p: Project, next k: Int, gap: Double) -> Bool { filling && gap >= Self.least && !(p.shots.indices.contains(k) && p.shots[k].why.lowercased() == Director.filler) }
    /// A new picture in the time that shot `i` gives up at one end.
    private func room(_ p: Project, _ t: Double, _ i: Int, front: Bool) -> (Project, Int)? {
        var q = p; let c = p.shots[i].chapter
        for s in [stock(.chapter, c), stock(.film)] { if let k = Director.make(room: t, &q, shot: i, front: front, items: s, analyses: analyses) { return (q, k) } }
        return nil
    }
    func setLength(_ i: Int, _ d: Double) {
        guard let p = project, p.shots.count > 1, p.shots.indices.contains(i) else { return }
        let s = p.shots[i], d = max(0.3, (d * p.fps).rounded() / p.fps), last = i == p.shots.count - 1
        if d < s.duration - 0.01 {
            let gap = s.duration - d, t = last ? s.start + gap : s.start + d, k = last ? i - 1 : i + 1
            if fills(p, next: k, gap: gap), let (q, n) = room(p, t, i, front: last) { edit { $0 = q }; selected = n <= i ? i + 1 : i; fetchOriginals(); return }
            edit { q in
                q.shots[i].duration = d; if last { q.shots[i].start = t } else { q.shots[k].start = t }
                q.shots[k].duration += gap; q.shots[i].settle(); q.shots[k].stretch()
            }
        } else if d > s.duration + 0.01 {
            // takes its time from what follows (the last one: from what comes before); a shot that would be left with nothing goes
            edit { q in
                if last {
                    var i = i, t = q.shots[i].end - d
                    while i > 1, q.shots[i - 1].start > t - 0.3, !q.shots[i - 1].locked { q.shots.remove(at: i - 1); i -= 1 }
                    t = max(t, q.shots[i - 1].start + 0.3); let end = q.shots[i].start + q.shots[i].duration
                    q.shots[i - 1].duration = t - q.shots[i - 1].start; q.shots[i].start = t; q.shots[i].duration = end - t; q.shots[i - 1].settle(); q.shots[i].stretch()
                } else {
                    var t = q.shots[i].start + d
                    while i + 2 < q.shots.count, q.shots[i + 1].end < t + 0.3, !q.shots[i + 1].locked { q.shots.remove(at: i + 1) }
                    t = min(t, q.shots[i + 1].end - 0.3); let end = q.shots[i + 1].end
                    q.shots[i].duration = t - q.shots[i].start; q.shots[i + 1].start = t; q.shots[i + 1].duration = end - t; q.shots[i].stretch(); q.shots[i + 1].settle()
                }
            }
            selected = min(i, project!.shots.count - 1)
        }
        fetchOriginals()
    }
    /// How long a shot would be with its end on a beat further on or back.
    func length(_ i: Int, beats n: Int) -> Double? {
        guard let p = project, let b = p.music?.beats, !b.isEmpty, p.shots.indices.contains(i) else { return nil }
        let s = p.shots[i], last = i == p.shots.count - 1, edge = last ? s.start : s.end
        guard let k = b.indices.min(by: { abs(b[$0] - edge) < abs(b[$1] - edge) }) else { return nil }
        // not quite on a beat: the first step goes to the next one
        let off = b[k] - edge, j = last ? k - n : k + n, m = abs(off) > 0.06 && (off > 0) == (last ? n < 0 : n > 0) ? (last ? j + n.signum() : j - n.signum()) : j
        guard b.indices.contains(m) else { return nil }
        let d = last ? s.end - b[m] : b[m] - s.start; return d > 0.25 ? d : nil
    }
    func longer(_ i: Int, beats n: Int) { if let d = length(i, beats: n) { setLength(i, d) } }
    /// A cut was let go after dragging. `left`: the shot before it was held by its end, otherwise the one after it by its beginning.
    func settleCut(_ i: Int, left: Bool, plain: Bool) {
        guard let base = undo.last, let now = project, base.shots.count == now.shots.count, now.shots.indices.contains(i), i > 0 else { return }
        let a = base.shots[i].start, b = now.shots[i].start
        if !plain, left ? b < a : b > a, fills(base, next: left ? i : i - 1, gap: abs(b - a)), let (q, k) = room(base, b, left ? i - 1 : i, front: !left) { replace(q); selected = k; return }
        nudge { $0.shots[i].settle(); $0.shots[i - 1].settle(); $0.shots[i].stretch(); $0.shots[i - 1].stretch() }
    }

    // --- looking only at photos or only at videos
    enum Only: String, CaseIterable { case all = "All", photos = "Photos", videos = "Videos", locked = "Locked" }
    func shows(_ s: Shot) -> Bool { switch only { case .all: true; case .photos: !s.film; case .videos: s.film; case .locked: s.locked } }
    func chooseShown() { guard let p = project else { return }; let k = p.shots.indices.filter { shows(p.shots[$0]) }; guard let f = k.first else { return }; selected = f; chosen = Set(k) }

    // --- one clip that jumps ahead
    func leap(_ i: Int, _ n: Int) {
        guard var p = project, p.shots.indices.contains(i) else { return }
        let a = Director.join(&p, shot: i)
        if n > 1, !Director.leap(&p, shot: a, pieces: n, ahead: ahead, analyses: analyses) { error = "This clip is too short to jump \(n - 1) \(n == 2 ? "time" : "times"), or the shot is. Try fewer pieces or a longer shot."; return }
        edit { $0 = p }; selected = a; player.seek(p.shots[a].start); fetchOriginals()
    }

    /// Pictures of a film from a card that was emptied since then. They exist only as copies, and can still be used in this film.
    var own: [MediaItem] {
        guard here?.card == true, let p = project else { return [] }
        var seen = Set(everything.map(\.id)); let l = p.shots.flatMap { $0.cells.flatMap { [$0.item] + $0.burst } }.filter { seen.insert($0.id).inserted }
        if l.isEmpty { return [] }; let have = Cards.here(); return l.filter { have.contains($0.id) }
    }
    // --- everything a film could be made of
    enum Scope: String, CaseIterable { case chapter = "Chapter", film = "Film", all = "Library" }
    /// The material of this chapter, of the time the film is about, or of the whole folder.
    func stock(_ s: Scope, _ chapter: Int? = nil) -> [MediaItem] {
        guard let p = project, s != .all else { return items }
        if s == .chapter, let c = chapter { guard let d = Director.days(p, chapter: c) else { return [] }; return stock(.film).filter { d.contains($0.date) } }
        if let m = p.material {
            let a = (m.from / Self.day).rounded(.down) * Self.day, b = ((m.to / Self.day).rounded(.down) + 1) * Self.day, f = Set(m.folders)
            return (items + own).filter { $0.date >= a && $0.date < b && (f.isEmpty || f.contains($0.album)) && (m.chats ?? true || !chats.contains($0.id)) }
        }
        let d = p.shots.flatMap { $0.cells.map(\.item.date) }; guard let a = d.min(), let b = d.max() else { return [] }
        return items.filter { $0.date >= a - Self.day && $0.date <= b + Self.day }
    }
    /// What could take the place of a shot, the best first.
    func fits(_ i: Int, _ s: Scope, _ kind: MediaKind?) async -> [Fit] {
        guard let p = project, p.shots.indices.contains(i) else { return [] }
        let l = stock(s, p.shots[i].chapter), an = analyses
        return await Task.detached(priority: .userInitiated) { Director.fitting(p, shot: i, items: l, analyses: an, kind: kind) }.value
    }
    /// Gives half the time of a shot to the picture that suits best after it.
    func add(after i: Int) {
        guard let p = project, p.shots.indices.contains(i), let x = middle(p, i), let (q, k) = room(p, x, i, front: false) else { error = "This shot is too short to share its time, or there is nothing new to show."; return }
        edit { $0 = q }; selected = k; fetchOriginals()
    }
    /// Other pictures for some shots; with a kind, only for those of the other kind.
    func renew(_ which: [Int], _ kind: MediaKind?) {
        guard var p = project, let f = which.first else { return }
        let c = Set(which.map { p.shots[$0].chapter }), near = c.count == 1 ? stock(.chapter, p.shots[f].chapter) : [], keep = chosen, first = selected
        var n = near.isEmpty ? 0 : Director.renew(&p, shots: which, items: near, analyses: analyses, kind: kind)
        if n == 0 { n = Director.renew(&p, shots: which, items: stock(.film), analyses: analyses, kind: kind) }
        guard n > 0 else { error = kind == .video ? "There are no more videos from this time that aren't in the film yet." : "Nothing here can be changed: the shots are locked, are made of several pictures, or there is nothing else."; return }
        edit { $0 = p }; if let first { selected = first; chosen = keep }; fetchOriginals()
    }
    func move(chapter c: Int, by n: Int) { guard var p = project, Director.move(&p, chapter: c, by: n) else { return }; edit { $0 = p }; selected = nil; fetchOriginals() }

    // --- beginning and ending
    func begin(_ w: Opening) {
        attempt("begin", [.behind, .trace].contains(w) ? "Cutting people out. The first time can take half a minute." : "Making “\(w.title)”") { try Director.reopen(&$0, as: w, items: $1, analyses: $2) } then: { m in
            m.brief.opening = w; if let p = m.project, let t = p.titles.first(where: { $0.style == .hero }), let i = p.shotIndex(at: t.start + 0.05) { if m.selected != nil { m.selected = i }; m.player.seek(p.shots[i].start) } }
    }
    func finish(_ e: Ending) {
        attempt("end", "Making “\(e.title)”") { try Director.end(&$0, as: e, items: $1, analyses: $2) } then: { m in
            m.brief.ending = e; m.brief.wall = e != .simple; if let p = m.project { if m.selected != nil { m.selected = p.shots.count - 1 }; m.player.seek(max(0, p.shots.last!.start - (e == .simple ? 4 : 1))) } }
    }
    /// Tries something that may take a moment. Whoever looks at one way after the other always starts from the same film.
    private func attempt(_ kind: String, _ say: String, _ f: @escaping @Sendable (inout Project, [MediaItem], Director.Seen) throws -> Void, then: @escaping (Model) -> Void) {
        guard let now = project, trying == nil else { return }
        func same(_ a: Project, _ b: Project) -> Bool { a.shots == b.shots && a.titles == b.titles }
        let base = trial.flatMap { $0.kind == kind && same($0.made, now) ? $0.base : nil } ?? now
        // whatever is being fetched in the background waits until this is done
        fetchStop.stop = true; originals = nil; working = nil
        player.pause(); trying = say; let l = stock(.film), an = analyses
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { var p = base; try f(&p, l, an); return p } }.value
            trying = nil
            // whoever changed something in the meantime keeps that
            guard let p = project, same(p, now) else { fetchOriginals(); return }
            switch r {
            case .success(var q):
                q.look = now.look; q.design = now.design; q.musicGain = now.musicGain; q.effects = now.effects
                trial = (kind, base, q); edit { $0 = q }; then(self); fetchOriginals(); player.play()
            case .failure(let e): error = "\(e)"; fetchOriginals()
            }
        }
    }
    private func middle(_ p: Project, _ i: Int) -> Double? {
        let s = p.shots[i], x = beat(s.start + s.duration / 2)
        if x > s.start + 0.25, x < s.end - 0.25 { return x }
        let y = ((s.start + s.duration / 2) * p.fps).rounded() / p.fps
        return s.duration > 0.6 ? y : nil
    }
    private func cut(_ p: inout Project, _ i: Int, _ x: Double) {
        var a = p.shots[i], b = a
        b.id = UUID(); b.start = x; b.duration = a.end - x; b.transition = Transition(); b.sound = 0; b.why = "split by you"
        for k in b.cells.indices {
            let c = a.cells[k], t = x - a.start
            if c.play == .backward {      // runs from the end to the beginning: the second half is the earlier part of the clip
                a.cells[k].sourceIn = c.sourceTime(t, a.duration)
            } else { b.cells[k].sourceIn = c.sourceTime(t, a.duration); b.cells[k].play = .forward; if c.play == .boomerang { a.cells[k].play = .forward } }
            b.cells[k].delay = 0
        }
        b.pop = nil; if let q = a.pop, q > x - a.start - 0.2 { a.pop = nil }
        // the camera move goes on through the split
        for k in a.cells.indices { let u = (x - a.start) / a.duration, f = Framing.lerp(a.cells[k].from, a.cells[k].to, u); a.cells[k].to = f; b.cells[k].from = f }
        a.duration = x - a.start; a.pulses.removeAll { $0.time > a.duration }; b.pulses = []
        p.shots[i] = a; p.shots.insert(b, at: i + 1)
    }
    func split(at t: Double) {
        guard let p = project, let i = p.shotIndex(at: t) else { return }
        let x = beat(t), s = p.shots[i]
        guard s.single || s.layout == .trio || s.layout == .duo, x > s.start + 0.3, x < s.end - 0.3 else { return }
        edit { cut(&$0, i, x) }
        selected = i + 1
    }
    func transition(_ i: Int, _ k: TransitionKind) {
        let d: Double = [.cut: 0, .dissolve: 0.8, .whip: 0.5, .push: 0.6, .depth: 1.1, .leak: 1.2, .dip: 1.2, .flash: 0.6, .focus: 1.0, .into: 0.95, .slide: 0.65, .tiles: 0.9, .strips: 0.8, .aperture: 0.9, .spin: 0.65, .glass: 1.2, .split: 1.0][k] ?? 0
        let all = chosen.contains(i) && chosen.count > 1 ? chosen : [i]
        edit { p in for i in all where p.shots.indices.contains(i) && i > 0 && p.shots[i].transition.kind != k { p.shots[i].transition.kind = k; p.shots[i].transition.duration = min(d, min(p.shots[i].duration, p.shots[i - 1].duration) * 0.8) } }
    }

    /// Panels, prints, a gallery, or one picture again.
    func reshape(_ i: Int, _ l: ShotLayout) {
        guard var p = project, p.shots.indices.contains(i), p.shots[i].layout != l else { return }
        if l == .duo || l == .trio {
            guard Director.beside(&p, shot: i, as: l, analyses: analyses) else { error = "This chapter has no other upright pictures that go with it."; return }
            edit { $0 = p }; selected = i; player.seek(p.shots[i].start); fetchOriginals(); return
        }
        if l == .whole || (l == .full && Director.odd(p.shots[i].item, p.aspect)) { stand(i, l, p.shots[i].stand ?? Stand()); return }
        guard Director.reshape(&p, shot: i, into: l, analyses: analyses) else { error = "This chapter has too few other pictures or too little time for that. Try it on a longer shot."; return }
        edit { $0 = p }; selected = i; player.seek(p.shots[i].start); fetchOriginals()
    }
    /// How an upright picture stands in a wide film.
    func stand(_ i: Int, _ l: ShotLayout, _ s: Stand) {
        guard var p = project, p.shots.indices.contains(i) else { return }
        Director.stand(&p, shot: i, as: l, s, analyses: analyses); edit { $0 = p }; selected = i; player.seek(p.shots[i].start); fetchOriginals()
    }
    func play(_ i: Int, _ k: Play) { edit { p in if let m = p.music, p.shots.indices.contains(i) { Director.play(&p.shots[i], k, m, fps: p.fps) } }; fetchOriginals() }
    func pop(_ i: Int, _ on: Bool) { edit { p in if let m = p.music, p.shots.indices.contains(i) { p.shots[i].pop = on ? Director.popTime(p.shots[i], m, fps: p.fps) : nil } }; if on { player.seek(project!.shots[i].start) } }
    func motion(_ id: UUID, _ k: TitleMotion) {
        mark(); title(id) { [m = project?.music] t in t.motion = k; t.steps = k == .beat ? m.map { Director.steps(t, $0) } ?? [] : [] }
        if let t = project?.titles.first(where: { $0.id == id }) { player.seek(max(0, t.start - 0.4)); player.play() }
    }

    func toggleLoop() {
        if player.loop != nil { player.loop = nil; return }
        guard let p = project else { return }
        let k = chosen.sorted()
        if let a = k.first, let b = k.last, p.shots.indices.contains(b) { player.loop = p.shots[a].start...p.shots[b].end } else if let i = p.shotIndex(at: player.now) { player.loop = p.shots[i].start...p.shots[i].end }
    }
    /// The whole film in the width of the timeline.
    func fit() { guard let p = project, let w = player.view?.window?.frame.width else { return }; zoom = min(260, max(4, (w - 60) / max(1, p.duration))) }
    func rename(chapter c: Int, _ n: String) {
        nudge { p in
            guard p.chapters.indices.contains(c) else { return }
            let old = p.chapters[c].title; p.chapters[c].title = n
            // its title in the film follows, unless someone has already written something else there
            for k in p.titles.indices where p.titles[k].style == .chapter && p.titles[k].text == old && p.titles[k].start >= p.chapters[c].from - 0.5 && p.titles[k].start < p.chapters[c].to { p.titles[k].text = n }
        }
    }

    // --- titles
    func title(_ id: UUID, _ f: @escaping (inout Title) -> Void) { nudge { p in if let k = p.titles.firstIndex(where: { $0.id == id }) { f(&p.titles[k]) } } }
    func addTitle(at t: Double) {
        guard let p = project else { return }
        let x = Title(text: "New title", start: t, duration: min(3.5, max(1, p.duration - t)))
        edit { $0.titles.append(x); $0.titles.sort { $0.start < $1.start } }
        titleID = x.id
    }
    func removeTitle(_ id: UUID) { edit { $0.titles.removeAll { $0.id == id } }; titleID = nil }

    // MARK: Files

    func open(_ u: URL) {
        do {
            var p = try Project.load(u)
            if let c = catalog { let m = c.moved(); if !m.isEmpty { p.follow(m) { c.item($0) } } }
            saveNow(); undo = []; redo = []; project = nil; dirty = false
            // a file from elsewhere stays as it is; changes go to a copy among the films
            if u.deletingLastPathComponent().resolvingSymlinksInPath().path == Self.filmFolder.resolvingSymlinksInPath().path { filmURL = Self.filmFolder.appendingPathComponent(u.lastPathComponent) }
            else { let c = Self.freeName(u.deletingPathExtension().lastPathComponent); try? FileManager.default.copyItem(at: u, to: c); filmURL = c }
            show(p); if let m = p.material { adopt(m) }
            followFilm(p)
        } catch { self.error = "Cannot open \(u.lastPathComponent): \(error)" }
    }
    func openPanel() {
        let o = NSOpenPanel(); o.allowedContentTypes = ["klatka", "kadr"].compactMap { UTType(filenameExtension: $0) } + [.json]
        if o.runModal() == .OK, let u = o.url { open(u) }
    }
    func save() {
        guard let p = project else { return }
        let s = NSSavePanel(); s.message = "Klatka saves your films by itself. This writes a copy somewhere else."; s.nameFieldStringValue = (p.title.isEmpty ? "Film" : p.title) + ".klatka"
        if s.runModal() == .OK, let u = s.url { do { try p.save(u) } catch { self.error = "\(error)" } }
    }
    @Published var exporting: Double?
    private var stopExport = TokenBox()
    @Published var choosingExport = false
    @Published var exportHeight = Model.kept("exportHeight", Exporter.heights) ?? 2160 { didSet { keep("exportHeight", exportHeight) } }
    @Published var exportRate = Model.kept("exportRate", Exporter.rates) ?? 30 { didSet { keep("exportRate", exportRate) } }
    private static func kept<T: Equatable>(_ k: String, _ all: [T]) -> T? { testing || elsewhere ? nil : (UserDefaults.standard.object(forKey: k) as? T).flatMap { all.contains($0) ? $0 : nil } }
    private func keep(_ k: String, _ v: Any) { if !Self.testing, !Self.elsewhere { UserDefaults.standard.set(v, forKey: k) } }
    func export() {
        guard let own = project else { return }
        choosingExport = false
        let p = own.sized(exportHeight, fps: exportRate)
        // a small copy doesn't replace the big one by accident
        let kind = (exportHeight == 2160 ? "" : " \(exportHeight)p") + (exportRate == own.fps ? "" : " \(Int(exportRate)) fps")
        let s = NSSavePanel(); s.allowedContentTypes = [.mpeg4Movie]; s.nameFieldStringValue = (p.title.isEmpty ? "Film" : p.title) + kind + ".mp4"
        s.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        guard s.runModal() == .OK, let u = s.url else { return }
        player.pause(); exporting = 0; stopExport = TokenBox()
        let stop = stopExport, film = p
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let bad = AssetStore.fetchAll(film, progress: { n, t in Task { @MainActor in self?.exporting = 0.25 * Double(n) / Double(t) } }, cancelled: { stop.stop })
                if !bad.isEmpty, !stop.stop { throw KlatkaError("\(bad.count) originals could not be read, so nothing was exported.\n" + (bad.first ?? "")) }
                try Exporter.run(film, to: u, progress: { x in Task { @MainActor in self?.exporting = 0.25 + 0.75 * x } }, cancelled: { stop.stop })
                await MainActor.run { self?.exporting = nil; if !stop.stop { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
            } catch { await MainActor.run { self?.exporting = nil; self?.error = "\(error)" } }
        }
    }
    func cancelExport() { stopExport.stop = true }
}

final class TokenBox: @unchecked Sendable { var stop = false }

// MARK: - Playback

/// The sound card is the clock; the picture follows it.
@MainActor final class Player: ObservableObject {
    @Published private(set) var playing = false
    @Published private(set) var time = 0.0
    private let engine = AVAudioEngine(), node = AVAudioPlayerNode()
    private let fmt = AVAudioFormat(standardFormatWithSampleRate: Mixer.rate, channels: 2)!
    private var mix: AVAudioPCMBuffer?
    private var base = 0.0
    private var ticker: Timer?
    private var mixTask: Task<Void, Never>?
    private var signature = ""
    /// For the self-test: what really leaves the player.
    func record(_ f: @escaping @Sendable ([Float]) -> Void) {
        node.installTap(onBus: 0, bufferSize: 4096, format: fmt) { b, _ in f(Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))) }
    }
    weak var view: FilmView? { didSet { view?.player = self; if let p = project { view?.show(p) } } }

    /// True while the soundtrack is being put together and nothing can be heard yet.
    @Published private(set) var preparing = false
    /// Play was pressed before the soundtrack was there.
    @Published private var eager = false
    /// What the soundtrack in memory was made for.
    private struct Heard: Equatable { var song = "", edits: [MusicEdit] = [], length = 0.0, voices: Set<String> = [] }
    private var heard = Heard()

    var project: Project? {
        didSet {
            guard let p = project else { silence(); signature = ""; return }
            view?.show(p)
            if let l = loop, l.upperBound > p.duration + 0.01 { loop = nil }
            // only remix when something audible changed
            let moves = p.effects > 0 ? p.shots.filter { $0.transition.kind != .cut || $0.layout != .full || $0.pop != nil || $0.cells[0].play == .stutter }.map { "\($0.start)\($0.layout)\($0.transition.kind)\($0.transition.duration)\($0.mark)\($0.pop ?? 0)\($0.tiles.count)\($0.cells[0].play)" }.joined() : ""
            let voices = p.shots.filter { $0.sound > 0 }.map { "\($0.start)\($0.duration)\($0.cells[0].item.id)\($0.cells[0].sourceIn)\($0.cells[0].play)\($0.sound)" }
            let s = (p.musicPath ?? "") + "\(p.musicEdits)\(p.duration)\(p.musicGain)\(p.effects)" + moves + voices.joined()
            guard s != signature else { return }
            signature = s
            // Another song, or other people talking: never let the old soundtrack run on under the new pictures.
            let new = Heard(song: p.musicPath ?? "", edits: p.musicEdits, length: p.duration, voices: Set(p.shots.filter { $0.sound > 0 }.map(\.cells[0].item.id)))
            if new.song != heard.song || new.edits != heard.edits || abs(new.length - heard.length) > 0.01 || new.voices.symmetricDifference(heard.voices).count > 2 { silence() }
            heard = new; remix()
        }
    }
    /// Forgets the soundtrack; if the film was running it goes on as soon as the new one is there.
    private func silence() {
        let again = playing && shuttle == 1 || eager && project != nil
        pause(); mix = nil; mixTask?.cancel(); eager = again; preparing = false
    }

    var muted: Bool { get { engine.mainMixerNode.outputVolume == 0 } set { engine.mainMixerNode.outputVolume = newValue ? 0 : 1 } }
    init() { engine.attach(node); engine.connect(node, to: engine.mainMixerNode, format: fmt) }

    /// There is a soundtrack to play.
    var ready: Bool { mix != nil }
    /// Mixing blocks its thread while it reads the song, so it stays away from the few threads that Swift's tasks share: a dozen quick edits
    /// used to occupy all of them, and then the decoder had none left to finish on. One at a time, and only the newest. Fetching voices has its own line.
    private static let mixing = [DispatchQueue(label: "klatka.mix", qos: .userInitiated), DispatchQueue(label: "klatka.mix.fetch", qos: .userInitiated)]
    private var mixStop = TokenBox()
    private func remix() {
        mixTask?.cancel(); mixStop.stop = true; let stop = TokenBox(); mixStop = stop
        guard let p = project else { return }
        let fmt = fmt; preparing = mix == nil
        mixTask = Task { [weak self] in
            if self?.mix != nil { try? await Task.sleep(for: .milliseconds(150)) }
            // First with what is on this Mac, so there is something to hear at once. Voices still on the NAS follow.
            for wait in [false, true] {
                if Task.isCancelled { return }
                let r: (AVAudioPCMBuffer, Int)? = await withCheckedContinuation { done in Self.mixing[wait ? 1 : 0].async { done.resume(returning: {
                    if stop.stop { return nil }
                    var missing = 0
                    guard let m = try? Mixer.mix(p, final: false, wait: wait, missing: &missing), let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(m[0].count)) else { return nil }
                    b.frameLength = b.frameCapacity
                    for c in 0..<2 { m[c].withUnsafeBufferPointer { b.floatChannelData![c].update(from: $0.baseAddress!, count: m[c].count) } }
                    return (b, missing)
                }()) } }
                guard !Task.isCancelled, let self else { return }
                self.preparing = false
                guard let r else { return }
                self.mix = r.0
                if self.playing, self.shuttle == 1 { let t = self.now; self.pause(); self.seek(t); self.play() } else if self.eager { self.play() }
                if r.1 == 0 { return }
            }
        }
    }
    func upgraded() { view?.upgraded(); signature = ""; if let p = project { project = p } }

    /// The mouse hovers over the timeline: this moment is on screen, the playhead stays where it is.
    var skim: Double? { didSet { if skim != oldValue { view?.dirty() } } }
    var shown: Double { playing ? now : skim ?? now }
    /// Plays this part again and again.
    @Published var loop: ClosedRange<Double>?
    /// Faster than normal, or backwards: without sound.
    @Published private(set) var shuttle = 1.0
    private var since = 0.0

    var now: Double {
        if playing, shuttle != 1 { return max(0, min(project?.duration ?? 0, base + (CACurrentMediaTime() - since) * shuttle)) }
        guard playing, let l = node.lastRenderTime, let t = node.playerTime(forNodeTime: l) else { return base }
        return base + max(0, Double(t.sampleTime) / t.sampleRate - engine.outputNode.presentationLatency)
    }
    /// L plays, again L faster; J backwards; the same key twice doubles the speed.
    func run(_ dir: Double) {
        // pressed twice while the soundtrack is still being made: faster needs no sound, so it can start
        let v = playing && shuttle * dir > 0 ? min(8, abs(shuttle) * 2) : dir > 0 && waiting ? 2 : 1
        pause(); if dir > 0, v == 1 { play(); return }
        skim = nil; shuttle = dir * v; since = CACurrentMediaTime(); playing = true; tick()
    }
    func play() {
        guard let p = project, !playing else { return }
        skim = nil; shuttle = 1
        if let l = loop, !(l.lowerBound - 0.01...l.upperBound - 0.05).contains(base) { base = l.lowerBound }
        if base >= p.duration - 0.05 { base = 0 }
        guard let m = mix else { eager = true; return }
        eager = false; onPlay?()
        if !engine.isRunning { try? engine.start() }
        let s = AVAudioFramePosition(base * Mixer.rate), n = AVAudioFrameCount(max(0, Int64(m.frameLength) - s))
        guard n > 0, let part = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: n) else { return }
        part.frameLength = n
        for c in 0..<2 { part.floatChannelData![c].update(from: m.floatChannelData![c] + Int(s), count: Int(n)) }
        node.stop(); node.scheduleBuffer(part); node.play()
        playing = true; tick()
    }
    private func tick() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated {
            guard let self, let p = self.project else { return }
            let t = self.now
            self.time = min(t, p.duration)
            if let l = self.loop, self.shuttle == 1, t >= l.upperBound - 0.01 { self.pause(); self.base = l.lowerBound; self.play(); return }
            if t >= p.duration || (self.shuttle < 0 && t <= 0) { self.pause() }
        } }
    }
    func pause() {
        eager = false // also takes back a play that was still waiting for the soundtrack
        guard playing else { return }
        base = now; time = base; playing = false; shuttle = 1; node.stop(); ticker?.invalidate(); ticker = nil
    }
    func toggle() { if playing { pause() } else if eager { eager = false } else { play() } }
    /// Play was pressed and starts as soon as it can.
    var waiting: Bool { eager && mix == nil }
    /// Something else that makes sound has to stop now.
    var onPlay: (() -> Void)?
    func seek(_ t: Double) {
        let was = playing && shuttle == 1
        if playing { pause() }
        skim = nil
        base = max(0, min(t, project?.duration ?? 0)); time = base
        view?.dirty()
        if was { play() }
    }
    /// One picture forwards or back.
    func step(_ n: Double) { let f = project?.fps ?? 30; seek(((now * f).rounded() + n) / f + 0.0001) }
}
