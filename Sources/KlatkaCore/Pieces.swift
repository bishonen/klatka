import Foundation

/// How the film ends.
public enum Ending: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto, wall, prints, rewind, simple
    public var id: String { rawValue }
    public var title: String { switch self { case .auto: "Automatic"; case .wall: "Wall of all pictures"; case .prints: "Prints rain on a table"; case .rewind: "Back to the first day"; case .simple: "On the last picture" } }
}

/// The big moments. A film has few of them, each has a place in the music, and none comes twice in a row.
enum Piece: String { case quad, prints, gallery, map }

extension Director {
    /// 0 … 1, how much a film shows off.
    var flair: Double { min(1, max(0, brief.flair)) }

    // MARK: Where they go

    /// Finds room for the big moments before the pictures are chosen: a few short shots become one longer one.
    func stage(_ slots: inout [Slot], _ owner: inout [Int], _ evs: [Event], _ m: MusicAnalysis, faces: inout (at: Int, who: [Candidate])?, openAt: Int?, nIntro: Int, tail: Int, aspect A: Double) -> [Int: Piece] {
        var out: [Int: Piece] = [:]
        guard flair > 0.04, m.duration > 25 else { return out }
        let T = m.beatPeriod < 0.415 ? m.beatPeriod * 2 : m.beatPeriod
        func busy(_ i: Int) -> Bool { faces.map { i >= $0.at - 1 && i <= $0.at + $0.who.count } ?? false }
        func left(_ k: Int) -> Int { owner.filter { $0 == k }.count }
        /// Joins slots from `i` on until they last long enough; nil when that would cost the chapter too much.
        func room(_ i: Int, _ lo: Double, _ hi: Double, keep: Int) -> Int? {
            var d = 0.0, n = 0
            while i + n < slots.count - tail, owner[i + n] == owner[i], !busy(i + n), out[i + n] == nil, d < lo { d += slots[i + n].dur; n += 1 }
            return d >= lo && d <= hi && left(owner[i]) - n + 1 >= keep ? n : nil
        }
        func take(_ i: Int, _ n: Int, _ p: Piece) {
            for _ in 1..<max(1, n) { slots[i].dur += slots[i + 1].dur; slots[i].beats += slots[i + 1].beats; slots[i].energy = max(slots[i].energy, slots[i + 1].energy); slots.remove(at: i + 1); owner.remove(at: i + 1) }
            if n > 1 { out = Dictionary(uniqueKeysWithValues: out.map { ($0.key > i ? $0.key - n + 1 : $0.key, $0.value) }); if let f = faces, f.at > i { faces!.at = f.at - n + 1 } }
            out[i] = p
        }
        let first = max(nIntro, (openAt ?? -1) + 1)

        // --- journeys: only when they are far, and never to where the film lives
        if brief.chapterTitles, WorldMap.world != nil {
            let homeAt = homePlace(evs)
            var trips: [(Double, Int)] = []
            for k in evs.indices where k < evs.count - (nIntro > 0 ? 1 : 0) {
                guard let b = Self.place(evs[k].cands), let a = k > 0 ? Self.place(evs[k - 1].cands) ?? homeAt : homeAt else { continue }
                if let h = homeAt, Places.km(h, b) < 70 { continue }
                let km = Places.km(a, b); if km > 160, let x = Places.shared.name(a.0, a.1), let y = Places.shared.name(b.0, b.1), x != y { trips.append((km, k)) }
            }
            var seen = Set<String>()
            for (_, k) in trips.sorted(by: { $0.0 > $1.0 }).prefix(1 + Int((flair * 2.4).rounded())) {
                guard let i = owner.firstIndex(of: k), i > first, i > 0, let b = Self.place(evs[k].cands), seen.insert(Places.shared.name(b.0, b.1) ?? "").inserted, let n = room(i, 2.7, 5.6, keep: 3) else { continue }
                take(i, n, .map)
            }
        }

        // --- the rest, at the start of a phrase, with air between them
        let bars = m.beats.indices.filter(m.isDownbeat).map { m.beats[$0] }
        let gap = 36 * pow(0.26, flair)
        var last = slots[min(first, slots.count - 1)].start - gap * 0.35, used: [Piece: Int] = [:], before: Piece?
        var i = first + 1
        while i < slots.count - tail - 1 {
            defer { i += 1 }
            let s = slots[i], k = owner[i]
            if let p = out[i] { last = s.start + s.dur; before = p; continue }
            // the chapter says its name first, then the pictures may do something special
            let titled = brief.chapterTitles && evs.count > 1, born = owner.firstIndex(of: k).map { slots[$0].start + (out[$0] == .map ? slots[$0].dur : 0) } ?? 0
            guard titled ? s.start - born >= 2.4 && !s.first : s.phrase || s.first else { continue }
            guard s.phrase || s.first || bars.contains(where: { abs($0 - s.start) < 0.07 }), !s.drop, !busy(i), s.start - last >= gap else { continue }
            // a map a moment later is enough
            if let next = out.keys.filter({ $0 > i }).min(), slots[next].start - s.start < gap * 0.5 { continue }
            let e = s.energy
            let menu: [(Piece, Double, Double, Double, Int)] = [      // weight, shortest, longest, pictures
                (.quad, e > 0.45 ? 1.3 : 0.25, max(3.3, 6 * T), max(5.4, 9 * T), 4),
                (.prints, e > 0.30 && e < 0.85 ? 1.0 : 0.3, 4.6, 8.2, 8),
                (.gallery, e < 0.72 ? 1.1 : 0.35, 4.4, 8.4, 8)]
            var w = menu.map { x in x.1 * pow(0.38, Double(used[x.0] ?? 0)) * (before == x.0 ? 0.08 : 1) }
            for _ in menu {
                var r = rng.unit() * w.reduce(0, +), j = 0
                for (q, x) in w.enumerated() { r -= x; if r <= 0 { j = q; break } }
                let x = menu[j]; w[j] = 0
                guard let n = room(i, x.2, x.3, keep: 3) else { continue }
                // enough different pictures for it, without robbing the chapter
                let have = Set(evs[k].cands.filter { $0.score > 0.2 && Self.fits($0, aspect: A) }.map(\.item.id)).count
                guard have > (left(k) - n) + x.4 + 3 else { continue }
                take(i, n, x.0); used[x.0, default: 0] += 1; before = x.0; last = slots[i].start + slots[i].dur
                break
            }
        }
        return out
    }

    /// Where most days were spent.
    func homePlace(_ evs: [Event]) -> (Double, Double)? { homeAt }

    // MARK: Building them

    /// Good pictures of a chapter that are not in the film yet, unlike each other, in the order they were taken.
    func more(_ e: Event, _ n: Int, like hero: Candidate, not used: inout Set<String>, aspect A: Double, stills: Bool) -> [Candidate] {
        var pick: [Candidate] = [hero]
        for limit in [0.80, 0.88, 0.95] {
            for c in e.cands.sorted(by: { v($0) > v($1) }) where pick.count <= n {
                guard !used.contains(c.item.id), c.mates.isEmpty, Self.fits(c, aspect: A), pick.allSatisfy({ $0.item.id != c.item.id && Sight.alike($0.emb, c.emb) < limit && abs($0.date - c.date) > 20 }) else { continue }
                pick.append(c)
            }
            if pick.count > n { break }
        }
        func v(_ c: Candidate) -> Double { c.score + (stills && c.isVideo ? -0.15 : 0) }
        pick.removeFirst(); pick.forEach { used.insert($0.item.id) }
        return pick.sorted { $0.date < $1.date }
    }

    /// The beat nearest to a moment of a shot, in seconds of that shot.
    func beat(_ m: MusicAnalysis, _ s: Slot, _ x: Double, from lo: Double = 0, to hi: Double = .infinity) -> Double {
        let t = m.beats.filter { $0 - s.start >= lo && $0 - s.start <= min(hi, s.dur) }.min { abs($0 - s.start - x) < abs($1 - s.start - x) }
        return t.map { $0 - s.start } ?? min(hi, max(lo, x))
    }

    func build(_ piece: Piece, _ shot: inout Shot, _ hero: Candidate, _ s: Slot, _ e: Event, before: Event?, used: inout Set<String>, m: MusicAnalysis, aspect A: Double, index i: Int, q: (Double) -> Double) -> Bool {
        let T = m.beatPeriod < 0.415 ? m.beatPeriod * 2 : m.beatPeriod
        // these end with one picture that fills the frame
        if piece != .map, Self.odd(hero.item, A), !Self.fits(hero, aspect: A) { return false }
        shot.pulses = []; shot.sound = 0
        func cell(_ c: Candidate, _ k: Int) -> Cell { var x = frame(c, slot: s, aspect: A, index: i + k); if c.isVideo { x.rateIn = 1; x.rateOut = 1; x.sourceIn = Self.start(c, s.dur) }; return x }
        switch piece {
        case .quad:
            let more = more(e, 3, like: hero, not: &used, aspect: A, stills: false); guard more.count == 3 else { return false }
            // round the middle, one per beat; the strongest comes last and takes over
            let step = s.dur > 7 * T || T > 0.62 ? (T > 0.62 ? T / 2 : T) : T / 2, land = beat(m, s, max(4 * step + T + Renderer.quadDive, s.dur * 0.66), from: 3 * step + 1.0, to: s.dur - 0.7)
            let ring = [0, 1, 3, 2], turn = Int(rng.next() % 4)
            var cells = [Cell?](repeating: nil, count: 4)
            for (k, c) in (more + [hero]).enumerated() { var x = cell(c, k); x.delay = q(Double(k) * step); if k < 3 { x.parallax = 0 }; x.steady = c.isVideo ? x.steady : false; cells[ring[(k + turn) % 4]] = x }
            shot.layout = .quad; shot.cells = cells.map { $0! }; shot.dive = ring[(3 + turn) % 4]; shot.mark = max(0.1, land - Renderer.quadDive); shot.ease = .settle
            shot.why = "four panels, one per beat, then the last one takes over"
        case .prints:
            let step = T > 0.62 ? T / 2 : T, n = min(9, max(5, Int((s.dur - Renderer.printDive - 1.5) / step)))
            let more = more(e, n - 1, like: hero, not: &used, aspect: A, stills: true); guard more.count >= 4 else { return false }
            shot.tiles = more.enumerated().map { k, c in var x = cell(c, k); x.delay = q(Double(k) * step); return x }
            var x = cell(hero, n); x.delay = q(Double(more.count) * step); x.parallax = 0; shot.cells = [x]
            shot.layout = .prints
            let land = beat(m, s, max(x.delay + T + Renderer.printDive, s.dur * 0.74), from: x.delay + Renderer.printDive + 0.2, to: s.dur - 0.7)
            shot.mark = max(x.delay + 0.15, land - Renderer.printDive); shot.ease = .drift
            shot.why = "prints fall on a table, one per beat"
        case .gallery:
            let more = more(e, min(8, max(5, Int(s.dur / 0.75))), like: hero, not: &used, aspect: A, stills: true); guard more.count >= 4 else { return false }
            shot.tiles = more.enumerated().map { cell($1, $0) }; var x = cell(hero, 9); x.parallax = 0; shot.cells = [x]; shot.layout = .gallery; shot.ease = .drift
            shot.mark = beat(m, s, s.dur * 0.80, from: 3, to: s.dur - 0.6)
            shot.why = "a flight past pictures of this chapter"
        case .map:
            guard let b = Self.place(e.cands), let a = before.flatMap({ Self.place($0.cands) }) ?? homeAt, let x = Places.shared.name(a.0, a.1), let y = Places.shared.name(b.0, b.1) else { return false }
            func say(_ n: String) -> String { Places.local[brief.language.rawValue]?[n] ?? n }
            shot.route = Route(from: .init(name: say(x), lat: a.0, lon: a.1), to: .init(name: say(y), lat: b.0, lon: b.1), km: Int(Places.km(a, b).rounded()))
            shot.cells = [cell(hero, 0)]; shot.layout = .map; shot.mark = beat(m, s, s.dur * 0.62, from: 1.2, to: s.dur - 0.9)
            shot.why = "the way there: \(Int(Places.km(a, b).rounded())) km as the crow flies"
        }
        return true
    }

    /// Makes something else of a shot. If it is too short for that, it takes the time of the shots after it.
    /// Returns false when the chapter has too few pictures or too little time.
    public static func reshape(_ p: inout Project, shot i: Int, into l: Layout, analyses an: [String: (Analysis, [Float])]) -> Bool {
        guard p.shots.indices.contains(i), let m = p.music, let piece = Piece(rawValue: l.rawValue) ?? (l == .full ? .quad : nil), piece != .map else { return false }
        var r = p, s = p.shots[i]
        let lead = s.cells[s.hero].item, fps = p.fps
        if l == .full {
            r.shots[i].layout = .full; r.shots[i].cells = [s.cells[s.hero]]
            recast(&r, shot: i, with: lead, analysis: an[lead.id]); r.shots[i].why = "one picture again"; p = r; return true
        }
        let T = m.beatPeriod < 0.415 ? m.beatPeriod * 2 : m.beatPeriod, need = piece == .quad ? max(3.0, 5.6 * T) : piece == .prints ? 4.5 : 4.2
        var gone: [MediaItem] = []
        while s.duration < need, i + 2 < r.shots.count, r.shots[i + 1].chapter == s.chapter, !r.shots[i + 1].locked { let x = r.shots.remove(at: i + 1); s.duration += x.duration; gone += x.cells.map(\.item) }
        guard s.duration >= need else { return false }
        var seen = Set<String>(), pool: [MediaItem] = []
        for x in [lead] + gone + s.cells.map(\.item) + s.tiles.map(\.item) + (r.bench.indices.contains(s.chapter) ? r.bench[s.chapter] : []) + r.shots.filter({ $0.chapter == s.chapter }).flatMap({ $0.cells.map(\.item) }) where seen.insert(x.id).inserted { pool.append(x) }
        var b = Brief(); b.must = [lead.id]; b.seed = UInt64(abs(s.start * 1000)); let d = Director(b)
        let c = d.candidates(pool, an.filter { seen.contains($0.key) }).sorted { $0.date < $1.date }
        guard let h = c.filter({ $0.item.id == lead.id && $0.mates.isEmpty }).max(by: { $0.score < $1.score }), let a = c.first, let z = c.last else { return false }
        let e = Event(from: a.date, to: z.date, cands: c), slot = Slot(start: s.start, dur: s.duration, energy: m.energy(at: s.start), beats: 8, section: 0, first: false, drop: false, phrase: true)
        s.pop = nil; s.tiles = []; s.route = nil; s.layout = .full
        // first with pictures that are nowhere else in the film, then with any of this chapter
        let elsewhere = Set(r.shots.enumerated().filter { $0.offset != i }.flatMap { $0.element.cells.map(\.item.id) + $0.element.tiles.map(\.item.id) })
        for taken in [elsewhere.union([lead.id]), [lead.id]] {
            var used = taken, x = s
            if d.build(piece, &x, h, slot, e, before: nil, used: &used, m: m, aspect: p.aspect, index: i, q: { ($0 * fps).rounded() / fps }) { r.shots[i] = x; p = r; return true }
        }
        return false
    }

    // MARK: Smaller tricks

    /// People stepping out of photographs, time running backwards, a second that repeats on the beat.
    func tricks(_ p: inout Project, _ c: [Candidate], _ slots: [Slot], _ m: MusicAnalysis, pieces: [Int: Piece], skip: Range<Int>?, leaps: Set<Int> = [], q: (Double) -> Double) {
        guard flair > 0.12 else { return }
        var at = pieces.keys.map { slots[$0].start }
        func free(_ i: Int, _ gap: Double) -> Bool { at.allSatisfy { abs($0 - slots[i].start) > gap } }
        func plain(_ i: Int) -> Bool { p.shots[i].layout == .full && p.shots[i].cells.count == 1 && p.shots[i].cells[0].burst.isEmpty && !(skip?.contains(i) ?? false) && !leaps.contains(i) && !p.titles.contains { $0.style == .hero && $0.start < p.shots[i].end && $0.end > p.shots[i].start } }
        let minutes = p.duration / 60, T = m.beatPeriod < 0.34 ? m.beatPeriod * 2 : m.beatPeriod

        // --- cut out of the photograph
        var left = Int((minutes * 2.6 * flair + 0.5).rounded()), tried = 0
        let people = p.shots.indices.dropLast().filter { i in
            guard plain(i), !c[i].isVideo, slots[i].dur >= 1.0, slots[i].dur < 4.2, slots[i].energy > 0.3, let f = c[i].look.faces.first else { return false }
            return f.area > 0.004 && f.area < 0.11 && c[i].look.faces.filter { $0.area > f.area * 0.25 }.count <= 2 && c[i].look.focus.w < 0.8
        }.sorted { c[$0].score + 0.3 * c[$0].joy + 0.2 * slots[$0].energy > c[$1].score + 0.3 * c[$1].joy + 0.2 * slots[$1].energy }
        for i in people where left > 0 && tried < 14 && free(i, 7) {
            tried += 1
            let item = c[i].item
            guard let info = Cutout.info(item) ?? Cutout.matte(item, image: { (try? Fetch.big(item)).flatMap { ImageIOHelper.load($0, maxPixel: 6600, orientation: ImageIOHelper.previewOrientation(item)) } })?.1, info.score >= 0.87 else { continue }
            p.shots[i].pop = q(beat(m, slots[i], slots[i].dur * 0.36, from: 0.28, to: slots[i].dur * 0.62)); p.shots[i].pulses = []
            p.shots[i].why += ", stepping out of the photograph on the beat"
            at.append(slots[i].start); left -= 1
        }

        // --- time
        var plays: [Play: Int] = [:]; let most = Int((minutes * 3.2 * flair + 0.4).rounded())
        let moving = p.shots.indices.dropLast().filter { i in plain(i) && c[i].isVideo && p.shots[i].sound == 0 && c[i].motion > 0.24 && c[i].shake < 0.45 && abs(c[i].panX) < 0.3 && !(i > 0 && c[i - 1].item.id == c[i].item.id) }
            .sorted { c[$0].motion + c[$0].joy * 0.6 + slots[$0].energy * 0.4 > c[$1].motion + c[$1].joy * 0.6 + slots[$1].energy * 0.4 }
        for i in moving where plays.values.reduce(0, +) < most && free(i, 6) {
            let s = slots[i], d = p.shots[i].duration
            var menu: [(Play, Double)] = []
            if s.energy > 0.55, d >= 3.2 * T, d < 6, s.phrase || s.first { menu.append((.stutter, 1.5)) }
            if d >= 1.3, d <= 3.6 { menu.append((.boomerang, 1)) }
            if d >= 1.5, d <= 4.2 { menu.append((.backward, 0.8)) }
            menu = menu.filter { plays[$0.0] ?? 0 < 3 }.map { ($0.0, $0.1 * pow(0.35, Double(plays[$0.0] ?? 0))) }
            guard !menu.isEmpty else { continue }
            var r = rng.unit() * menu.map(\.1).reduce(0, +), play = menu[0].0
            for x in menu { r -= x.1; if r <= 0 { play = x.0; break } }
            var x = p.shots[i].cells[0]
            if x.rateIn != x.rateOut { x.rateOut = x.rateIn > 1 ? 1 : x.rateIn; x.rateIn = x.rateOut }
            x.play = play
            if play == .stutter {
                x.rateIn = 1; x.rateOut = 1; x.loop = q(T); x.loops = d > 5.2 * T ? 3 : 2
                x.sourceIn = max(0.1, min(c[i].item.duration - d - 0.2, c[i].at - T * 0.6)); x.steady = false
                p.shots[i].pulses = (0..<x.loops).map { Accent(time: Double($0) * x.loop, strength: 0.9 + 0.5 * Double($0)) }
                p.shots[i].why = "the same second again and again, on the beat"
            } else {
                let used = x.straight(d, d) - x.sourceIn; x.sourceIn = max(0.1, min(c[i].item.duration - used - 0.2, c[i].at - used * 0.5))
                p.shots[i].why = play == .backward ? "time runs backwards" : "there and back again"
            }
            p.shots[i].cells[0] = x; plays[play, default: 0] += 1; at.append(s.start)
        }
    }

    /// The same tricks by hand.
    public static func play(_ s: inout Shot, _ k: Play, _ m: MusicAnalysis, fps: Double) {
        guard s.cells.count == 1 || s.cells.indices.contains(s.hero), s.cells[s.hero].item.kind == .video else { return }
        let T = m.beatPeriod < 0.34 ? m.beatPeriod * 2 : m.beatPeriod, d = s.duration
        var x = s.cells[s.hero]
        // the moment in the middle of the shot stays in the middle
        let centre = x.sourceTime(d / 2, d)
        if k != .forward, x.rateIn != x.rateOut { x.rateIn = 1; x.rateOut = 1 }
        x.play = k
        if k == .stutter {
            x.rateIn = 1; x.rateOut = 1; x.loop = (T * fps).rounded() / fps; x.loops = d > 5.2 * T ? 3 : 2; x.steady = false
            x.sourceIn = max(0, min(x.item.duration - d - 0.2, centre - T * 0.6)); s.pulses = (0..<x.loops).map { Accent(time: Double($0) * x.loop, strength: 0.9 + 0.5 * Double($0)) }
        } else { let used = x.straight(d, d) - x.sourceIn; x.sourceIn = max(0, min(x.item.duration - used - 0.1, centre - used / 2)) }
        s.cells[s.hero] = x
        if k != .forward { s.sound = 0 }
    }
    /// When a person should step out of a photograph: on the beat after a third of the shot.
    public static func popTime(_ s: Shot, _ m: MusicAnalysis, fps: Double) -> Double {
        let want = s.duration * 0.36, t = m.beats.filter { $0 - s.start > 0.25 && $0 - s.start < max(0.4, s.duration * 0.65) }.min { abs($0 - s.start - want) < abs($1 - s.start - want) }
        return ((t.map { $0 - s.start } ?? want) * fps).rounded() / fps
    }
    /// One letter per beat, half beat or quarter, all of them there with time to read.
    public static func steps(_ t: Title, _ m: MusicAnalysis) -> [Double] {
        let n = Double(max(1, t.text.filter { !$0.isWhitespace }.count)), T = m.beatPeriod, free = max(0.8, t.duration - 1.5)
        let step = [T * 2, T, T / 2, T / 4].first { $0 <= 0.62 && $0 * n <= free } ?? free / n, t0 = m.beats.first { $0 >= t.start } ?? t.start
        return (0..<Int(n)).map { t0 - t.start + Double($0) * step }
    }

    // MARK: Rewind

    /// All of the film's days, the newest first, for a camera that races back to the beginning.
    func rewind(_ shot: inout Shot, _ all: [Candidate], count n: Int, aspect A: Double, land: Double) -> Title {
        let hero = shot.cells[0].item.id, a = all.first!.date, z = all.last!.date
        var pick: [Candidate] = []
        // the best picture of every stretch of time
        let pool = all.filter { $0.mates.isEmpty && $0.item.id != hero && Self.fits($0, aspect: A) }
        for k in 0..<n {
            let x0 = a + (z - a) * Double(k) / Double(n), x1 = a + (z - a) * Double(k + 1) / Double(n)
            if let c = pool.filter({ $0.date >= x0 && $0.date <= x1 }).max(by: { $0.score < $1.score }) { pick.append(c) }
        }
        if pick.count < n * 2 / 3 { for c in pool.sorted(by: { $0.score > $1.score }) where pick.count < n { if !pick.contains(where: { $0.item.id == c.item.id }) { pick.append(c) } } }
        pick.sort { $0.date > $1.date }
        let s = Slot(start: 0, dur: 2, energy: 0.3, beats: 4, section: 0, first: false, drop: false, phrase: false)
        shot.tiles = pick.map { frame($0, slot: s, aspect: A, index: 0) }; shot.layout = .rewind; shot.mark = land; shot.transition = Transition(); shot.pulses = []; shot.sound = 0; shot.cells[0].parallax = 0; shot.cells[0].delay = 0
        // the date runs along
        let f = DateFormatter(); f.locale = brief.language.locale; f.timeZone = TimeZone(identifier: "UTC"); let long = z - a > 70 * 86400
        func say(_ d: Double) -> String { let x = Date(timeIntervalSince1970: d); f.dateFormat = long ? "LLLL" : "d MMMM"; let m = f.string(from: x); f.dateFormat = "yyyy"; return m + "|" + f.string(from: x) }
        var t = Title(text: "", start: shot.start, duration: land + 0.25, style: .counter)
        for k in 0...600 { let x = land * Double(k) / 600, i = min(pick.count - 1, Int(Renderer.rewound(shot, x).rounded())), l = say(pick[max(0, i)].date); if t.labels.last != l { t.labels.append(l); t.steps.append(x) } }
        return t
    }

    // MARK: Numbers

    /// What the film was made from, counted, not estimated.
    func numbers(_ items: [MediaItem], _ an: [String: (Analysis, [Float])]) -> [Count] {
        guard brief.numbers else { return [] }
        let real = items.filter { !(an[$0.id]?.0.look.utility ?? false) }
        let photos = real.filter { $0.kind == .photo }.count, films = real.filter { $0.kind == .video }.count, days = Set(real.map { Int($0.date / 86400) }).count
        var where_: [String: Int] = [:], known: [Int: String?] = [:]
        for m in real { if let la = m.lat, let lo = m.lon { let k = Int((la + 90) * 50) * 100_000 + Int((lo + 180) * 50); let n = known[k] ?? Places.shared.name(la, lo); known[k] = n; if let n { where_[n, default: 0] += 1 } } }
        let places = where_.values.filter { $0 >= 5 }.count
        func w(_ n: Int, _ pl: (String, String, String), _ de: (String, String), _ en: (String, String)) -> String {
            switch brief.language {
            case .pl: let t = n % 10, h = n % 100; return n == 1 ? pl.0 : (2...4).contains(t) && !(12...14).contains(h) ? pl.1 : pl.2
            case .de: return n == 1 ? de.0 : de.1
            default: return n == 1 ? en.0 : en.1
            }
        }
        return [Count(photos, w(photos, ("zdjęcie", "zdjęcia", "zdjęć"), ("Foto", "Fotos"), ("photo", "photos"))), Count(films, w(films, ("nagranie", "nagrania", "nagrań"), ("Video", "Videos"), ("video", "videos"))),
                Count(days, w(days, ("dzień", "dni", "dni"), ("Tag", "Tage"), ("day", "days"))), Count(places, w(places, ("miejsce", "miejsca", "miejsc"), ("Ort", "Orte"), ("place", "places")))].filter { $0.value > 1 }
    }
}
