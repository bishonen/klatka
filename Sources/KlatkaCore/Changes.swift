import Foundation

/// How well something would do in one place of a film.
public struct Fit: Identifiable, Sendable {
    public var id: String { item.id }
    public let item: MediaItem
    /// Video: the second that suits best.
    public let at: Double?
    /// Nil for what the director would never choose by itself.
    public let score: Double?
    /// Already somewhere in the film.
    public let used: Bool
}

/// Changes to a finished film that leave the rest of it alone.
extension Director {
    /// What a shot says that only fills a gap: if the shot next to it gets still shorter, this one takes the time.
    public static let filler = "fills the time that was free here"
    public typealias Seen = [String: (Analysis, [Float])]

    /// The choices a film was made with, for making a small part of it again.
    static func brief(of p: Project) -> Brief {
        var b = p.material?.brief ?? Brief(); b.width = p.width; b.height = p.height; b.fps = p.fps; b.design = p.design; b.language = p.language; b.must = []; return b
    }
    /// The days a chapter tells about.
    public static func days(_ p: Project, chapter c: Int) -> ClosedRange<Double>? {
        let d = p.shots.filter { $0.chapter == c }.flatMap { $0.cells.map(\.item.date) } + (p.bench.indices.contains(c) ? p.bench[c].map(\.date) : [])
        return d.min().map { $0...d.max()! }
    }

    // MARK: What else could be here

    private static func embedding(_ c: Cell, _ an: Seen) -> [Float] {
        guard let (a, e) = an[c.item.id] else { return [] }
        guard c.item.kind == .video, !a.moments.isEmpty else { return e }
        let k = a.moments.indices.min { abs(a.moments[$0].time - c.sourceIn - 0.7) < abs(a.moments[$1].time - c.sourceIn - 0.7) }!, n = Sight.size
        return e.count >= (k + 1) * n ? Array(e[k * n..<(k + 1) * n]) : []
    }

    /// Candidates in the order in which they suit a place of the film: good ones first that nobody has seen yet, that differ from their neighbours and fit the time and the music.
    func rank(_ p: Project, _ i: Int, _ cands: [Candidate], analyses an: Seen, kind: MediaKind? = nil) -> [(Candidate, Double)] {
        let s = p.shots[i], A = p.aspect, e = p.music?.energy(at: s.start) ?? 0.5
        let near = [i - 1, i + 1].filter { p.shots.indices.contains($0) }.map { p.shots[$0] }, looks = near.map { Self.embedding($0.cells[$0.hero], an) }
        let dates = near.filter { $0.chapter == s.chapter }.map(\.item.date), span = Self.days(p, chapter: s.chapter) ?? (s.item.date...s.item.date), wide = max(600, span.upperBound - span.lowerBound)
        let lo = dates.min() ?? span.lowerBound, hi = dates.max() ?? span.upperBound
        var shown: [String: [(Double, Double)]] = [:]
        for (k, x) in p.shots.enumerated() where k != i { for c in x.cells { shown[c.item.id, default: []].append(c.item.kind == .video ? Self.seen(c, x.duration) : (0, 0)) } }
        func value(_ c: Candidate) -> Double {
            var v = 2.3 * min(1.5, c.score) - 0.75 * abs(c.energy - e)
            if c.isVideo {
                v += 0.5 * brief.video; if c.item.duration < s.duration + 0.4 { v -= 1.5 }
                let a = c.at - s.duration * 0.4, z = a + s.duration
                if let u = shown[c.item.id] { v -= 0.2 * Double(min(3, u.count)); if u.contains(where: { a < $0.1 + 0.2 && z > $0.0 - 0.2 }) { v -= 1.6 } }
            } else if shown[c.item.id] != nil { v -= 1.8 }
            if !Self.fits(c, aspect: A) { v -= 0.35 }
            for (x, l) in zip(near, looks) { v -= 2.4 * max(0, Sight.alike(c.emb, l) - 0.7); if x.item.id == c.item.id { v -= 0.7 } }
            let off = c.date < lo ? lo - c.date : c.date > hi ? c.date - hi : 0
            v -= min(0.9, off / wide * 1.4)
            return v
        }
        return cands.filter { kind == nil || $0.item.kind == kind }.map { ($0, value($0)) }.sorted { $0.1 > $1.1 }
    }

    /// Everything there is for one place of the film, the best first. What the director would leave out comes last, the nearest in time first.
    public static func fitting(_ p: Project, shot i: Int, items: [MediaItem], analyses an: Seen, kind: MediaKind? = nil) -> [Fit] {
        guard p.shots.indices.contains(i) else { return [] }
        let d = Director(brief(of: p)), now = p.shots[i].cells[p.shots[i].hero].item, list = items.filter { $0.id != now.id && (kind == nil || $0.kind == kind) }
        let used = Set(p.shots.flatMap { $0.cells.map(\.item.id) })
        var seen = Set<String>(), out: [Fit] = []
        for (c, v) in d.rank(p, i, d.candidates(list, an), analyses: an) where seen.insert(c.item.id).inserted { out.append(Fit(item: c.item, at: c.isVideo ? c.at : nil, score: v, used: used.contains(c.item.id))) }
        out += list.filter { !seen.contains($0.id) }.sorted { abs($0.date - now.date) < abs($1.date - now.date) }.map { Fit(item: $0, at: nil, score: nil, used: used.contains($0.id)) }
        return out
    }

    /// Puts the best new picture into a shot. False when there is nothing suitable.
    @discardableResult
    static func fill(_ p: inout Project, shot i: Int, _ cands: [Candidate], analyses an: Seen, kind: MediaKind? = nil, with d: Director, why: String) -> Bool {
        guard let c = d.rank(p, i, cands, analyses: an, kind: kind).first?.0 else { return false }
        let old = p.shots[i].item, sound = p.shots[i].transition
        recast(&p, shot: i, with: c.item, analysis: an[c.item.id], at: c.isVideo ? c.at : nil, brief: d.brief)
        p.shots[i].why = why; p.shots[i].transition = sound; p.shots[i].run = nil
        let k = p.shots[i].chapter
        if p.bench.indices.contains(k) { p.bench[k].removeAll { $0.id == c.item.id }; if old.id != c.item.id, !p.bench[k].contains(where: { $0.id == old.id }), !p.shots.contains(where: { $0.cells.contains { $0.item.id == old.id } }) { p.bench[k].append(old) } }
        return true
    }

    /// Takes a stretch of time from one end of a shot and puts a new picture there. Returns where the new shot is.
    public static func make(room t: Double, _ p: inout Project, shot i: Int, front: Bool, items: [MediaItem], analyses an: Seen, kind: MediaKind? = nil) -> Int? {
        guard p.shots.indices.contains(i) else { return nil }
        let s = p.shots[i], gap = front ? t - s.start : s.end - t
        guard gap > 0.2, s.duration - gap > 0.2 else { return nil }
        var r = p, new = Shot(start: front ? s.start : t, duration: gap, cells: [s.cells[s.hero]]); new.chapter = s.chapter
        if front { r.shots[i].start = t; r.shots[i].duration = s.end - t; new.transition = s.transition; r.shots[i].transition = Transition(); r.shots.insert(new, at: i); r.shots[i + 1].settle() }
        else { r.shots[i].duration = t - s.start; r.shots[i].settle(); r.shots.insert(new, at: i + 1) }
        let k = front ? i : i + 1, d = Director(brief(of: p))
        guard fill(&r, shot: k, d.candidates(items, an), analyses: an, kind: kind, with: d, why: filler) else { return nil }
        for j in [k, k + 1] where r.shots.indices.contains(j) && j > 0 { r.shots[j].transition.duration = min(r.shots[j].transition.duration, 0.8 * min(r.shots[j].duration, r.shots[j - 1].duration)) }
        p = r; return k
    }

    // MARK: Chapters

    /// Another choice of pictures for the shots `which`. With a kind, only shots of the other kind change. Returns how many did.
    public static func renew(_ p: inout Project, shots which: [Int], items: [MediaItem], analyses an: Seen, kind: MediaKind? = nil) -> Int {
        let d = Director(brief(of: p)), all = d.candidates(items, an); var n = 0
        let list = which.filter { i in p.shots.indices.contains(i) && !p.shots[i].locked && p.shots[i].single && p.shots[i].cells.count == 1 && i != p.shots.count - 1 && !p.titles.contains { $0.style == .hero && $0.start < p.shots[i].end - 0.2 && $0.end > p.shots[i].start + 0.2 } && (kind == nil || p.shots[i].item.kind != kind) }
        // what was here before doesn't come back in another place
        var gone = Set(list.map { p.shots[$0].item.id })
        for i in list {
            let left = all.filter { kind == .video || !gone.contains($0.item.id) }
            // the same clip again only from a part nobody has seen
            guard let (c, v) = d.rank(p, i, left, analyses: an, kind: kind).first, v > (kind == nil ? -2 : -0.9) else { continue }
            if fill(&p, shot: i, [c], analyses: an, with: d, why: kind == .video ? "a video instead of the photo" : kind == .photo ? "a photo instead of the video" : "another choice") { n += 1; gone.insert(c.item.id) }
        }
        return n
    }

    /// The stretches of a film that belong to a chapter, without the opening and the ending, which stay where they are.
    public static func blocks(_ p: Project) -> [(chapter: Int, shots: Range<Int>)] {
        let hero = p.titles.first { $0.style == .hero }.flatMap { p.shotIndex(at: $0.start + 0.05) }.map { $0 + 1 } ?? 0
        var r: [(Int, Range<Int>)] = []
        for i in hero..<max(hero, p.shots.count - 1) { if let l = r.last, l.0 == p.shots[i].chapter { r[r.count - 1].1 = l.1.lowerBound..<i + 1 } else { r.append((p.shots[i].chapter, i..<i + 1)) } }
        return r.map { (chapter: $0.0, shots: $0.1) }
    }

    /// Lets a chapter change places with the one before or after it. Its shots keep their lengths and stay on the beat.
    public static func move(_ p: inout Project, chapter c: Int, by step: Int) -> Bool {
        let b = blocks(p); guard let k = b.firstIndex(where: { $0.chapter == c }), b.indices.contains(k + step), abs(step) == 1 else { return false }
        let a = b[min(k, k + step)], z = b[max(k, k + step)], s = p.shots, t0 = s[a.shots.lowerBound].start, t1 = s[z.shots.lowerBound].start, t2 = s[z.shots.upperBound - 1].end
        let fps = p.fps, beats = p.music?.beats ?? [], first = z.shots.count
        func on(_ t: Double) -> Double { let n = beats.min { abs($0 - t) < abs($1 - t) } ?? t; return ((abs(n - t) < 0.2 ? n : t) * fps).rounded() / fps }
        var new = Array(s[z.shots]) + Array(s[a.shots])
        for i in new.indices { new[i].start = i == 0 ? t0 : on(new[i].start + (i < first ? t0 - t1 : t2 - t1)) }
        for i in new.indices { new[i].duration = (i + 1 < new.count ? new[i + 1].start : t2) - new[i].start }
        guard new.allSatisfy({ $0.duration > 0.15 }) else { return false }
        // the way out of the opening belongs to the opening
        if [.into, .split].contains(new[first].transition.kind) { let x = new[0].transition; new[0].transition = new[first].transition; new[first].transition = x }
        for i in p.titles.indices where p.titles[i].style != .hero && p.titles[i].start >= t0 - 0.05 && p.titles[i].start < t2 - 0.05 { p.titles[i].start += p.titles[i].start < t1 - 0.05 ? t2 - t1 : t0 - t1 }
        p.titles.sort { $0.start < $1.start }
        let open = a.shots.lowerBound, end = p.shots.count - 1
        p.shots.replaceSubrange(a.shots.lowerBound..<z.shots.upperBound, with: new)
        // the opening and the ending go with whatever is next to them now
        for i in 0..<open where p.shots[i].chapter == a.chapter { p.shots[i].chapter = z.chapter }
        if p.shots[end].chapter == z.chapter, z.shots.upperBound == end { p.shots[end].chapter = a.chapter }
        p.rechapter(); return true
    }

    // MARK: Beginning and ending

    /// Which opening a film has. Nil without a title.
    public static func opening(of p: Project) -> Opening? {
        guard let t = p.titles.first(where: { $0.style == .hero }), let i = p.shotIndex(at: t.start + 0.05) else { return nil }
        if p.shots[i].layout == .letters { return .letters }; if p.shots[i].layout == .rewind { return .rewind }
        switch t.motion {
        case .trace: return .trace
        case .beat: return .beat
        case .hold: return i + 1 < p.shots.count && p.shots[i + 1].transition.kind == .split ? .split : .simple
        case .rise: return t.behind ? .behind : .simple
        }
    }
    public static func ending(of p: Project) -> Ending { switch p.shots.last?.layout { case .wall: .wall; case .prints: .prints; case .rewind: .rewind; default: .simple } }

    /// Another beginning for a finished film. Everything after it stays, only a very short one takes some time from the shots that follow.
    public static func reopen(_ p: inout Project, as way: Opening, items: [MediaItem], analyses an: Seen) throws {
        var r = p, b = brief(of: p); let hero = p.titles.first { $0.style == .hero }
        b.opening = way; b.title = hero?.text ?? p.title; if let s = hero?.sub, !s.isEmpty { b.subtitle = s }
        guard !b.title.isEmpty else { throw KlatkaError("Give the film a title first, the beginning is made around it.") }
        guard way != .auto, p.music != nil, p.shots.count > 4 else { return }
        let d = Director(b), all = d.candidates(locate(items), an); guard all.count >= 6 else { throw KlatkaError("There are too few pictures from this film's time in the open folder.") }
        d.hasty = true; d.heroPool = Array(all.filter { !$0.isVideo && $0.item.aspect > 1.2 }.sorted { $0.score + $0.scenic * 0.5 > $1.score + $1.scenic * 0.5 }.prefix(400))
        let i = hero.flatMap { p.shotIndex(at: $0.start + 0.05) } ?? 0, was = r.shots[i], need = way == .rewind ? 5.6 : 3.2
        r.titles.removeAll { ($0.style == .hero) || ($0.style == .counter && $0.start < was.end && $0.end > was.start) }
        if [.into, .split].contains(r.shots[i + 1].transition.kind) { r.shots[i + 1].transition = Transition() }
        while r.shots[i].duration < need, i + 3 < r.shots.count, !r.shots[i + 1].locked { let x = r.shots.remove(at: i + 1); r.shots[i].duration += x.duration }
        guard r.shots[i].duration >= need - 0.6 else { throw KlatkaError("There is too little time at the beginning for this. Unlock the shots after it, or make the first one longer.") }
        var s = r.shots[i]; let slot = Slot(start: s.start, dur: s.duration, energy: 0.2, beats: 8, section: 0, first: true, drop: false, phrase: true)
        // the picture stays if it can carry a title, otherwise the best view that isn't in the film yet
        if ![.letters, .rewind].contains(s.layout), s.cells.count == 1, s.item.kind == .photo || s.item.duration > s.duration + 0.3 { s.cells[0].delay = 0 }
        else {
            let used = Set(r.shots.enumerated().filter { $0.offset != i }.flatMap { $0.element.cells.map(\.item.id) })
            func v(_ c: Candidate) -> Double { c.score + 0.6 * c.scenic - (c.look.faces.first?.h ?? 0) - (used.contains(c.item.id) ? 1 : 0) }
            guard let c = all.filter({ $0.mates.isEmpty && fits($0, aspect: p.aspect) && (!$0.isVideo || $0.item.duration > s.duration + 0.5) }).max(by: { v($0) < v($1) }) else { throw KlatkaError("No picture here can carry a title.") }
            var x = d.frame(c, slot: slot, aspect: p.aspect, index: 0); if c.isVideo { x.rateIn = 1; x.rateOut = 1; x.sourceIn = start(c, s.duration) }; s.cells = [x]
        }
        s.layout = .full; s.tiles = []; s.mark = 0; s.dive = 0; s.pop = nil; s.route = nil; s.stand = nil; s.run = nil; s.sound = 0; s.pulses = []; s.why = "the film's name"
        r.shots[i] = s
        let names = r.titles.filter { $0.style == .chapter && $0.start < s.end + 0.2 && $0.end > s.start }
        r.titles.removeAll { t in names.contains { $0.id == t.id } }
        let e = Event(from: all.first!.date, to: all.last!.date, cands: all)
        d.open(&r, at: i, evs: [e], all: all, nIntro: 0, names: false)
        guard opening(of: r) == way || way == .simple else {
            throw KlatkaError(way == .letters ? "This needs a few long enough videos, one for each letter, and there are too few here." : way == .behind ? (p.design == .quiet ? "Quiet lettering is too small to stand behind anybody. Choose another lettering first." : "Found nobody with a clean enough outline and room for big letters behind them.") : p.design == .quiet && way == .trace ? "Quiet lettering is too small for this. Choose another lettering first." : "This beginning doesn't work with these pictures.")
        }
        // chapter names that stood here come right after
        for var t in names { t.start = r.shots[i].end + (way == .letters ? 0.6 : 0.15); let end = r.chapters.first { $0.title == t.text }?.to ?? r.duration; t.duration = min(t.duration, end - t.start - 0.2); if t.duration > 1.3 { r.titles.append(t) } }
        r.titles.sort { $0.start < $1.start }; r.material?.brief.opening = way; r.rechapter(); p = r
    }

    /// Another ending for a finished film.
    public static func end(_ p: inout Project, as way: Ending, items: [MediaItem], analyses an: Seen) throws {
        guard way != .auto, let m = p.music, p.shots.count > 8 else { return }
        var r = p, b = brief(of: p); b.ending = way; b.wall = way != .simple
        let d = Director(b), items = locate(items), all = d.candidates(items, an); guard all.count >= 6 else { throw KlatkaError("There are too few pictures from this film's time in the open folder.") }
        var i = r.shots.count - 1; let old = r.shots[i]
        r.titles.removeAll { [.closing, .counter].contains($0.style) && $0.end > old.start + 0.3 }
        // the one picture everything ends with
        var s = old; s.cells = [old.cells[old.hero]]; s.cells[0].delay = 0; s.layout = .full; s.tiles = []; s.mark = 0; s.dive = 0; s.pop = nil; s.route = nil; s.stand = nil; s.run = nil
        if way != .simple {
            while s.duration < 9.4, i > 8, !r.shots[i - 1].locked, s.duration + r.shots[i - 1].duration < 14 { let x = r.shots.remove(at: i - 1); i -= 1; s.start = x.start; s.duration += x.duration }
            if s.cells[0].item.kind == .video, s.cells[0].item.duration > s.duration { s.cells[0].sourceIn = min(s.cells[0].sourceIn, s.cells[0].item.duration - s.duration - 0.2); s.cells[0].rateIn = 1; s.cells[0].rateOut = 1; s.cells[0].play = .forward }
            r.shots[i] = s; if r.title.isEmpty { r.title = b.title }
            d.finale(&r, all, from: all.first!.date, to: all.last!.date, counts: d.numbers(items, an), m)
            guard ending(of: r) == way else { throw KlatkaError(way == .wall ? "A wall needs at least 25 pictures, and there are fewer here." : "This ending needs more pictures, or more time at the end of the film.") }
        } else {
            r.shots[i] = s
            // the long shot becomes a few, so the film goes on until its last picture
            while r.shots[i].duration > 6.4 {
                let x = r.shots[i], want = x.start + 2.4, cut = m.beats.filter { $0 > x.start + 1.2 && $0 < x.end - 3 }.min { abs($0 - want) < abs($1 - want) } ?? want
                guard make(room: (cut * p.fps).rounded() / p.fps, &r, shot: i, front: true, items: items, analyses: an) != nil else { break }
                i += 1
            }
            r.shots[i].why = "the last picture"
        }
        r.material?.brief.ending = way; r.material?.brief.wall = way != .simple; r.titles.sort { $0.start < $1.start }; r.rechapter(); p = r
    }
}

extension Project {
    /// Chapters begin and end with their shots.
    public mutating func rechapter() {
        for c in chapters.indices { let s = shots.filter { $0.chapter == c }; if let a = s.map(\.start).min(), let z = s.map(\.end).max() { chapters[c].from = a; chapters[c].to = z } else { chapters[c].to = chapters[c].from } }
    }
}

extension Shot {
    /// After it became longer: a clip that would run out begins earlier.
    public mutating func stretch() {
        for k in cells.indices where cells[k].item.kind == .video {
            let c = cells[k], z = Director.seen(c, duration).1, over = z - (c.item.duration - 0.05)
            if over > 0 { cells[k].sourceIn = max(0, c.sourceIn - over) }
        }
    }
    /// After it became shorter: nothing in it may still wait for a moment that never comes.
    public mutating func settle() {
        pulses.removeAll { $0.time > duration - 0.1 }
        if let x = pop, x > duration - 0.3 { pop = nil }
        if mark > duration - 0.4, layout != .prints || mark < duration + 5 { mark = max(0.1, duration - 0.6) }
        let late = max(cells.map(\.delay).max() ?? 0, tiles.map(\.delay).max() ?? 0), room = max(0.05, duration * 0.6)
        if late > room { for k in cells.indices { cells[k].delay *= room / late }; for k in tiles.indices { tiles[k].delay *= room / late } }
        if cells.count == 1, cells[0].play == .stutter, cells[0].loop * Double(cells[0].loops) > duration { cells[0].play = .forward }
    }
}
