import CoreGraphics
import Foundation

public enum FilmLanguage: String, Codable, CaseIterable, Sendable {
    case pl, en, de
    public var title: String { switch self { case .pl: "Polski"; case .en: "English"; case .de: "Deutsch" } }
    var locale: Locale { Locale(identifier: rawValue) }
    /// Chosen in the setup, otherwise the language of this Mac.
    public static var standard: FilmLanguage { NASConfig.saved()?.language ?? Locale.preferredLanguages.lazy.compactMap { FilmLanguage(rawValue: String($0.prefix(2))) }.first ?? .en }
}

public struct Brief: Codable, Sendable, Equatable {
    public var title = ""
    public var subtitle = ""
    public var width = 3840, height = 2160
    public var fps = 30.0
    /// Wanted length in seconds; nil plays the whole song.
    public var length: Double?
    /// Leaves out the quiet beginning of the song.
    public var late = false
    public var look = "Portra"
    /// 0 calm … 1 hectic, 0.5 follows the music.
    public var pace = 0.5
    public var seed: UInt64 = 1
    public var language = FilmLanguage.standard
    public var chapterTitles = true
    public var originalSound = true
    /// Items that must appear, and items that must not.
    public var must: Set<String> = []
    public var never: Set<String> = []
    public var design = TitleDesign.classic
    public var opening = Opening.auto
    /// End on a wall of all the film's pictures.
    public var wall = true
    /// Quiet whooshes and hits under transitions and titles, 0…1.
    public var effects = 0.5
    /// 0 plain cuts … 1 panels, prints, maps and tricks with time at every turn.
    public var flair = 0.65
    public var ending = Ending.auto
    /// Pictures, days and places, counted, under the last title.
    public var numbers = true
    /// Upright pictures in a wide film, and the other way round.
    public var upright = Upright.auto
    /// How much of the film should be moving pictures, 0…1, as far as there are any. Also how freely one clip is used several times.
    public var video = 0.6
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self); let z = Brief()
        title = c.or(.title, z.title); subtitle = c.or(.subtitle, z.subtitle); width = c.or(.width, z.width); height = c.or(.height, z.height); fps = c.or(.fps, z.fps)
        length = c.or(.length, nil); late = c.or(.late, false); look = c.or(.look, z.look); pace = c.or(.pace, z.pace); seed = c.or(.seed, z.seed); language = c.or(.language, z.language)
        chapterTitles = c.or(.chapterTitles, true); originalSound = c.or(.originalSound, true); must = c.or(.must, []); never = c.or(.never, [])
        design = c.or(.design, z.design); opening = c.or(.opening, z.opening); wall = c.or(.wall, true); effects = c.or(.effects, z.effects)
        flair = c.or(.flair, z.flair); ending = c.or(.ending, z.ending); numbers = c.or(.numbers, z.numbers); upright = c.or(.upright, z.upright); video = c.or(.video, z.video)
    }
}

/// How the film's name appears.
public enum Opening: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto, behind, letters, simple, split, trace, beat, rewind
    public var id: String { rawValue }
    public var title: String { switch self { case .auto: "Automatic"; case .behind: "Behind people"; case .letters: "Moments in the letters"; case .simple: "On the picture"
        case .split: "The picture parts"; case .trace: "Letters draw themselves"; case .beat: "Letters on the beat"; case .rewind: "Time runs back to the first day" } }
}

struct SeededRNG: RandomNumberGenerator {
    var s: UInt64
    init(_ x: UInt64) { s = x &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s &* 0x2545F4914F6CDD1D }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

/// Something that can fill a slot in the film.
public struct Candidate: Sendable {
    public var item: MediaItem
    public var look: Look
    public var emb: [Float]
    public var date: Double
    public var score = 0.0
    /// How lively the content is, 0…1
    public var energy = 0.3
    public var scenic = 0.0, joy = 0.0, tender = 0.0
    /// Video: the best second, and what surrounds it.
    public var at = 0.0
    public var motion = 0.0, shake = 0.0, panX = 0.0
    public var sound: String?
    public var soundLevel = 0.0
    /// The place itself can be heard: waves, a street, voices, but no wind and no other music.
    public var ambient = false
    public var burst: [MediaItem] = []
    /// Two more portraits for a triptych.
    public var mates: [Candidate] = []
    /// Video: everything that was seen in it, second by second.
    public var around: [VideoMoment] = []
    /// Video: seconds that must not be shown, because they are private or show nothing.
    public var shun: [Double] = []
    public var isVideo: Bool { item.kind == .video }
    /// 0 wide, 1 medium, 2 close
    var size: Int { let a = look.faces.first?.area ?? 0; return a > 0.035 ? 2 : a > 0.0035 || (look.people > 0 && look.focus.h > 0.3) ? 1 : 0 }
}

public struct Event: Sendable {
    public var from: Double, to: Double
    public var cands: [Candidate]
    public var weight = 0.0
    public var title = "", sub = ""
}

public final class Director {
    public let brief: Brief
    var rng: SeededRNG
    public internal(set) var log: [String] = []

    /// How upright pictures were shown so far, and on which side. They have dice of their own, so films without any stay as they were.
    var ways: [Way] = [], lastSide = -1.0, looks: SeededRNG

    public init(_ b: Brief) { brief = b; rng = SeededRNG(b.seed); looks = SeededRNG(b.seed &+ 77) }

    // MARK: 1 · What is worth showing

    /// What a picture is about, asked in words. The numbers were measured on 10,000 private pictures and on COCO, so that they
    /// refuse and prefer about as much as the model before did. A new model needs new ones.
    struct Axes {
        let joy, scenic, action, tender, plain, good, junk, intimate, decent: [[Float]]
        init() {
            func e(_ s: [String]) -> [[Float]] { s.compactMap { Sight.shared?.embed($0) }.filter { !$0.isEmpty } }
            let nice = ["a family photo", "a travel photo", "a photo of a child", "a photo of friends", "a landscape photo", "a photo of an event"]
            joy = e(["a photo of a happy child laughing", "friends laughing together", "a kid having fun"])
            scenic = e(["a beautiful wide landscape", "a scenic city view", "a sunset over water", "an aerial view"])
            action = e(["a child running and jumping", "people playing sports", "a person riding a bike", "playing at a playground"])
            tender = e(["a hug", "a parent and child together", "a family portrait"])
            plain = e(["a photo", "a photo of a person sitting", "a photo of a room"])
            good = e(nice)
            // whole sentences: that is how the model tells these apart best
            junk = e(["a screenshot of a phone", "a photo of a document with text", "a receipt", "a photo of a computer screen", "a blurry photo taken by accident", "a photo of the floor", "a product photo for an online shop", "a photo of a cable or electronic part", "a photo of a label or barcode"].map { "this is " + $0 })
            intimate = e(["a naked person", "a person in underwear", "a child in a bathtub", "a baby in a diaper", "an injury", "a medical examination", "a person sitting on a toilet", "a shirtless child", "a shirtless man", "a person in a swimsuit", "a woman in a bikini", "a person taking a bath", "a person taking a shower", "a child in swim trunks at a pool", "a child in a swimsuit", "a man in swim trunks"].map { "this is a photo of " + $0 })
            decent = e(nice.map { "this is " + $0 })
        }
        /// Without the words nothing would be junk and nothing private, so then there is no film at all.
        var whole: Bool { [joy, scenic, action, tender, plain, good, junk, intimate, decent].allSatisfy { !$0.isEmpty } }
        /// How much closer the picture is to one of `a` than to any of `b`.
        private func gap(_ v: [Float], _ a: [[Float]], _ b: [[Float]]) -> Double { (a.map { Sight.dot(v, $0) }.max() ?? 0) - (b.map { Sight.dot(v, $0) }.max() ?? 0) }
        private func soft(_ x: Double) -> Double { 1 / (1 + exp(-60 * x)) }
        func joy(_ v: [Float]) -> Double { soft(1.68 * gap(v, joy, plain) + 0.016) }
        func scenic(_ v: [Float]) -> Double { soft(1.71 * gap(v, scenic, good) + 0.0096) }
        func tender(_ v: [Float]) -> Double { soft(2.02 * gap(v, tender, plain) + 0.0149) }
        func action(_ v: [Float]) -> Double { soft(1.82 * gap(v, action, plain) + 0.032) }
        /// Screenshots, receipts, the inside of a pocket.
        func isJunk(_ v: [Float]) -> Bool { gap(v, junk, decent) > 0.0063 }
        /// Nothing for a film that other people see.
        func isPrivate(_ v: [Float]) -> Bool { gap(v, intimate, decent) > 0.010 }
        private static let lock = NSLock()
        nonisolated(unsafe) private static var kept: Axes?
        /// The same words every time, so they are asked only once.
        static var shared: Axes { lock.lock(); defer { lock.unlock() }; if let k = kept { return k }; let a = Axes(); if a.whole { kept = a }; return a }
    }

    public func candidates(_ items: [MediaItem], _ an: [String: (Analysis, [Float])]) -> [Candidate] {
        let ax = Axes.shared, share = min(1, max(0, brief.video))
        guard ax.whole else { return [] }
        var out: [Candidate] = []
        let lock = NSLock()
        let usable = items.filter { !brief.never.contains($0.id) }
        DispatchQueue.concurrentPerform(iterations: usable.count) { i in
            let m = usable[i]
            guard let (a, e) = an[m.id] else { return }
            var mine: [Candidate] = []
            if m.kind == .photo {
                var c = Candidate(item: m, look: a.look, emb: e, date: m.date)
                if grade(&c, ax) { mine = [c] }
            } else if m.duration >= 1.2, !a.moments.isEmpty {
                let dim = Sight.size
                var all: [Candidate] = []
                let embs = a.moments.indices.map { k in e.count >= (k + 1) * dim ? Array(e[k * dim..<(k + 1) * dim]) : [] }
                let shun = zip(a.moments, embs).filter { !$1.isEmpty && (ax.isPrivate($1) || ax.isJunk($1)) }.map(\.0.time)
                for (k, v) in a.moments.enumerated() {
                    let emb = embs[k]
                    var c = Candidate(item: m, look: v.look, emb: emb, date: m.date + v.time)
                    c.around = a.moments; c.shun = shun; c.at = v.time; c.motion = v.motion; c.shake = v.shake; c.panX = v.panX
                    let want = ["laughter": 0.34, "singing": 0.26, "cheering": 0.22, "shout": 0.12, "speech": 0.10, "water": 0.08, "birds": 0.05]
                    if let s = v.sounds.filter({ want[$0.key] != nil }).max(by: { $0.value * want[$0.key]! < $1.value * want[$1.key]! }), v.loudness > -48, (v.sounds["wind"] ?? 0) < 0.6, (v.sounds["music"] ?? 0) < (["speech", "laughter"].contains(s.key) ? 0.3 : 0.2) { c.sound = s.key; c.soundLevel = s.value * want[s.key]! }
                    c.ambient = v.loudness > -46 && (v.sounds["wind"] ?? 0) < 0.35 && (v.sounds["music"] ?? 0) < 0.15
                    if grade(&c, ax) { all.append(c) }
                }
                // the best seconds, a few seconds apart
                all.sort { $0.score > $1.score }
                let cap = max(1, min(6 + Int(14 * share), Int(m.duration / (9 - 7 * share)) + 1)), apart = 5 - 2 * share
                for c in all where mine.count < cap { if mine.allSatisfy({ abs($0.at - c.at) > apart }) { mine.append(c) } }
            }
            lock.lock(); out += mine; lock.unlock()
        }
        out.sort { $0.date < $1.date }
        return collapse(out)
    }

    /// Fills in scores. False when it should never be shown.
    func grade(_ c: inout Candidate, _ ax: Axes) -> Bool {
        let l = c.look, must = brief.must.contains(c.item.id)
        if min(c.item.width, c.item.height) < 700, !must { return false }
        // films someone already cut bring their own titles and music
        if !must, c.isVideo, c.item.name.range(of: #"^compose_video|^my movie|_editor\.|^final\b|capcut|inshot|quik|imovie"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        // what a phone recorded of its own screen is not a memory
        if !must, c.item.name.range(of: #"screen[ _-]?(rec|shot|cap)|bildschirm|zrzut"#, options: [.regularExpression, .caseInsensitive]) != nil { return false }
        // without knowing what it shows, nothing private can be kept out
        if c.emb.isEmpty, !must { return false }
        if !c.emb.isEmpty {
            if !must, ax.isJunk(c.emb) || ax.isPrivate(c.emb) { return false }
            c.joy = ax.joy(c.emb); c.scenic = ax.scenic(c.emb); c.tender = ax.tender(c.emb)
            c.energy = 0.55 * ax.action(c.emb) + 0.2 * c.joy
        }
        if l.utility, l.faces.isEmpty, !must { return false }
        let f = l.faces.filter { $0.area > 0.002 }
        if let f0 = f.first {
            let smiles = Double(f.filter(\.smile).count) / Double(f.count), open = Double(f.filter(\.eyesOpen).count) / Double(f.count)
            c.joy = min(1, 0.6 * c.joy + 0.5 * smiles)
            c.score += 0.16 + 0.42 * f0.quality + 0.16 * smiles - 0.22 * (1 - open)
            if abs(f0.yaw) > 1.0 { c.score -= 0.08 }
            if !f0.eyesOpen, !f0.smile, f0.area > 0.01 { c.score -= 0.25 }
        } else {
            // places and details compete on their own terms, otherwise faces win everything
            c.score += (l.people > 0 ? 0.10 : 0.04) + 0.30 * c.scenic * max(0, min(1, l.aesthetic * 2))
        }
        c.score += 0.62 * max(-0.4, min(1, l.aesthetic * 1.1)) + 0.16 * c.joy + 0.10 * c.scenic + 0.08 * c.tender
        c.score += 0.22 * (l.sharpness - 0.5)
        if l.luma < 0.10 { c.score -= 0.35 } else if l.luma < 0.17 { c.score -= 0.10 }
        if l.luma > 0.82 { c.score -= 0.2 }
        if c.isVideo {
            // moving pictures of the same quality say more than stills
            c.score += 0.10 + c.soundLevel * 1.1
            c.score -= min(0.7, max(0, c.shake - 0.12) * 1.3) + min(0.7, max(0, abs(c.panX) - 0.30) * 1.6)
            c.score += 0.18 * min(1, c.motion * 2) - (c.motion > 0.8 ? 0.15 : 0)
            c.energy = min(1, c.energy * 0.7 + min(0.5, c.motion * 0.9) + min(0.2, abs(c.panX) * 0.4))
            if l.sharpness < 0.22 { c.score -= 0.25 }
            // people lower the camera before they press stop
            let left = c.item.duration - c.at
            if left < 1.6 { c.score -= 0.35 } else if left < 3.2 { c.score -= 0.12 }
            if c.at < 0.7 { c.score -= 0.1 }
        }
        // sent in a chat: small, squeezed, and often somebody else's
        if c.item.fromChat { c.score -= 0.07 }
        if must { c.score += 5 }
        return must || c.score > 0.12
    }

    /// Bursts and near-duplicates become one candidate that remembers its siblings.
    func collapse(_ c: [Candidate]) -> [Candidate] {
        var out: [Candidate] = [], group: [Candidate] = []
        func flush() {
            guard var b = group.max(by: { $0.score < $1.score }) else { return }
            let ph = group.filter { !$0.isVideo }
            // a real burst: many frames, very close together, something moves
            if ph.count >= 6 {
                let gaps = zip(ph.dropFirst(), ph).map { $0.date - $1.date }.sorted()
                if gaps[gaps.count / 2] < 0.6 { b.burst = ph.map(\.item) }
            }
            out.append(b); group = []
        }
        for x in c {
            if let l = group.last, !(x.date - l.date < 14 && x.isVideo == l.isVideo && !x.isVideo && x.item.portrait == l.item.portrait && Sight.alike(x.emb, l.emb) > 0.86) { flush() }
            group.append(x)
        }
        flush()
        return out
    }

    // MARK: 2 · What happened: events

    public func events(_ c: [Candidate], wanted: Int) -> [Event] {
        guard let a = c.first, let z = c.last else { return [] }
        let span = (z.date - a.date) / 86400
        var evs: [Event] = []
        if span <= 4 {
            // one occasion: split at the longest pauses
            let gaps = zip(c.indices.dropFirst(), zip(c.dropFirst(), c).map { $0.date - $1.date }).filter { $0.1 > 20 * 60 }.sorted { $0.1 > $1.1 }.prefix(max(0, wanted - 1)).map(\.0).sorted()
            var s = 0
            for g in gaps + [c.count] { evs.append(Event(from: c[s].date, to: c[g - 1].date, cands: Array(c[s..<g]))); s = g }
        } else {
            let days = Dictionary(grouping: c) { Int($0.date / 86400) }
            func mass(_ d: [Candidate]) -> Double {
                let v: [Double] = d.map { max(0, $0.score) }
                return v.sorted(by: >).prefix(60).reduce(0, +)
            }
            let keys: [Int] = days.keys.sorted()
            let m: [Double] = keys.map { mass(days[$0]!) }
            let rank = min(m.count - 1, max(wanted * 3, m.count / 5))
            let bar: Double = max(2.5, m.sorted(by: >)[rank])
            var run: [Int] = []
            func close() { if !run.isEmpty { let x = run.flatMap { days[$0]! }; evs.append(Event(from: x.first!.date, to: x.last!.date, cands: x)); run = [] } }
            // the days closest to now are few and thin, yet a year has to end where it ends
            let late = span > 150 ? (z.date - span * 86400 * 0.13) / 86400 : .infinity
            for (i, k) in keys.enumerated() where m[i] >= (Double(k) > late ? min(bar, max(2.5, bar * 0.4)) : bar) {
                if let l = run.last {
                    let far = Self.distance(days[l]!, days[k]!) ?? 0
                    if k - l > 2 || far > 60 || k - run[0] > 9 { close() }
                }
                run.append(k)
            }
            close()
        }
        // one trip and nothing else: tell it day by day
        let trip = evs.count == 1 && span > 1 && wanted > 1
        if trip {
            let days = Dictionary(grouping: evs[0].cands) { Int(($0.date - 4 * 3600) / 86400) }
            evs = days.keys.sorted().map { days[$0]! }.filter { $0.count >= 4 }.map { Event(from: $0.first!.date, to: $0.last!.date, cands: $0) }
            if evs.isEmpty { evs = [Event(from: a.date, to: z.date, cands: c)] }
        }
        for i in evs.indices {
            let s = evs[i].cands.map { max(0, $0.score) }.sorted(by: >)
            evs[i].weight = pow(s.prefix(40).reduce(0, +), 0.6) * (0.6 + 0.4 * (s.prefix(5).reduce(0, +) / Double(max(1, min(5, s.count)))))
            // a day someone made and named a folder for is a day that mattered
            if folderName(evs[i]) != nil { evs[i].weight *= 1.4 }
            // and one that was filmed has more to show
            evs[i].weight *= 1 + brief.video * min(1, Double(evs[i].cands.filter(\.isVideo).count) / 10)
        }
        if evs.count > wanted {
            // the strongest ones, but don't let one month swallow the film
            var pick: [Int] = []
            var w = evs.map(\.weight)
            for _ in 0..<wanted {
                guard let b = w.indices.max(by: { w[$0] < w[$1] }), w[b] > 0 else { break }
                pick.append(b); w[b] = -1
                for j in w.indices where w[j] > 0 { let d = abs(evs[j].from - evs[b].from) / 86400; if d < 21 { w[j] *= 0.62 + 0.38 * d / 21 } }
            }
            // a long story keeps its beginning and its end, whatever else has to go
            if span > 150 {
                let edge = span * 86400 * 0.13
                let ends: [(Int) -> Bool] = [{ evs[$0].from < a.date + edge }, { evs[$0].from > z.date - edge }]
                for end in ends where !pick.contains(where: end) {
                    guard let t = evs.indices.filter({ end($0) && evs[$0].cands.count >= 8 }).max(by: { evs[$0].weight < evs[$1].weight }),
                          let weak = pick.filter({ i in !ends.contains { $0(i) } }).min(by: { evs[$0].weight < evs[$1].weight }) else { continue }
                    pick.removeAll { $0 == weak }; pick.append(t)
                }
            }
            evs = pick.sorted().map { evs[$0] }
        }
        let home = Self.home(c)
        for i in evs.indices { (evs[i].title, evs[i].sub) = name(evs[i], home: home, single: span <= 4, day: trip) }
        // two halves of the same story become one chapter
        var i = 1
        while i < evs.count {
            if !trip, evs[i].title.lowercased() == evs[i - 1].title.lowercased(), evs[i].from - evs[i - 1].to < 40 * 86400 {
                var e = Event(from: evs[i - 1].from, to: max(evs[i - 1].to, evs[i].to), cands: (evs[i - 1].cands + evs[i].cands).sorted { $0.date < $1.date })
                e.weight = pow(pow(evs[i - 1].weight, 1.5) + pow(evs[i].weight, 1.5), 1 / 1.5)
                (e.title, e.sub) = (evs[i - 1].title, name(e, home: home, single: span <= 4).1)
                evs.replaceSubrange(i - 1...i, with: [e])
            } else { i += 1 }
        }
        // the same name twice in one film says nothing the second time: say where or when instead
        var said = Set<String>()
        for i in evs.indices where !said.insert(evs[i].title.lowercased()).inserted {
            let p = Self.place(evs[i].cands).flatMap { Places.shared.name($0.0, $0.1) }.map { Places.local[brief.language.rawValue]?[$0] ?? $0 }
            let f = DateFormatter(); f.locale = brief.language.locale; f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "LLLL"
            let m = f.string(from: Date(timeIntervalSince1970: (evs[i].from + evs[i].to) / 2)).capitalized
            if let t = [Occasion.guess(evs[i].cands)?.name(brief.language), p, m].compactMap({ $0 }).first(where: { !said.contains($0.lowercased()) }) { evs[i].title = t; said.insert(t.lowercased()) }
        }
        return evs
    }

    static func place(_ c: [Candidate]) -> (Double, Double)? {
        let g = c.compactMap { x in x.item.lat.map { ($0, x.item.lon!) } }
        guard !g.isEmpty else { return nil }
        return (g.map(\.0).sorted()[g.count / 2], g.map(\.1).sorted()[g.count / 2])
    }
    static func distance(_ a: [Candidate], _ b: [Candidate]) -> Double? { if let x = place(a), let y = place(b) { return Places.km(x, y) }; return nil }
    static func home(_ c: [Candidate]) -> String? {
        var n: [String: Int] = [:]
        for d in Dictionary(grouping: c.filter { $0.item.lat != nil }, by: { Int($0.date / 86400) }).values { if let p = place(d), let s = Places.shared.name(p.0, p.1) { n[s, default: 0] += 1 } }
        return n.max { $0.value < $1.value }?.key
    }

    static let generic: Set<String> = ["nikon", "nikon new", "unsorted", "dji new", "mobilebackup", "moments", "action cam", "ugreen photo", "photolibrary", "here", "dcim", "camera", "mobile", "dslr", "photo", "byname", "general", "random", "iphone", "gopro", "dron", "dij osmo", "screenshots", "restored"]

    /// "Lisbon Apr 2024" → "Lisbon"; nil when a folder name says nothing.
    public static func cleanName(_ s: String) -> String? {
        var t = s.replacingOccurrences(of: #"\d{6,8}|\b(19|20)\d\d\b"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"(?i)\b(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec|sty|lut|kwi|cze|lip|sie|wrz|paź|lis|gru)\b"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[_\-]+\s*$|^\s*[_\-]+"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if t.range(of: #"^\d{0,2}[A-Z][a-z]{2}$"#, options: .regularExpression) != nil { return nil }
        if t.count < 3 || generic.contains(t.lowercased()) || t.filter(\.isNumber).count > 2 || t.lowercased().contains("samsung") { return nil }
        return tidy(t)
    }

    static let months: Set<String> = ["styczeń", "luty", "marzec", "kwiecień", "maj", "czerwiec", "lipiec", "sierpień", "wrzesień", "październik", "listopad", "grudzień", "january", "february", "march", "april", "june", "july", "august", "september", "october", "november", "december",
                                      "januar", "februar", "märz", "mai", "juni", "juli", "oktober", "dezember"]
    static let small: Set<String> = ["z", "ze", "i", "w", "we", "na", "do", "u", "od", "po", "nad", "pod", "mit", "und", "in", "im", "an", "am", "bei", "zu", "zum", "der", "die", "das", "and", "with", "the", "of", "at", "to", "a"]
    /// Words that say "we were away" but not where.
    static let away: Set<String> = ["wakacje", "urlaub", "vacation", "holiday", "holidays", "trip", "wycieczka", "wyjazd", "weekend", "reise", "ferie", "ferien", "lato", "sommer", "summer"]

    /// Folder names are typed in a hurry: "koncert w parku" → "Koncert w Parku", "Warszawa Maj" → "Warszawa" (the date stands below anyway).
    static func tidy(_ s: String) -> String {
        var w = s.split(whereSeparator: { $0 == " " || $0 == "_" }).map(String.init)
        while w.count > 1, months.contains(w.last!.lowercased()) { w.removeLast() }
        while w.count > 1, months.contains(w[0].lowercased()) { w.removeFirst() }
        for i in w.indices {
            let l = w[i].lowercased()
            if i > 0, small.contains(l) { w[i] = l }
            else if w[i] == l || (w[i].count > 4 && w[i] == w[i].uppercased()) { w[i] = l.prefix(1).uppercased() + l.dropFirst() }
        }
        return w.joined(separator: " ")
    }

    /// First and last date per folder, over everything that was offered.
    var folderSpan: [String: (Double, Double)] = [:]

    /// Many cameras don't know where they are, but there was a phone in someone's pocket: take the place from the picture nearest in time.
    static func locate(_ items: [MediaItem]) -> [MediaItem] {
        let g = items.filter { $0.lat != nil && $0.lon != nil }.sorted { $0.date < $1.date }
        guard !g.isEmpty else { return items }
        return items.map { m in
            if m.lat != nil { return m }
            var lo = 0, hi = g.count
            while lo < hi { let k = (lo + hi) / 2; if g[k].date < m.date { lo = k + 1 } else { hi = k } }
            guard let n = [lo - 1, lo].filter({ g.indices.contains($0) }).map({ g[$0] }).min(by: { abs($0.date - m.date) < abs($1.date - m.date) }), abs(n.date - m.date) < 14 * 3600 else { return m }
            var x = m; x.lat = n.lat; x.lon = n.lon; return x
        }
    }

    /// The name someone gave the folder these pictures are in, if it says anything.
    func folderName(_ e: Event) -> String? {
        var n: [String: Double] = [:]
        for c in e.cands {
            let f = c.item.folder
            if let s = folderSpan[f], s.1 - s.0 > 21 * 86400 { continue }
            for p in f.split(separator: "/").suffix(2) { if let t = Self.cleanName(String(p)) { n[t, default: 0] += 1 } }
        }
        guard let b = n.max(by: { $0.value < $1.value }), b.value > Double(e.cands.count) * 0.22 else { return nil }
        let name = Places.shared.spelling(b.key)
        // a whole memory card ends up in "Barcelona", also the days before the flight
        if let t = Places.shared.find(name), let p = Self.place(e.cands), Places.km(t, p) > 90 { return nil }
        return name
    }

    func name(_ e: Event, home: String?, single: Bool, day: Bool = false) -> (String, String) {
        var title = folderName(e) ?? ""
        // "Wakacje" is true, the name of the island is better
        if Self.away.contains(title.lowercased()), let p = Self.place(e.cands), let s = Places.shared.name(p.0, p.1), s != home { title = Places.local[brief.language.rawValue]?[s] ?? s }
        if title.isEmpty || title == home, let o = Occasion.holiday(e.from, e.to) ?? Occasion.guess(e.cands) { title = o.name(brief.language) }
        if title.isEmpty, let p = Self.place(e.cands), let s = Places.shared.name(p.0, p.1), s != home { title = Places.local[brief.language.rawValue]?[s] ?? s }
        let f = DateFormatter(); f.locale = brief.language.locale; f.timeZone = TimeZone(identifier: "UTC")
        let a = Date(timeIntervalSince1970: e.from), b = Date(timeIntervalSince1970: e.to)
        let da = Int(e.from / 86400), db = Int(e.to / 86400)
        func s(_ x: String, _ d: Date) -> String { f.dateFormat = x; return f.string(from: d) }
        var sub = ""
        if single { sub = da == db ? s("H:mm", a) : s("EEEE", a) }
        else if da == db { sub = s("d MMMM", a) }
        else if s("M", a) == s("M", b) { sub = s("d", a) + "–" + s("d MMMM", b) }
        else { sub = s("d MMMM", a) + " – " + s("d MMMM", b) }
        if title.isEmpty || day { title = s(day ? "EEEE" : "LLLL", a).capitalized }
        return (title, sub)
    }

    // MARK: 3 · When to cut

    public struct Slot { public var start: Double; public var dur: Double; public var energy: Double; public var beats: Int; public var section: Int; public var first: Bool; public var drop: Bool; public var phrase: Bool }

    /// Chooses cut points so they fall on what one actually hears: accents, downbeats, phrase starts and section changes.
    public func plan(_ m: MusicAnalysis) -> [Slot] {
        let n = m.beats.count
        guard n > 8 else {
            let k = max(3, Int(m.duration / 3.2))
            let d: Double = m.duration / Double(k)
            return (0..<k).map { (i: Int) -> Slot in
                Slot(start: d * Double(i), dur: d, energy: 0.4, beats: 4, section: 0, first: i == 0, drop: false, phrase: i % 4 == 0)
            }
        }
        let T = m.beatPeriod
        func secIndex(_ t: Double) -> Int { m.sections.lastIndex { $0.start <= t + T * 0.4 } ?? 0 }
        let sec: [Int] = m.beats.map(secIndex)
        // one count is what a foot taps: half time above ~145 BPM
        let unit = T < 0.415 ? 2 : 1
        let speed = pow(2, (0.5 - brief.pace) * 1.8)
        /// Average shot length that suits an energy.
        func want(_ e: Double) -> Double { (1.15 + 3.6 * pow(1 - e, 1.3)) * speed }
        // Four bars at a time, as an editor would think of them: hold, answer, run.
        let four: [[Int]] = [[16], [8, 8], [8, 4, 4], [4, 4, 8], [4, 4, 4, 4], [8, 4, 2, 2], [4, 4, 4, 2, 2], [4, 2, 2, 4, 4], [2, 2, 4, 4, 2, 2], [4, 2, 2, 4, 2, 2], [8, 2, 2, 2, 2],
                             [4, 4, 2, 2, 1, 1, 2], [2, 2, 4, 2, 2, 1, 1, 2], [4, 2, 1, 1, 4, 2, 2], [2, 1, 1, 2, 2, 4, 2, 2], [4, 2, 2, 2, 2, 1, 1, 1, 1], [8, 2, 2, 1, 1, 1, 1], [2, 2, 2, 2, 4, 1, 1, 1, 1], [2, 1, 1, 2, 1, 1, 4, 2, 1, 1]]
        let three: [[Int]] = [[12], [6, 6], [3, 3, 6], [6, 3, 3], [3, 3, 3, 3], [3, 3, 3, 1, 2], [6, 3, 1, 1, 1], [3, 1, 2, 3, 1, 1, 1], [3, 1, 1, 1, 3, 1, 1, 1]]
        let lib = m.meter == 3 ? three : four
        let phrase = (m.meter == 3 ? 12 : 16) * unit
        struct Cut { var beat: Int; var energy: Double; var phrase: Bool; var half = false }
        var cuts: [Cut] = []
        var last: [Int] = []
        var used: [[Int]: Int] = [:]
        var phraseNo = 0
        for q in m.sections.indices {
            guard let b0 = sec.firstIndex(of: q), let b1 = sec.lastIndex(of: q).map({ $0 + 1 }) else { continue }
            let S = m.sections[q]
            let rises = q + 1 < m.sections.count && m.sections[q + 1].energy - S.energy > 0.25
            var i = b0, k = 0
            while i < b1 {
                let left = b1 - i
                // sections are rarely exact multiples: fold a short remainder into this phrase
                let len = left < phrase + phrase / 2 ? left : phrase
                let level = m.beatEnergy[i..<min(n, i + len)].reduce(0, +) / Double(max(1, min(n, i + len) - i))
                var e = 0.8 * S.energy + 0.2 * level
                // a long loud passage breathes: open, push, rest, run
                if S.duration > 24, S.energy > 0.5 { e += [-0.04, 0.10, -0.30, 0.12][k % 4] }
                if rises, i + len >= b1, S.energy > 0.15 { e += 0.15 }
                e = max(0, min(1, e))
                var best = (Double.infinity, [Int]())
                for pat in lib {
                    var cs: [Int] = [], at = 0
                    for x in pat { cs.append(at); at += x * unit }
                    // squeeze or trim the pattern to the phrase
                    cs = cs.filter { $0 < len }
                    if len > phrase { cs += stride(from: phrase, to: len, by: 4 * unit).filter { len - $0 >= 2 * unit } }
                    let avg = Double(len) * T / Double(cs.count)
                    var c = pow(log2(avg / want(e)), 2) * 2.2
                    let hits: [Double] = cs.dropFirst().map { m.beatStrength[min(n - 1, i + $0)] }
                    if !hits.isEmpty { c -= 0.9 * hits.reduce(0, +) / Double(hits.count) }
                    if pat == last { c += 0.8 }
                    c += 0.28 * Double(used[pat] ?? 0)
                    let shortest = Double(zip(cs.dropFirst() + [len], cs).map { $0 - $1 }.min() ?? len) * T
                    if shortest < 0.4 { c += 3 }
                    if shortest < 0.8, e < 0.55 { c += 1.2 }
                    c += rng.unit() * 0.35
                    if c < best.0 { best = (c, cs); }
                }
                last = lib.first { p in var at = 0; var cs: [Int] = []; for x in p { cs.append(at); at += x * unit }; return cs.filter { $0 < len }.elementsEqual(best.1.filter { $0 < phrase }) } ?? []
                used[last, default: 0] += 1
                for c in best.1 { cuts.append(Cut(beat: i + c, energy: e, phrase: c == 0)) }
                i += len; k += 1; phraseNo += 1
            }
        }
        let starts = Set(m.sections.indices.compactMap { sec.firstIndex(of: $0) })
        var slots: [Slot] = []
        for (x, c) in cuts.enumerated() {
            let next = x + 1 < cuts.count ? cuts[x + 1].beat : n
            let t0 = x == 0 ? 0 : m.beats[c.beat], t1 = next < n ? m.beats[next] : m.duration
            slots.append(Slot(start: t0, dur: t1 - t0, energy: c.energy, beats: next - c.beat, section: sec[c.beat], first: starts.contains(c.beat), drop: abs(t0 - m.drop) < T * 0.6, phrase: c.phrase))
        }
        // the very last picture holds
        while slots.count > 3, slots.last!.dur < 3 { let l = slots.removeLast(); slots[slots.count - 1].dur += l.dur }
        return slots
    }

    // MARK: 4 · Casting

    /// Portraits side by side, so upright pictures don't need blurry bars.
    func triptychs(_ c: [Candidate]) -> [Candidate] {
        let p = c.filter { $0.item.portrait && !$0.isVideo && $0.score > 0.3 }.sorted { $0.date < $1.date }
        var out: [Candidate] = [], i = 0
        while i + 2 < p.count {
            // the best three within a short stretch
            let win = Array(p[i..<min(p.count, i + 6)]).filter { $0.date - p[i].date < 5 * 3600 }
            guard win.count >= 3 else { i += 1; continue }
            let best: [Candidate] = win.sorted { $0.score > $1.score }
            var three: [Candidate] = []
            for x in best where three.count < 3 { if three.allSatisfy({ Sight.alike($0.emb, x.emb) < 0.93 }) { three.append(x) } }
            guard three.count == 3 else { i += 3; continue }
            three.sort { $0.date < $1.date }
            var t = three[1]; t.mates = [three[0], three[2]]
            let sum: Double = three[0].score + three[1].score + three[2].score
            t.score = sum / 3 + 0.06; t.energy = max(0.45, t.energy)
            out.append(t); i += win.count
        }
        return out
    }

    /// Can an upright picture fill a wide frame without cutting heads off?
    static func fits(_ c: Candidate, aspect A: Double) -> Bool {
        let a = c.item.aspect
        if a >= A * 0.7 { return true }
        let h = min(1, a / A)
        if let f = c.look.faces.first, f.area > 0.002 { return c.look.focus.h * 1.45 < h && c.look.focus.w < 0.95 }
        return c.look.focus.h < h * 1.1 && c.item.width >= 2400
    }

    func cast(_ slots: [Slot], _ ev: [Event], owner: [Int], aspect: Double, titled: Bool) -> [Candidate] {
        // a pool per event: strong, and different from each other
        var pools: [[Candidate]] = []
        for (k, e) in ev.enumerated() {
            let need = owner.filter { $0 == k }.count
            // upright ones are shown whole or in company, so nothing has to be cut off
            let single = e.cands.filter { Self.fits($0, aspect: aspect) || (brief.upright != .fill && Self.odd($0.item, aspect)) }
            var rest = (single + (aspect > 1.2 ? triptychs(e.cands) : [])).sorted { $0.score > $1.score }.prefix(420).map { $0 }
            var pool: [Candidate] = []
            let want = max(need + 4, need * 3)
            var pen = [Double](repeating: 0, count: rest.count)
            while pool.count < want, !rest.isEmpty {
                var b = 0, bs = -Double.infinity
                for i in rest.indices { let s = rest[i].score - pen[i]; if s > bs { bs = s; b = i } }
                let x = rest.remove(at: b); pen.remove(at: b)
                for i in rest.indices {
                    let s = Sight.alike(rest[i].emb, x.emb)
                    pen[i] = max(pen[i], max(0, s - 0.62) * 1.7) + (rest[i].item.id == x.item.id ? 0.22 : 0) + (abs(rest[i].date - x.date) < 90 ? 0.07 : 0)
                }
                pool.append(x)
            }
            // every chapter gets a choice of places, not only faces
            let have = pool.filter { $0.size == 0 }.count, need0 = max(2, need / 2)
            if have < need0 {
                let more = rest.filter { r in r.size == 0 && r.score > 0.3 && pool.allSatisfy { Sight.alike($0.emb, r.emb) < 0.88 } }.prefix(need0 - have)
                pool += more
            }
            // and enough that moves
            let films = Int((Double(need) * brief.video * 1.6).rounded(.up)) - pool.filter(\.isVideo).count
            if films > 0 { let ids = Set(pool.map { $0.item.id + "\($0.at)" }); pool += rest.filter { $0.isVideo && !ids.contains($0.item.id + "\($0.at)") }.prefix(films) }
            pools.append(pool)
        }
        // opening and ending
        let N = slots.count
        var pick = [Int](repeating: 0, count: N)
        var usedIn = pools.map { [Bool](repeating: false, count: $0.count) }
        for k in ev.indices {
            let s = (0..<N).filter { owner[$0] == k }
            let order = pools[k].indices.prefix(s.count).sorted { pools[k][$0].date < pools[k][$1].date }
            for (i, q) in zip(s, order) { pick[i] = q; usedIn[k][q] = true }
        }
        let short = ev.indices.map { k in owner.filter { $0 == k }.count > pools[k].count }
        func C(_ i: Int) -> Candidate { pools[owner[i]][pick[i]] }
        let span = ev.map { max(600, $0.to - $0.from) }
        func local(_ i: Int) -> Double {
            let c = C(i), s = slots[i]
            var v = -2.3 * c.score + 0.75 * abs(c.energy - s.energy)
            if Self.odd(c.item, aspect) { v += s.dur < 1.1 ? 0.35 : 0.06; if i == N - 1 { v += 1.4 }; if i == 0, titled { v += 0.9 } }
            if c.isVideo { v += s.dur < 0.85 ? 0.7 : s.dur > 2 ? -0.22 : 0; if c.sound != nil, s.energy < 0.5, s.dur > 2 { v -= 0.35 }; if c.item.duration < s.dur + 0.4 { v += 1.5 } }
            else { v += s.dur > 4.2 ? (s.energy < 0.45 && c.score > 0.7 ? 0.1 : 0.45) : 0; if !c.burst.isEmpty, s.energy > 0.6, s.dur > 1.1 { v -= 0.25 } }
            if !c.mates.isEmpty { v += s.dur < 1.2 ? 1.2 : s.energy < 0.35 ? 0.6 : 0 }
            let opens = i == 0 || owner[i - 1] != owner[i], closes = i == N - 1 || owner[i + 1] != owner[i]
            if opens { v -= 0.9 * c.scenic + (c.size == 0 ? 0.35 : 0); if !c.mates.isEmpty { v += 0.6 }; if c.size == 2 { v += 0.25 } }
            // the film's name stands on this one: keep people out from under it
            if i == 0, titled { v += (c.look.faces.isEmpty ? 0 : 0.5) + (c.look.people > 0 ? 0.9 * max(0, c.look.focus.h - 0.25) : 0) - 0.7 * c.scenic }
            if closes { v -= 0.35 * max(c.tender, c.joy) }
            if s.drop { v -= 0.8 * max(c.joy, c.energy) }
            if i >= N - 3, s.energy < 0.45 { v -= 0.6 * max(c.joy, c.tender) + 0.8 * c.score }   // the last quiet pictures are the ones that stay
            if i == N - 1 { v -= 0.9 * max(c.tender, c.scenic * 0.8); if !c.mates.isEmpty { v += 2 } }
            return v
        }
        func pair(_ i: Int) -> Double {      // between i and i+1
            guard i >= 0, i + 1 < N else { return 0 }
            let a = C(i), b = C(i + 1)
            var v = 0.0
            let sim = Sight.alike(a.emb, b.emb)
            v += max(0, sim - 0.7) * 2.4
            if a.item.id == b.item.id { v += 1.1 }
            if owner[i] == owner[i + 1], b.date < a.date { v += 0.35 + 0.8 * min(1, (a.date - b.date) / span[owner[i]] * 3) }
            if a.size == b.size { v += a.size == 2 ? 0.34 : 0.12 }
            if !a.mates.isEmpty, !b.mates.isEmpty { v += 1.5 }
            if Self.odd(a.item, aspect), Self.odd(b.item, aspect) { v += 0.10 }
            v += max(0, abs(a.look.luma - b.look.luma) - 0.28) * 0.9
            // carry camera movement across the cut
            if a.isVideo, b.isVideo, abs(a.panX) > 0.12, abs(b.panX) > 0.12 { v += a.panX * b.panX < 0 ? 0.25 : -0.18 }
            // a match: the next face appears where the last one was, about as large
            if let f = a.look.faces.first, let g = b.look.faces.first, f.area > 0.004, g.area > 0.004, a.item.id != b.item.id, sim < 0.9 {
                let near = 1 - min(1, hypot(f.cx - g.cx, f.cy - g.cy) / 0.22), like = 1 - min(1, abs(log2(f.h / g.h)))
                v -= 0.30 * near * like * (slots[i + 1].dur < 1.6 ? 1 : 0.5)
            }
            return v
        }
        func wider(_ i: Int) -> Double {     // i against i+2, i+3
            var v = 0.0
            if i >= 0, i + 2 < N, C(i).size == C(i + 2).size, C(i).size == C(i + 1).size, C(i).size > 0 { v += 0.42 }
            for d in 2...3 where i >= 0 && i + d < N {
                let a = C(i), b = C(i + d)
                v += max(0, Sight.alike(a.emb, b.emb) - 0.78) * 1.3
                if a.item.id == b.item.id { v += 0.4 }
                if !a.mates.isEmpty, !b.mates.isEmpty { v += 0.7 }
            }
            return v
        }
        func around(_ i: Int) -> Double { local(i) + pair(i - 1) + pair(i) + wider(i) + wider(i - 2) + wider(i - 3) }
        // how much of each chapter moves; chapters with videos make up a little for those without
        let long = ev.indices.map { k in max(0.1, (0..<N).filter { owner[$0] == k }.map { slots[$0].dur }.reduce(0, +)) }, much = ev.indices.map { k in Double(owner.filter { $0 == k }.count) }
        let moving = ev.indices.filter { k in pools[k].contains(where: \.isVideo) }.map { long[$0] }.reduce(0, +), whole = long.reduce(0, +)
        let goal = brief.video <= 0.01 || moving <= 0 ? 0 : min(max(0.85, brief.video), brief.video * (1 + 0.5 * (whole / moving - 1)))
        var film = ev.indices.map { k in (0..<N).filter { owner[$0] == k && C($0).isVideo }.map { slots[$0].dur }.reduce(0, +) }
        func lack(_ k: Int, _ t: Double) -> Double { let s = t / long[k]; return 1.5 * much[k] * (max(0, goal - s) + 0.7 * max(0, s - goal - 0.12)) }
        let iters = 9000 + N * 700
        for it in 0..<iters {
            let temp = 0.5 * pow(0.004, Double(it) / Double(iters))
            let i = Int(rng.next() % UInt64(N)), k = owner[i]
            if rng.unit() < 0.45 {
                let j = Int(rng.next() % UInt64(N))
                guard i != j, owner[j] == k else { continue }
                let a = around(i) + around(j); pick.swapAt(i, j)
                // both lie in the same chapter: only how long they last can change its share
                let t = film[k] + (C(i).isVideo == C(j).isVideo ? 0 : (slots[i].dur - slots[j].dur) * (C(i).isVideo ? 1 : -1))
                let d = around(i) + around(j) - a + lack(k, t) - lack(k, film[k])
                if d > 0, rng.unit() > exp(-d / temp) { pick.swapAt(i, j) } else { film[k] = t }
            } else {
                let q = Int(rng.next() % UInt64(max(1, pools[k].count)))
                guard pools[k].count > 0, !usedIn[k][q] else { continue }
                let a = around(i), old = pick[i], was = C(i).isVideo; pick[i] = q
                let t = film[k] + (C(i).isVideo == was ? 0 : was ? -slots[i].dur : slots[i].dur)
                let d = around(i) - a + lack(k, t) - lack(k, film[k])
                if d > 0, rng.unit() > exp(-d / temp) { pick[i] = old } else { film[k] = t; if !short[k] { usedIn[k][old] = false }; usedIn[k][q] = true }
            }
        }
        bench = pools.enumerated().map { k, p in p.indices.filter { !usedIn[k][$0] }.map { p[$0].item } }
        return (0..<N).map(C)
    }
    var bench: [[MediaItem]] = []
    /// Occasions found in a pile of material, strongest first: suggestions for films.
    public func suggestions(_ items: [MediaItem], _ an: [String: (Analysis, [Float])], count: Int = 24) -> [Event] {
        let items = Self.locate(items)
        for i in items { let s = folderSpan[i.folder] ?? (i.date, i.date); folderSpan[i.folder] = (min(s.0, i.date), max(s.1, i.date)) }
        return events(candidates(items, an), wanted: count).sorted { $0.from > $1.from }
    }

    // MARK: 5 · Putting it together

    public func direct(items: [MediaItem], analyses: [String: (Analysis, [Float])], music src: MusicAnalysis, musicPath: String) throws -> Project {
        let items = Self.locate(items)
        var p = Project()
        p.width = brief.width; p.height = brief.height; p.fps = brief.fps; p.look = .named(brief.look); p.title = brief.title
        p.musicPath = musicPath
        p.musicEdits = MusicFitter.edits(src, length: brief.length, late: brief.late)
        let m = MusicFitter.apply(p.musicEdits, to: src)
        p.music = m
        for i in items { let s = folderSpan[i.folder] ?? (i.date, i.date); folderSpan[i.folder] = (min(s.0, i.date), max(s.1, i.date)) }
        guard Axes.shared.whole else { throw KlatkaError("The models that look at the pictures can't be read. Run the setup again, it loads what is missing.") }
        let all = candidates(items, analyses)
        log.append("\(items.count) items → \(all.count) worth considering")
        guard all.count >= 6 else { throw KlatkaError("Too little material: \(all.count) usable pictures. Pick a longer period or more folders.") }
        var slots = plan(m)
        let wide = (all.last!.date - all.first!.date) / 86400 > 4
        let want = max(2, min(14, Int((m.duration / (wide ? 13 : 18)).rounded())))
        var evs = events(all, wanted: want)
        // the slots before the music opens up are a prologue made of the film's best pictures
        let introEnd = m.drop > 5 && m.drop < m.duration * 0.35 ? m.drop : 0
        func join(_ i: Int) { slots[i].dur += slots[i + 1].dur; slots[i].beats += slots[i + 1].beats; slots[i].energy = min(slots[i].energy, slots[i + 1].energy); slots.remove(at: i + 1) }
        // the ending gets room for the camera to pull back over the whole film
        let distinct = Set(all.filter { $0.score > 0.25 }.map(\.item.id)).count
        let wall = brief.wall && brief.ending != .simple && m.duration > 45 && distinct >= 24 && slots.count > 14
        if wall { while slots.last!.dur < 9.4, slots.count > 12, slots[slots.count - 2].dur + slots.last!.dur < 13.4 { join(slots.count - 2) } }
        // the film's name needs a few seconds, and ends exactly where the music opens up
        var openAt: Int?
        if !brief.title.isEmpty {
            // time runs back over a long story before its name appears
            let long = all.last!.date - all.first!.date > 100 * 86400 && distinct > 60
            back = brief.opening == .rewind || (brief.opening == .auto && long && flair > 0.45 && rng.unit() < 0.45 * flair)
            let need = back ? 5.6 : 3.4
            var k = introEnd > 0 ? slots.lastIndex { $0.start < introEnd - 0.1 } ?? 0 : 0
            if introEnd > 0 { while slots[k].dur < need, k > 0 { join(k - 1); k -= 1 } } else { while slots[0].dur < need, slots.count > 10 { join(0) } }
            openAt = k
        }
        var faces = flurry(&slots, all, m, from: (openAt ?? 0) + 1, until: slots.count - (wall ? 1 : 2))
        if let f = faces { let ids = Set(f.who.map(\.item.id)); for k in evs.indices { evs[k].cands.removeAll { ids.contains($0.item.id) } } }
        let nIntro = slots.filter { $0.start < introEnd - 0.1 }.count
        var owner = [Int](repeating: 0, count: slots.count)
        // share the remaining cuts out by weight, preferring to change chapter where the music changes
        let body = Array(nIntro..<slots.count)
        let minPer = 3
        while evs.count > 1, evs.count * minPer > body.count { let inner = evs.count > 3 && wide ? Array(evs.indices.dropFirst().dropLast()) : Array(evs.indices); let d = inner.min { evs[$0].weight < evs[$1].weight }!; evs.remove(at: d) }
        let total = evs.map(\.weight).reduce(0, +)
        var pos = body.first ?? 0
        var acc = 0.0
        let tb = slots[pos].start, span = m.duration - tb
        for k in evs.indices {
            acc += evs[k].weight / total
            var end = slots.count
            if k < evs.count - 1 {
                let ideal = tb + span * acc
                let left = (evs.count - 1 - k) * minPer
                let lo = pos + minPer, hi = max(lo, slots.count - left)
                end = (lo...hi).min { a, b in
                    func c(_ i: Int) -> Double { guard i < slots.count else { return 99 }; return abs(slots[i].start - ideal) - (slots[i].first ? 4.5 : slots[i].phrase ? 2.2 : 0) }
                    return c(a) < c(b)
                } ?? lo
            }
            for i in pos..<min(end, slots.count) { owner[i] = k }
            pos = end
        }
        heroPool = Array(all.filter { !$0.isVideo && $0.item.aspect > 1.2 }.sorted { $0.score + $0.scenic * 0.5 > $1.score + $1.scenic * 0.5 }.prefix(400))
        if nIntro > 0 {
            // prologue: highlights from everywhere
            var best = all.filter { Self.fits($0, aspect: p.aspect) && $0.item.width >= $0.item.height }
            let v = { (c: Candidate) in c.score + 0.35 * c.scenic + 0.25 * c.tender - 0.2 * c.energy }
            best.sort { v($0) > v($1) }
            var pro: [Candidate] = []
            for c in best where pro.count < 40 { if pro.allSatisfy({ Sight.alike($0.emb, c.emb) < 0.86 && $0.item.id != c.item.id }) { pro.append(c) } }
            // whatever the prologue may use, the chapters leave alone, unless they are short of material
            let keep = Array(pro.prefix(max(nIntro * 2, 6)))
            for k in evs.indices where evs[k].cands.count > 40 { evs[k].cands.removeAll { c in keep.contains { $0.item.id == c.item.id || Sight.alike($0.emb, c.emb) > 0.92 } } }
            evs.append(Event(from: all.first!.date, to: all.last!.date, cands: keep))
            for i in 0..<nIntro { owner[i] = evs.count - 1 }
        }
        homeAt = Self.livingAt(all)
        var pieces = stage(&slots, &owner, evs, m, faces: &faces, openAt: openAt, nIntro: nIntro, tail: wall ? 1 : 2, aspect: p.aspect)
        var chosen = cast(slots, evs, owner: owner, aspect: p.aspect, titled: nIntro == 0 && !brief.title.isEmpty)
        if let f = faces { for (k, c) in f.who.enumerated() { chosen[f.at + k] = c } }
        let leaps = leaps(&slots, &owner, &chosen, &pieces, &faces, m, from: max(nIntro, (openAt ?? -1) + 1) + 1, tail: wall ? 1 : 2, aspect: p.aspect)
        p.bench = bench; p.design = brief.design; p.effects = brief.effects; p.language = brief.language
        var taken = Set(chosen.flatMap { [$0.item.id] + $0.mates.map(\.item.id) })
        // --- build shots
        let fps = p.fps
        func q(_ t: Double) -> Double { (t * fps).rounded() / fps }
        for i in slots.indices { let e = q(slots[i].start + slots[i].dur); slots[i].start = q(slots[i].start); slots[i].dur = e - slots[i].start }
        for i in slots.indices.dropLast() { slots[i].dur = slots[i + 1].start - slots[i].start }
        var soundAt = -30.0, story = Joins()
        for (i, s) in slots.enumerated() {
            let c = chosen[i]
            var shot = Shot(start: s.start, duration: s.dur, cells: [])
            shot.chapter = owner[i]
            shot.ease = s.energy > 0.62 ? .settle : .drift
            let opens = i > 0 && owner[i] != owner[i - 1]
            if let f = faces, i >= f.at, i < f.at + f.who.count {
                shot.cells = [portrait(c, step: i - f.at, of: f.who.count, aspect: p.aspect)]; shot.ease = .drift
                shot.why = "faces of the year: same place, same size, another day"
                if i > f.at { p.shots.append(shot); continue }
            } else if let l = leaps[i] {
                build(l, &shot, c, s, aspect: p.aspect)
                if l.number > 0 { story.since += 1; p.shots.append(shot); continue }
            } else if let piece = pieces[i], build(piece, &shot, c, s, evs[owner[i]], before: owner[i] > 0 && owner[i] < evs.count ? evs[owner[i] - 1] : nil, used: &taken, m: m, aspect: p.aspect, index: i, q: q) {
                log.append("\(piece.rawValue) at \(String(format: "%.1f", s.start))")
                if i > 0, piece != .quad, s.first || s.drop { shot.transition = Transition(.flash, 0.6) }
                story.since = 0; p.shots.append(shot); continue
            } else if c.mates.isEmpty, Self.odd(c.item, p.aspect), owner[i] < evs.count, present(c, s, evs[owner[i]], &shot, used: &taken, m: m, aspect: p.aspect, index: i, titled: opens && brief.chapterTitles, q: q) {
                log.append("\(ways.last!.rawValue) at \(String(format: "%.1f", s.start))")
            } else if !c.mates.isEmpty {
                shot.layout = .trio
                let three = [c.mates[0], c, c.mates[1]], T = m.beatPeriod
                let step = s.beats >= 4 ? T : T / 2
                for (k, x) in three.enumerated() {
                    var cell = frame(x, slot: s, aspect: p.aspect / 3, index: i + k)
                    cell.delay = q(Double(k) * step); shot.cells.append(cell)
                }
            } else {
                var cell = frame(c, slot: s, aspect: p.aspect, index: i)
                if !c.burst.isEmpty, s.energy > 0.55, s.dur > 1.0, c.burst.count >= 6 {
                    let half = m.beatPeriod / (m.bpm > 125 ? 2 : 4)
                    let n = min(c.burst.count, max(4, Int(s.dur / half)))
                    let pick = (0..<n).map { c.burst[$0 * (c.burst.count - 1) / max(1, n - 1)] }
                    cell.item = pick[0]; cell.burst = Array(pick.dropFirst()); cell.burstStep = s.dur / Double(n); cell.parallax = 0
                    cell.to = cell.from; cell.to.zoom *= 1.05
                }
                shot.cells = [cell]
            }
            // --- sound
            if brief.originalSound, c.isVideo, shot.single, let snd = c.sound, s.dur > 1.7, s.start - soundAt > 11, c.soundLevel > 0.07 {
                shot.sound = ["water", "birds"].contains(snd) ? 0.5 : 0.95
                shot.cells[0].rateIn = 1; shot.cells[0].rateOut = 1
                shot.cells[0].sourceIn = max(0.1, min(c.item.duration - s.dur - 0.2, c.at - s.dur * 0.45))
                soundAt = s.start
            } else if brief.originalSound, opens, c.isVideo, c.ambient, s.dur > 1.5, shot.single, shot.cells[0].rateIn == 1, shot.cells[0].rateOut == 1 {
                shot.sound = 0.22        // a new place: for a moment you hear where you are
            }
            // --- transition into this shot
            if i > 0 { shot.transition = p.shots[i - 1].layout == .map ? Transition(.flash, 0.5) : connect(chosen[i - 1], c, before: slots[i - 1], s, chapter: opens, beat: m.beatPeriod, &story) }
            // --- kicks on strong beats inside longer shots
            if s.energy > 0.72, s.beats >= 3, shot.sound == 0 {
                for (b, t) in m.beats.enumerated() where t > s.start + 0.2 && t < s.start + s.dur - 0.15 && m.beatStrength[b] > 0.62 { shot.pulses.append(.init(time: q(t) - s.start, strength: m.beatStrength[b] * 0.7)) }
            }
            if shot.why.isEmpty { shot.why = reason(c, s, opens: opens, prologue: i < nIntro) }
            p.shots.append(shot)
        }
        trace(&p, chosen, slots, skip: faces.map { $0.at..<$0.at + $0.who.count }, leaps: Set(leaps.keys))
        // --- chapters and titles
        for k in evs.indices {
            let sh = p.shots.filter { $0.chapter == k }
            guard let a = sh.first, let z = sh.last, let named = sh.first(where: { $0.layout != .map }) else { p.chapters.append(.init(title: "", sub: "", from: 0, to: 0)); continue }
            let pro = nIntro > 0 && k == evs.count - 1
            p.chapters.append(.init(title: pro ? "Prologue" : evs[k].title, sub: pro ? "" : evs[k].sub, from: a.start, to: z.end))
            if !pro, brief.chapterTitles, evs.count > 1 {
                // it has gone before panels, prints or a gallery begin
                let next = sh.first { $0.start > named.start && [.quad, .prints, .gallery].contains($0.layout) }?.start ?? z.end
                let d = min(4.2, next - named.start - 0.2)
                if d > 1.6 { p.titles.append(Title(text: evs[k].title, sub: evs[k].sub, start: named.start + 0.12, duration: d)) }
            }
        }
        if wide, all.last!.date - all.first!.date > 150 * 86400 { ruler(&p, evs, from: all.first!.date, to: all.last!.date) }
        if let openAt { open(&p, at: openAt, evs: evs, all: all, nIntro: nIntro) }
        if wall { finale(&p, all, from: all.first!.date, to: all.last!.date, counts: numbers(items, analyses), m) }
        tricks(&p, chosen, slots, m, pieces: pieces, skip: faces.map { $0.at..<$0.at + $0.who.count }, leaps: Set(leaps.keys), q: q)
        apart(&p, shun: Dictionary(all.filter(\.isVideo).map { ($0.item.id, $0.shun) }) { a, _ in a })
        sides(&p, chosen)
        p.titles.sort { $0.start < $1.start }
        return p
    }

    var rulers: [Int: Ruler] = [:]
    /// The film opens by running back to its first day.
    var back = false
    var homeAt: (Double, Double)?
    /// Where most of the days were spent.
    static func livingAt(_ c: [Candidate]) -> (Double, Double)? {
        guard let h = home(c) else { return nil }
        let days = Dictionary(grouping: c.filter { $0.item.lat != nil }, by: { Int($0.date / 86400) }).values.compactMap { place($0) }.filter { Places.shared.name($0.0, $0.1) == h }
        return days.isEmpty ? nil : (days.map(\.0).sorted()[days.count / 2], days.map(\.1).sorted()[days.count / 2])
    }
    var heroPool: [Candidate] = []
    /// Somebody clicked and is waiting: fewer candidates, known cut-outs first, and an end to it.
    var hasty = false

    /// How much of a big centred title a subject would hide, and the height at which that is best.
    static func titleSpot(_ m: CGImage, look: Look) -> (Double, Double)? {
        let W = 96, H = 54
        var px = [UInt8](repeating: 0, count: W * H)
        let a = Double(m.width) / Double(m.height), A = 16.0 / 9
        px.withUnsafeMutableBytes { q in
            let c = CGContext(data: q.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            let hh = Double(W) / a
            c?.draw(m, in: a < A ? CGRect(x: 0, y: (Double(H) - hh) / 2, width: Double(W), height: hh) : CGRect(x: 0, y: 0, width: Double(W), height: Double(H)))
        }
        var best: (Double, Double)?
        for yc in stride(from: 0.30, through: 0.5, by: 0.04) {
            var hid = 0.0, n = 0.0
            for y in Int((yc - 0.22) * Double(H))..<Int((yc + 0.22) * Double(H)) where y >= 0 && y < H { for x in Int(0.12 * Double(W))..<Int(0.88 * Double(W)) { hid += px[y * W + x] > 100 ? 1 : 0; n += 1 } }
            let r = hid / max(1, n)
            if r < 0.03 { continue }      // nobody touches the letters: no point
            if best == nil || abs(r - 0.14) < abs(best!.0 - 0.14) { best = (r, yc) }
        }
        return best
    }

    /// Composition and camera move for one picture.
    func frame(_ c: Candidate, slot s: Slot, aspect A: Double, index: Int) -> Cell {
        var cell = Cell(item: c.item)
        let a = c.item.aspect, f = c.look.focus
        let w = min(1, A / a), h = min(1, a / A)
        cell.fx = f.cx; cell.fy = f.cy
        let hasFace = (c.look.faces.first?.area ?? 0) > 0.002
        // faces sit a little above the middle
        // and hair, hats and helmets stay in the picture (face boxes end at the forehead)
        let cy0 = Self.aim(c.look, w, h).1
        let target = Framing(cx: f.cx, cy: cy0, zoom: 1)
        // exposure: pull towards a common middle without killing night scenes
        let l = c.look.luma
        cell.ev = max(-0.35, min(0.55, log2(max(0.22, 0.43) / max(0.16, l)) * 0.42))
        if l < 0.14 { cell.ev = min(cell.ev, 0.2) }
        let calm = 1 - s.energy, sign = index % 2 == 0 ? 1.0 : -1.0
        if c.isVideo {
            // handheld video already moves; stay still, leave room
            cell.from = Framing(cx: target.cx, cy: target.cy, zoom: 1.0); cell.to = cell.from
            if s.dur > 2.5, abs(c.panX) < 0.05 { cell.to.zoom = 1.035 }
            let d = c.item.duration
            // slow motion where there are frames for it, ramps where the music asks
            if c.item.fps >= 49, c.motion > 0.10, s.energy > 0.35 || calm > 0.7 {
                let slow = c.item.fps >= 99 ? 0.4 : 0.5
                if s.energy > 0.66, s.dur > 1.3, rng.unit() < 0.55 { cell.rateIn = 2.4; cell.rateOut = slow; cell.knee = 0.34 }
                else if s.energy < 0.8 || c.motion > 0.35 { cell.rateIn = slow; cell.rateOut = slow }
            }
            let used = cell.sourceTime(s.dur, s.dur) - cell.sourceIn
            let lead = cell.rateIn != cell.rateOut ? 0.62 : 0.4
            cell.sourceIn = max(0.05, min(d - used - 0.15, c.at - used * lead))
            cell.path = path(c, A, from: cell.sourceIn, to: cell.sourceIn + used)
            return cell
        }
        let amount = min(0.16, 0.030 + 0.022 * s.dur)
        let portraitCrop = h < 0.62
        if portraitCrop {
            // glide along an upright picture and arrive at the point of interest
            let reach = hasFace || c.look.people > 0 ? min(0.13, 0.028 * s.dur + 0.03) : min(0.30, 0.055 * s.dur + 0.04)
            let up = f.cy < 0.5
            // … without starting in the middle of a head
            let glide = up && hasFace ? min(reach, max(0.015, c.look.faces[0].y - 0.55 * c.look.faces[0].h - (target.cy - h / 2))) : reach
            cell.from = Framing(cx: target.cx, cy: target.cy + (up ? glide : -glide), zoom: 1.02)
            cell.to = Framing(cx: target.cx, cy: target.cy, zoom: 1.05)
            cell.parallax = 0.5; cell.parallaxDir = [0, up ? 1 : -1]
        } else if hasFace || c.look.people > 0 {
            let push = index % 3 != 2
            let bigFace = (c.look.faces.first?.h ?? 0) > 0.34
            let amount = bigFace ? amount * 0.4 : amount
            let z0 = (bigFace ? 1.0 : 1.03) + (hasFace && (c.look.faces.first!.area < 0.012) && c.item.width > 5000 ? 0.18 : 0)
            let near = Framing(cx: target.cx, cy: target.cy, zoom: z0 + amount), far = Framing(cx: 0.5 + (target.cx - 0.5) * 0.6, cy: 0.5 + (target.cy - 0.5) * 0.6, zoom: z0)
            cell.from = push ? far : near; cell.to = push ? near : far
            cell.parallax = 0.8 + 0.2 * calm; cell.parallaxDir = [sign, 0]
        } else {
            let sway = min(0.09, 0.018 * s.dur + 0.02) * sign
            cell.from = Framing(cx: 0.5 - sway, cy: 0.5 + (target.cy - 0.5) * 0.4, zoom: 1.10); cell.to = Framing(cx: 0.5 + sway, cy: 0.5 + (target.cy - 0.5) * 0.4, zoom: 1.10 + amount * 0.5)
            cell.parallax = 0.7 + 0.2 * calm; cell.parallaxDir = [sign, 0]
        }
        // depth takes a moment to be seen; in a flash of a second it only disturbs
        if s.dur < 1.15 { cell.parallax = 0 }
        return cell
    }

    /// Puts another picture into an existing shot, framed and timed for that slot.
    public static func recast(_ p: inout Project, shot i: Int, with m: MediaItem, analysis: (Analysis, [Float])?, at time: Double? = nil, brief: Brief = Brief()) {
        guard p.shots.indices.contains(i) else { return }
        var b = brief; b.must = [m.id]
        let d = Director(b)
        var c: Candidate
        if let a = analysis {
            let all = d.candidates([m], [m.id: a])
            c = (time.flatMap { t in all.min { abs($0.at - t) < abs($1.at - t) } } ?? all.max { $0.score < $1.score }) ?? Candidate(item: m, look: a.0.look, emb: [], date: m.date)
        } else { c = Candidate(item: m, look: Look(), emb: [], date: m.date) }
        if let time { c.at = time }
        c.burst = []; c.mates = []
        var s = p.shots[i]
        let e = p.music?.energy(at: s.start) ?? 0.5
        let slot = Slot(start: s.start, dur: s.duration, energy: e, beats: 4, section: 0, first: false, drop: false, phrase: false)
        var x = d.frame(c, slot: slot, aspect: p.aspect, index: i)
        if [.quad, .prints, .gallery, .rewind, .wall].contains(s.layout), s.cells.indices.contains(s.hero) {
            // the piece stays, another picture takes the main part
            x.delay = s.cells[s.hero].delay; x.parallax = 0; x.rateIn = 1; x.rateOut = 1; x.steady = false
            s.cells[s.hero] = x; s.tiles.removeAll { $0.item.id == m.id }; s.why = "you chose the main picture"
        } else {
            s.cells = [x]; s.tiles = []; s.layout = .full; s.sound = 0; s.why = "you chose this one"; s.pop = nil; s.route = nil; s.mark = 0; s.dive = 0; s.stand = nil
            // a picture that would lose its head is shown whole
            if odd(m, p.aspect), brief.upright != .fill, !d.fills(c, p.aspect, from: x.sourceIn, to: x.sourceIn + s.duration) {
                s.layout = .whole; s.stand = Stand(); s.cells[0].parallax = 0; s.cells[0].path = nil
                s.cells[0].from = Framing(); s.cells[0].to = Framing(cx: 0.5, cy: 0.5, zoom: 1.035)
            }
        }
        s.run = nil; p.shots[i] = s
    }

    func reason(_ c: Candidate, _ s: Slot, opens: Bool, prologue: Bool) -> String {
        var r: [String] = []
        if s.drop { r.append("the music opens up here") }
        if opens { r.append(c.scenic > 0.5 ? "sets the scene for a new chapter" : "starts a new chapter") }
        if prologue { r.append("prologue: one of the strongest pictures of the film") }
        if let x = c.sound, c.soundLevel > 0.07 { r.append(["laughter": "someone laughs", "singing": "someone sings", "speech": "someone talks", "cheering": "cheering", "shout": "shouting", "water": "the sound of water", "birds": "birds"][x] ?? x) }
        if c.look.faces.contains(where: \.smile) { r.append("a smile") }
        if !c.mates.isEmpty { r.append("three upright pictures side by side") }
        if !c.burst.isEmpty { r.append("burst of \(c.burst.count) frames") }
        if c.isVideo, c.motion > 0.35 { r.append("lots of movement") }
        if c.look.aesthetic > 0.45 { r.append("strong composition") }
        if r.isEmpty { r.append(s.energy > 0.6 ? "keeps the pace" : "a quiet moment") }
        return r.joined(separator: ", ")
    }
}
