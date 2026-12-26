import Foundation

public enum Mood: String, Codable, CaseIterable, Sendable, Identifiable {
    case happy, playful, warm, calm, dreamy, epic, groovy, reflective
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

/// A piece of music someone allows everyone to use.
public struct Track: Codable, Hashable, Identifiable, Sendable {
    public var url: String, title: String, artist: String, page: String
    /// "CC BY 4.0", "CC0"
    public var licence: String
    public var seconds: Double, moods: [Mood]
    public var about = "", bpm: Double?, voices = false
    public var id: String { url }
    /// The line a published film has to show.
    public var credit: String { "“\(title)” by \(artist), \(page)" + (licence == "CC0" ? "" : ", licensed under \(licence)") }
    public var file: String { "\(artist) - \(title)".components(separatedBy: CharacterSet(charactersIn: "/:\\?*\"<>|")).joined(separator: " ").trimmingCharacters(in: .whitespaces) + ".mp3" }
}

/// What Klatka knows about a song on this Mac after listening to it.
public struct SongInfo: Codable, Hashable, Sendable {
    public init() {}
    public var bpm = 0.0, seconds = 0.0, energy = 0.0, steady = 0.0, valence = 0.0
    /// Where the song opens up: the best place to start a preview.
    public var best = 0.0
    /// 160 bars for the little picture.
    public var bars: [Float] = []
    public var moods: [Mood] = []
    public var credit: String?
}

/// Free music from three places that need no account. Only the list is loaded; a song is fetched when someone wants it.
public enum Catalogue {
    static var file: URL { Catalog.support.appendingPathComponent("free-music.json") }
    public static var songs: URL { Catalog.support.appendingPathComponent("Music") }
    static let agent = "Klatka/2.0"

    /// The list from last time, or the one that came with the app.
    public static func saved() -> [Track] { [file, Bundled.file("free-music.json")].lazy.compactMap { $0 }.compactMap { try? JSONDecoder().decode([Track].self, from: Data(contentsOf: $0)) }.first { !$0.isEmpty }?.map(tidy) ?? [] }
    /// A small mixed collection for the first films.
    static let starter = ["Upbeat Forever", "Life in Motion", "Wanderlust", "Clear Skies", "Echoes Of Home", "Caught In The Beat", "Carefree", "Life of Riley", "Day Bird", "Night Owl", "Beachfront Celebration", "Red Hair, Blue Sky"]
    public static func start(progress: @escaping @Sendable (Int, Int) -> Void) async {
        let l = saved().filter { starter.contains($0.title) }; var n = 0; progress(0, l.count)
        await withTaskGroup(of: Void.self) { g in
            for (i, t) in l.enumerated() { if i >= 3 { await g.next(); n += 1; progress(n, l.count) }; g.addTask { _ = try? await fetch(t) } }
            for await _ in g { n += 1; progress(n, l.count) }
        }
    }
    /// File names pretending to be titles.
    private static func tidy(_ t: Track) -> Track {
        var t = t
        for x in ["\\s*\\(ID \\d+\\)", "^danosongs\\.com-", "\\s*-?\\s*\\[?www\\.[^ ]+\\]?"] { t.title = t.title.replacingOccurrences(of: x, with: "", options: [.regularExpression, .caseInsensitive]) }
        return t
    }
    public static var age: TimeInterval { -(((try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date) ?? .distantPast).timeIntervalSinceNow }

    private static func get(_ s: String) async throws -> Data {
        guard let u = URL(string: s) else { throw KlatkaError("Bad address \(s)") }
        var r = URLRequest(url: u, timeoutInterval: 40); r.setValue(agent, forHTTPHeaderField: "User-Agent")
        let (d, a) = try await URLSession.shared.data(for: r)
        guard (a as? HTTPURLResponse)?.statusCode == 200 else { throw KlatkaError("\(u.host ?? s) did not answer") }
        return d
    }

    /// Loads all lists again. A place that doesn't answer keeps what was known from it.
    public static func refresh() async -> [Track] {
        let old = saved()
        async let a = try? buckley(), b = try? macleod(), c = archive()
        func keep(_ n: [Track]?, _ mine: (Track) -> Bool) -> [Track] { n?.isEmpty == false ? n! : old.filter(mine) }
        let (x, y, z) = await (a, b, c)
        var r = keep(x) { $0.url.contains("scottbuckley") } + keep(y) { $0.url.contains("incompetech") } + keep(z) { $0.url.contains("archive.org") }
        var seen = Set<String>(); r = r.filter { seen.insert($0.artist + $0.title).inserted }
        if !r.isEmpty { try? JSONEncoder().encode(r).write(to: file, options: .atomic) }
        return r.map(tidy)
    }

    /// Songs on their way here. Listening to one and choosing it a moment later loads it once, not twice.
    private actor Arriving {
        private var tasks: [String: Task<URL, Error>] = [:]
        /// The song in the temporary folder, which macOS clears by itself.
        func song(_ t: Track) async throws -> URL {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("klatka-heard"), u = dir.appendingPathComponent(t.file)
            if FileManager.default.fileExists(atPath: u.path) { return u }
            let task = tasks[t.id] ?? Task {
                let d = try await Catalogue.get(t.url)
                // an error page is not a song
                guard d.count > 200_000, d.starts(with: Data("ID3".utf8)) || (d[0] == 0xFF && d[1] & 0xE0 == 0xE0) else { throw KlatkaError("“\(t.title)” could not be loaded") }
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true); try d.write(to: u, options: .atomic)
                return u
            }
            tasks[t.id] = task; defer { tasks[t.id] = nil }
            return try await task.value
        }
    }
    private static let arriving = Arriving()

    /// The bars of a song that isn't in the music folder. It has to come here for that: a stream only shows what was already played.
    public static func bars(_ t: Track) async -> [Float]? {
        guard let u = try? await arriving.song(t), let x = try? AudioFile.decode(u, rate: 8000, channels: 1).first, x.count > 8000 else { return nil }
        return bars(stride(from: 0, to: x.count, by: 400).map { a in x[a..<min(x.count, a + 400)].reduce(0) { max($0, abs($1)) } })
    }
    /// 160 bars from however many values there are, the loudest is 1.
    private static func bars(_ w: [Float]) -> [Float] {
        let n = 160, b = (0..<n).map { k in w[min(w.count - 1, k * w.count / n)..<max(min(w.count, (k + 1) * w.count / n), min(w.count, k * w.count / n + 1))].max() ?? 0 }
        let top = max(0.01, b.max() ?? 1); return b.map { ($0 / top * 100).rounded() / 100 }
    }

    /// Fetches a song into the music folder and remembers whom to thank.
    public static func fetch(_ t: Track) async throws -> URL {
        let out = songs.appendingPathComponent(t.file)
        if !FileManager.default.fileExists(atPath: out.path) {
            try FileManager.default.createDirectory(at: songs, withIntermediateDirectories: true)
            try Data(contentsOf: await arriving.song(t)).write(to: out, options: .atomic)
        }
        var i = infos()[out.lastPathComponent] ?? SongInfo(); i.credit = t.credit; i.moods = t.moods; remember(out, i)
        return out
    }

    // MARK: Places

    private static func plain(_ h: String) -> String {
        var s = h.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        for (a, b) in [("&#8217;", "’"), ("&#8216;", "‘"), ("&#8211;", "–"), ("&#8220;", "“"), ("&#8221;", "”"), ("&#8230;", "…"), ("&amp;", "&"), ("&nbsp;", " "), ("&#038;", "&")] { s = s.replacingOccurrences(of: a, with: b) }
        return s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }

    /// Scott Buckley: cinematic, orchestral, very well made.
    private static func buckley() async throws -> [Track] {
        struct P: Decodable { struct R: Decodable { var rendered: String }; var title: R, link: String, content: R, class_list: [String]
            enum K: String, CodingKey { case title, link, content, class_list }
            init(from d: Decoder) throws { let c = try d.container(keyedBy: K.self); title = try c.decode(R.self, forKey: .title); link = try c.decode(String.self, forKey: .link); content = try c.decode(R.self, forKey: .content)
                class_list = (try? c.decode([String].self, forKey: .class_list)) ?? Array(((try? c.decode([String: String].self, forKey: .class_list)) ?? [:]).values) } }
        let map: [String: Mood] = ["uplifting": .happy, "happy": .happy, "fun": .happy, "excited": .happy, "blissful": .happy, "inspirational": .epic, "playful": .playful, "innocent": .playful, "comedic": .playful, "peaceful": .calm, "calm": .calm, "relaxed": .calm, "thoughtful": .reflective, "bittersweet": .reflective,
                                   "melancholy": .reflective, "emotional": .reflective, "reflective": .reflective, "contemplative": .reflective, "sad": .reflective, "romantic": .warm, "dreamy": .dreamy, "spiritual": .dreamy, "epic": .epic, "adventurous": .epic, "heroic": .epic, "driving": .epic, "grandiose": .epic]
        let dark: Set = ["dark", "sinister", "brooding", "militaristic", "mysterious", "tense", "ominous", "aggressive", "halloween"]
        var r: [Track] = []
        for page in 1...4 {
            guard let d = try? await get("https://www.scottbuckley.com.au/library/wp-json/wp/v2/posts?per_page=100&page=\(page)&_fields=title,link,class_list,content"), let l = try? JSONDecoder().decode([P].self, from: d), !l.isEmpty else { break }
            for p in l {
                guard let m = p.content.rendered.range(of: "https://[^\"\\s]+\\.mp3", options: .regularExpression) else { continue }
                let words = p.class_list.map { $0.split(separator: "-").dropFirst().first.map(String.init) ?? "" }
                if words.contains(where: dark.contains) { continue }
                var moods = Array(Set(words.compactMap { map[$0] })); if moods.isEmpty { moods = [.reflective] }
                let text = plain(p.content.rendered), about = text.components(separatedBy: " Download ").first ?? ""
                r.append(Track(url: String(p.content.rendered[m]), title: plain(p.title.rendered), artist: "Scott Buckley", page: p.link, licence: "CC BY 4.0", seconds: 0, moods: moods.sorted { $0.rawValue < $1.rawValue }, about: String(about.prefix(220)), voices: false))
            }
            if l.count < 100 { break }
        }
        return r
    }

    /// Kevin MacLeod: a bit of everything, with tempo and character for each piece.
    private static func macleod() async throws -> [Track] {
        struct P: Decodable { var title: String, filename: String, length: String?, bpm: String?, description: String?, feel: String?, instruments: String? }
        let map: [String: Mood] = ["Bright": .happy, "Uplifting": .happy, "Bouncy": .playful, "Humorous": .playful, "Grooving": .groovy, "Calming": .calm, "Relaxed": .calm, "Epic": .epic, "Driving": .epic, "Somber": .reflective, "Mystical": .dreamy]
        let dark: Set = ["Dark", "Eerie", "Unnerving", "Suspenseful", "Aggressive", "Mysterious", "Intense", "Action"]
        return try JSONDecoder().decode([P].self, from: await get("https://incompetech.com/music/royalty-free/pieces.json")).compactMap { p in
            let feel = (p.feel ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }, moods = Array(Set(feel.compactMap { map[$0] })).sorted { $0.rawValue < $1.rawValue }
            let t = (p.length ?? "").split(separator: ":").compactMap { Double($0) }.reduce(0) { $0 * 60 + $1 }
            guard !moods.isEmpty, !feel.contains(where: dark.contains), t >= 45, t <= 480, let f = p.filename.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
            return Track(url: "https://incompetech.com/music/royalty-free/mp3-royaltyfree/\(f)", title: p.title, artist: "Kevin MacLeod", page: "https://incompetech.com", licence: "CC BY 4.0", seconds: t, moods: moods,
                         about: [(p.description ?? "").trimmingCharacters(in: .whitespaces), p.instruments ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), bpm: p.bpm.flatMap(Double.init), voices: (p.instruments ?? "").localizedCaseInsensitiveContains("vocal"))
        }
    }

    /// Albums on the Internet Archive, put there by the artists or their labels, chosen for family films.
    static let albums: [(String, String, String, [Mood], Bool)] = [
        ("BrokeForFreeLayers", "Broke For Free", "CC BY 3.0", [.groovy, .warm], false), ("Directionless_EP-8295", "Broke For Free", "CC BY 3.0", [.groovy, .warm], false), ("Slam_Funk-7603", "Broke For Free", "CC BY 3.0", [.groovy], false),
        ("ChrisZabriskieDirectToVideo", "Chris Zabriskie", "CC BY 3.0", [.dreamy, .calm], false), ("ChrisZabriskieIAmAManWhoWillFightForYour", "Chris Zabriskie", "CC BY 3.0", [.reflective, .calm], false),
        ("Audionautix_Acoustic-9870", "Jason Shaw", "CC BY 3.0", [.warm, .happy], false), ("Audionautix_Tech_Urban_Dance-9869", "Jason Shaw", "CC BY 3.0", [.groovy], false),
        ("Monplaisir-RelaxingUkulele", "Monplaisir", "CC0", [.warm, .calm], false), ("Komiku-Poupis_incredible_adventures", "Komiku", "CC0", [.playful], false), ("Komiku-ItsTimeForAdventureVol2", "Komiku", "CC0", [.playful, .epic], false),
        ("Komiku-TaleOnTheLate", "Komiku", "CC0", [.playful, .dreamy], false), ("komiku-animal-summer-music-camp", "Komiku", "CC0", [.playful, .happy], false),
        ("loyalty-freak-music-lofi-ambient-songs", "Loyalty Freak Music", "CC0", [.calm, .dreamy], false), ("JoshWoodward-TheShadeFromOurTrees", "Josh Woodward", "CC BY 4.0", [.warm, .reflective], true), ("Crawford_Street-17897", "Josh Woodward", "CC BY 4.0", [.warm, .reflective], true),
        ("The_Simple_Life_Part_2_1667-16369", "Josh Woodward", "CC BY 4.0", [.warm, .happy], true), ("JoshWoodwardSelection", "Josh Woodward", "CC BY 3.0", [.warm], true),
        ("jamendo-160714", "Blue Dot Sessions", "CC BY 3.0", [.warm, .reflective], false), ("jamendo-160773", "Blue Dot Sessions", "CC BY 3.0", [.calm, .dreamy], false), ("jamendo-160716", "Blue Dot Sessions", "CC BY 3.0", [.warm, .calm], false),
        ("ArtOfGardensInstrumental", "Dan-O", "CC BY 3.0", [.warm], false), ("jamendo-602837", "Lobo Loco", "CC BY 3.0", [.groovy, .warm], false), ("TheBlackDot", "Rolemusic", "CC BY 4.0", [.groovy, .playful], false),
    ]
    private static func archive() async -> [Track]? {
        struct M: Decodable { struct F: Decodable { var name: String, format: String?, title: String?, length: String?, track: String? }; struct I: Decodable { var licenseurl: String? }; var files: [F], metadata: I }
        return await withTaskGroup(of: [Track].self) { g in
            for (n, a) in albums.enumerated() { g.addTask {
                try? await Task.sleep(for: .milliseconds(n * 120))        // not all at once
                guard let d = try? await get("https://archive.org/metadata/\(a.0)"), let m = try? JSONDecoder().decode(M.self, from: d) else { return [] }
                // only if the album still says so itself
                guard let l = m.metadata.licenseurl, l.contains("/by/") || l.contains("zero") else { return [] }
                var seen = Set<String>()
                return m.files.filter { ($0.format ?? "").contains("MP3") && $0.name.hasSuffix(".mp3") && !$0.name.contains("_64kb") && !$0.name.contains("sample") }.compactMap { f in
                    let p = (f.length ?? "").split(separator: ":").compactMap { Double($0) }, t = p.reduce(0) { $0 * 60 + $1 }
                    var name = f.title ?? ((f.name as NSString).lastPathComponent as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ")
                    for cut in [a.1 + " - ", "- "] { if let r = name.range(of: cut) { name = String(name[r.upperBound...]) } }
                    name = name.replacingOccurrences(of: "^[0-9]{1,2}[ .-]+", with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
                    guard t >= 60, t <= 480, !name.isEmpty, seen.insert(name).inserted, let u = f.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
                    return Track(url: "https://archive.org/download/\(a.0)/\(u)", title: name, artist: a.1, page: "https://archive.org/details/\(a.0)", licence: a.2, seconds: t, moods: a.3, voices: a.4 && !name.localizedCaseInsensitiveContains("instrumental"))
                }
            } }
            return await g.reduce(into: []) { $0 += $1 }
        }
    }

    // MARK: Songs on this Mac

    private static let lock = NSLock()
    private static var infoFile: URL { songs.appendingPathComponent(".songs.json") }
    nonisolated(unsafe) private static var known: [String: SongInfo]?
    public static func infos() -> [String: SongInfo] {
        lock.lock(); defer { lock.unlock() }
        if known == nil { known = (try? JSONDecoder().decode([String: SongInfo].self, from: Data(contentsOf: infoFile))) ?? [:] }
        return known!
    }
    static func remember(_ u: URL, _ i: SongInfo) {
        _ = infos(); lock.lock(); defer { lock.unlock() }
        known![u.lastPathComponent] = i; try? JSONEncoder().encode(known!).write(to: infoFile, options: .atomic)
    }
    /// Listens to a song once and keeps what matters.
    public static func listen(_ u: URL) -> SongInfo? {
        var i = infos()[u.lastPathComponent] ?? SongInfo(); if !i.bars.isEmpty { return i }
        guard let a = try? MusicAnalyzer.analyze(u), a.duration > 1 else { return nil }
        i.bpm = a.bpm; i.seconds = a.duration; i.steady = a.beatConfidence; i.valence = a.valence; i.energy = a.sections.reduce(0) { $0 + $1.energy * ($1.end - $1.start) } / a.duration
        i.best = max(0, min(a.duration * 0.8, a.drop - 4))
        i.bars = bars(a.waveform)
        if i.moods.isEmpty { i.moods = i.steady > 0.5 ? (i.bpm > 112 ? [.happy, .groovy] : [.warm, .groovy]) : i.valence > 0 ? [.calm, .warm] : [.reflective, .dreamy] }
        remember(u, i); return i
    }
}
