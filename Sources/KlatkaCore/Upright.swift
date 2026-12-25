import Foundation

/// What to do with pictures of another shape than the film: phones are held upright, films are wide.
public enum Upright: String, Codable, CaseIterable, Sendable, Identifiable {
    case auto, whole, fill
    public var id: String { rawValue }
    public var title: String { switch self { case .auto: "In different ways"; case .whole: "Always whole"; case .fill: "Fill the frame" } }
}

extension Director {
    /// The ways an upright picture can be shown in a wide film.
    enum Way: String, CaseIterable { case fill, whole, side, back, into, echo, pair, three }

    /// So different in shape that filling the frame would leave less than about two thirds of it.
    public static func odd(_ m: MediaItem, _ A: Double) -> Bool { m.aspect < A * 0.66 || m.aspect > A * 1.6 }
    public static func upright(_ m: MediaItem, _ A: Double) -> Bool { m.aspect < A * 0.66 }

    /// How much of the crop the people need, at one moment: above 1, something is cut off.
    static func tight(_ l: Look, _ a: Double, _ A: Double) -> Double {
        let w = min(1, A / a), h = min(1, a / A)
        let f = l.faces.filter { $0.area > max(0.002, (l.faces.first?.area ?? 0) * 0.3) }
        if !f.isEmpty {
            // hair above, chin and a bit of neck below
            let y0 = f.map { $0.y - 0.5 * $0.h }.min()!, y1 = f.map { $0.y + 1.6 * $0.h }.max()!, x0 = f.map { $0.x - 0.3 * $0.w }.min()!, x1 = f.map { $0.x + 1.3 * $0.w }.max()!
            return max((min(1, y1) - max(0, y0)) / h, (min(1, x1) - max(0, x0)) / w)
        }
        return max(l.focus.h / h, l.focus.w / w) * (l.people > 0 ? 1 : 0.8)
    }

    /// How much of a crop with this shape is needed, from beginning to end. Below 1, everybody fits.
    func need(_ c: Candidate, _ A: Double, from: Double, to: Double) -> Double {
        let l = c.isVideo ? c.around.filter { $0.time > from - 0.6 && $0.time < to + 0.6 }.map(\.look) : []
        return (l.isEmpty ? [c.look] : l).map { Self.tight($0, c.item.aspect, A) }.max() ?? 1
    }
    /// Whether a crop that fills the frame shows what matters.
    func fills(_ c: Candidate, _ A: Double, from: Double, to: Double) -> Bool { need(c, A, from: from, to: to) < 0.95 }
    /// Blown up to the width of the film, small pictures fall apart.
    static func fine(_ m: MediaItem, _ A: Double) -> Bool { m.width >= 1400 || m.aspect > A }

    /// The widest window up to `most` of the frame in which nobody is cut off, as a part of the way from whole to filled.
    func widest(_ c: Candidate, _ A: Double, from: Double, to: Double, most: Double = 0.58) -> Double {
        let w0 = min(1, c.item.aspect / A); guard w0 < most else { return 0 }
        let w = stride(from: most, to: w0, by: -0.04).first { need(c, A * $0, from: from, to: to) < 0.9 } ?? w0
        return 1 - Foundation.log(w) / Foundation.log(w0)
    }

    /// Where the crop has to be, second by second, to stay on the people. Nil when they hardly move.
    func path(_ c: Candidate, _ A: Double, from: Double, to: Double) -> [Aim]? {
        let a = c.item.aspect, w = min(1, A / a), h = min(1, a / A)
        guard c.isVideo, min(w, h) < 0.8 else { return nil }
        // some seconds more than are shown, for whoever chooses another part of the clip later
        var p = c.around.filter { $0.time > from - 15 && $0.time < to + 15 }.map { v in let t = Self.aim(v.look, w, h); return Aim(t: v.time, x: t.0, y: t.1) }
        guard p.count > 2 else { return nil }
        // one second in which it looked at something else doesn't count
        let q = p; for i in 1..<p.count - 1 { p[i].x = [q[i - 1].x, q[i].x, q[i + 1].x].sorted()[1]; p[i].y = [q[i - 1].y, q[i].y, q[i + 1].y].sorted()[1] }
        for _ in 0..<2 { let q = p; for i in p.indices { let a = q[max(0, i - 1)], b = q[min(q.count - 1, i + 1)]; p[i].x = (a.x + 2 * q[i].x + b.x) / 4; p[i].y = (a.y + 2 * q[i].y + b.y) / 4 } }
        func room(_ v: Double, _ s: Double) -> Double { min(1 - s / 2, max(s / 2, v)) }
        for i in p.indices { p[i].x = room(p[i].x, w); p[i].y = room(p[i].y, h) }
        // never faster than a calm hand
        for i in 1..<p.count { let m = 0.09 * (p[i].t - p[i - 1].t); p[i].x = min(p[i - 1].x + m, max(p[i - 1].x - m, p[i].x)); p[i].y = min(p[i - 1].y + m, max(p[i - 1].y - m, p[i].y)) }
        let u = p.filter { $0.t > from - 1.6 && $0.t < to + 1.6 }; guard u.count > 1 else { return nil }
        let far = max((u.map(\.x).max()! - u.map(\.x).min()!) / w, (u.map(\.y).max()! - u.map(\.y).min()!) / h)
        return far < 0.10 ? nil : p
    }

    /// The point a crop is centred on: faces a little above the middle, hair and hats inside.
    static func aim(_ l: Look, _ w: Double, _ h: Double) -> (Double, Double) {
        var y = l.focus.cy
        if (l.faces.first?.area ?? 0) > 0.002 {
            let fh = l.faces.filter { $0.area > l.faces[0].area * 0.3 }.map(\.h).max() ?? 0.1
            y = min(l.focus.cy + 0.07 * h, l.focus.y - 0.72 * fh + h / 2 * 0.94)
        }
        return (l.focus.cx, y)
    }

    /// Others of the same shape from the same hours, unlike each other, that aren't in the film yet.
    func company(_ c: Candidate, _ e: Event, _ n: Int, seconds: Double, aspect A: Double, not used: Set<String>) -> [Candidate] {
        func near(_ x: Candidate) -> Double { x.score - min(0.5, abs(x.date - c.date) / 3600 * 0.05) + (x.isVideo == c.isVideo ? 0.12 : 0) }
        var r: [Candidate] = []
        for x in e.cands.filter({ Self.upright($0.item, A) && !used.contains($0.item.id) && $0.item.id != c.item.id && $0.mates.isEmpty && (!$0.isVideo || $0.item.duration > seconds + 0.6) && abs($0.date - c.date) < 2 * 86400 }).sorted(by: { near($0) > near($1) }) where r.count < n {
            if ([c] + r).allSatisfy({ $0.item.id != x.item.id && Sight.alike($0.emb, x.emb) < 0.92 }) { r.append(x) }
        }
        return r.count == n ? r : []
    }

    /// Three moments of one clip. Far apart if it is long enough, otherwise one a little behind the other.
    func moments(_ c: Candidate, seconds d: Double) -> [Double]? {
        let last = c.item.duration - d - 0.3; guard c.isVideo, last > 0.3 else { return nil }
        let me = min(last, max(0.15, c.at - d * 0.4)); var r = [me]
        for v in c.around.sorted(by: { $0.look.aesthetic + ($0.look.faces.isEmpty ? 0 : 0.2) > $1.look.aesthetic + ($1.look.faces.isEmpty ? 0 : 0.2) }) where r.count < 3 {
            let t = v.time - d * 0.4; if t > 0.15, t < last, r.allSatisfy({ abs($0 - t) > d + 0.4 }) { r.append(t) }
        }
        if r.count < 3 { guard last > 1.3 else { return nil }; let a = min(me, last - 1.2); r = [max(0.1, a), a + 0.6, a + 1.2] }
        return r.sorted()
    }

    /// Frames a picture of another shape. False: fill the frame with it, as with any other.
    func present(_ c: Candidate, _ s: Slot, _ e: Event, _ shot: inout Shot, used: inout Set<String>, m: MusicAnalysis, aspect A: Double, index i: Int, titled: Bool, q: (Double) -> Double) -> Bool {
        let up = Self.upright(c.item, A), T = m.beatPeriod
        var plain = frame(c, slot: s, aspect: A, index: i)
        let good = fills(c, A, from: plain.sourceIn, to: plain.sourceIn + plain.sourceTime(s.dur, s.dur) - plain.sourceIn)
        let mates2 = up && s.dur > 0.7 ? company(c, e, 1, seconds: s.dur, aspect: A, not: used) : [], mates3 = up && s.dur > 1.0 ? company(c, e, 2, seconds: s.dur, aspect: A, not: used) : []
        let three = up && s.dur > 1.0 && s.dur < 5.5 ? moments(c, seconds: s.dur) : nil
        var worth: [Way: Double] = [.whole: 0.44, .side: 0.42]
        if good { worth[.fill] = Self.fine(c.item, A) ? 0.62 : 0.46 }
        if s.dur > 1.8 { if good { worth[.back] = 0.66; worth[.into] = 0.56 + (c.look.faces.isEmpty ? -0.1 : 0.08) } }
        if !mates2.isEmpty { worth[.pair] = 0.64 }
        if !mates3.isEmpty { worth[.three] = 0.62 + 0.18 * s.energy }
        if three != nil { worth[.echo] = 0.42 + 0.26 * s.energy * (0.5 + flair) }
        if titled { for k in [Way.pair, .three, .echo] { worth[k] = nil }; worth[.side] = 0.9 }
        switch brief.upright {
        case .fill: ways.append(.fill); return false
        case .whole: for k in [Way.fill, .back, .into] { worth[k] = nil }
        case .auto: break
        }
        // never the same twice in a row, rarely within a few shots
        for (n, w) in ways.suffix(4).reversed().enumerated() where worth[w] != nil { worth[w]! -= [0.5, 0.26, 0.14, 0.07][n] }
        for k in Way.allCases where worth[k] != nil { worth[k]! += 0.16 * looks.unit() }
        let way = worth.max { ($0.value, $0.key.rawValue) < ($1.value, $1.key.rawValue) }?.key ?? .whole
        ways.append(way)
        func beatAt(_ x: Double) -> Double { beat(m, s, x, from: 0.8, to: s.dur - 0.3) }
        switch way {
        case .fill: return false
        case .whole, .side, .back, .into:
            shot.layout = .whole; plain.parallax = 0; plain.burst = []
            var st = Stand()
            if way == .side || (way != .whole && i % 3 == 0) { st.side = lastSide > 0 ? -1 : 1; lastSide = st.side }
            if way == .back || way == .into {
                st.move = way == .back ? .back : .into
                plain.path = path(c, A, from: plain.sourceIn, to: plain.sourceIn + s.dur); let z = Framing(cx: plain.to.cx, cy: plain.to.cy, zoom: 1); plain.from = z; plain.to = z
                shot.mark = way == .back ? beatAt(min(s.dur * 0.62, 2.4)) : beatAt(s.dur * 0.72)
            } else {
                let end = plain.sourceIn + plain.sourceTime(s.dur, s.dur) - plain.sourceIn
                if up, brief.upright == .auto { st.open = widest(c, A, from: plain.sourceIn, to: end) }
                if st.open > 0.05 {
                    let a: Double = A * pow(c.item.aspect / A, 1 - st.open), t = Self.aim(c.look, 1, c.item.aspect / a)
                    plain.path = path(c, a, from: plain.sourceIn, to: end); plain.from = Framing(cx: 0.5, cy: t.1, zoom: 1); plain.to = Framing(cx: 0.5, cy: t.1, zoom: 1.03)
                } else { plain.from = Framing(cx: 0.5, cy: 0.5, zoom: 1); plain.to = Framing(cx: plain.cxOf(c), cy: plain.cyOf(c), zoom: 1.035); plain.path = nil }
            }
            shot.stand = st; shot.cells = [plain]
            shot.why = way == .back ? "starts close, then shows the whole upright picture" : way == .into ? "the whole upright picture, then closer" : st.open > 0.05 ? "upright, opened as wide as nobody is cut off" : "upright, so it is shown whole"
        case .echo:
            shot.layout = .trio; let step = s.dur > 3 * T + 1 ? T : s.dur > 1.7 ? T / 2 : 0
            shot.cells = three!.enumerated().map { k, t in var x = frame(c, slot: s, aspect: A / 3, index: i + k); x.rateIn = 1; x.rateOut = 1; x.sourceIn = t; x.path = nil; x.delay = q(Double(k) * step); return x }
            shot.why = "three moments of one upright video"
        case .pair, .three:
            let mates = way == .pair ? mates2 : mates3, all = ([c] + mates).sorted { $0.date < $1.date }, n = Double(all.count)
            let step = s.dur > n * T + 0.8 ? T : s.dur > 0.8 + n * T / 2 ? T / 2 : 0
            shot.layout = way == .pair ? .duo : .trio
            shot.cells = all.enumerated().map { k, y in var x = frame(y, slot: s, aspect: A / n, index: i + k); if y.isVideo { x.rateIn = 1; x.rateOut = 1; x.sourceIn = Self.start(y, s.dur) }; x.parallax = 0; x.delay = q(Double(k) * step); return x }
            for y in mates { used.insert(y.item.id) }
            shot.why = way == .pair ? "two upright pictures side by side" : "three upright pictures side by side"
        }
        return true
    }

    /// Puts two or three upright pictures next to each other: others of the chapter, or three moments of the same video. False if there are none.
    public static func beside(_ p: inout Project, shot i: Int, as l: Layout, analyses an: [String: (Analysis, [Float])]) -> Bool {
        guard p.shots.indices.contains(i), l == .duo || l == .trio, let m = p.music else { return false }
        var s = p.shots[i]; let lead = s.cells[s.hero].item, A = p.aspect, n = l == .duo ? 2 : 3; guard upright(lead, A) else { return false }
        var seen = Set<String>(), pool: [MediaItem] = []
        for x in [lead] + (p.bench.indices.contains(s.chapter) ? p.bench[s.chapter] : []) where upright(x, A) && seen.insert(x.id).inserted { pool.append(x) }
        var b = Brief(); b.must = [lead.id]; b.seed = UInt64(abs(s.start * 1000)); let d = Director(b), c = d.candidates(pool, an.filter { seen.contains($0.key) })
        guard let h = c.filter({ $0.item.id == lead.id }).max(by: { $0.score < $1.score }) else { return false }
        var best: [String: Candidate] = [h.item.id: h]; for x in c where x.item.id != lead.id && x.score > best[x.item.id]?.score ?? -9 { best[x.item.id] = x }
        let cands = best.values.sorted { $0.date < $1.date }
        let e = Event(from: cands[0].date, to: cands.last!.date, cands: cands), slot = Slot(start: s.start, dur: s.duration, energy: m.energy(at: s.start), beats: 4, section: 0, first: false, drop: false, phrase: false)
        let shown = Set(p.shots.enumerated().filter { $0.offset != i }.flatMap { $0.element.cells.map(\.item.id) })
        var mates = d.company(h, e, n - 1, seconds: s.duration, aspect: A, not: shown); if mates.isEmpty { mates = d.company(h, e, n - 1, seconds: s.duration, aspect: A, not: []) }
        let step = s.duration > Double(n) * m.beatPeriod + 0.8 ? m.beatPeriod : s.duration > 0.8 + Double(n) * m.beatPeriod / 2 ? m.beatPeriod / 2 : 0
        func at(_ k: Int) -> Double { (Double(k) * step * p.fps).rounded() / p.fps }
        if !mates.isEmpty {
            s.cells = ([h] + mates).sorted { $0.date < $1.date }.enumerated().map { k, y in var x = d.frame(y, slot: slot, aspect: A / Double(n), index: i + k); if y.isVideo { x.rateIn = 1; x.rateOut = 1; x.sourceIn = start(y, s.duration) }; x.parallax = 0; x.delay = at(k); return x }
            s.why = n == 2 ? "two upright pictures side by side" : "three upright pictures side by side"
        } else if n == 3, let t = d.moments(h, seconds: s.duration) {
            s.cells = t.enumerated().map { k, t in var x = d.frame(h, slot: slot, aspect: A / 3, index: i + k); x.rateIn = 1; x.rateOut = 1; x.sourceIn = t; x.path = nil; x.delay = at(k); return x }
            s.why = "three moments of one upright video"
        } else { return false }
        s.layout = l; s.tiles = []; s.stand = nil; s.pop = nil; s.route = nil; s.mark = 0; s.dive = 0; s.sound = 0; s.pulses = []
        p.shots[i] = s; return true
    }

    /// Changes how the picture of a shot is shown, when it has another shape than the film.
    public static func stand(_ p: inout Project, shot i: Int, as l: Layout, _ st: Stand, analyses an: [String: (Analysis, [Float])]) {
        guard p.shots.indices.contains(i), l == .whole || l == .full else { return }
        let old = p.shots[i].cells[p.shots[i].hero], why = p.shots[i].why, sound = p.shots[i].sound
        // framed for filling the frame; as long as all of the picture is there, that makes no difference
        var b = Brief(); b.upright = .fill
        recast(&p, shot: i, with: old.item, analysis: an[old.item.id], at: old.item.kind == .video ? old.sourceIn + p.shots[i].duration * 0.4 : nil, brief: b)
        var s = p.shots[i]; s.why = why; s.sound = sound
        if old.item.kind == .video { s.cells[0].sourceIn = old.sourceIn; s.cells[0].rateIn = old.rateIn; s.cells[0].rateOut = old.rateOut; s.cells[0].steady = old.steady }
        s.layout = l; s.stand = l == .whole ? st : nil; s.pop = nil
        if l == .whole {
            s.cells[0].parallax = 0
            if st.move != .still { s.mark = p.music.map { m in m.beats.map { $0 - s.start }.filter { $0 > 0.8 && $0 < s.duration - 0.3 }.min { a, b in let w = s.duration * (st.move == .back ? 0.55 : 0.72); return abs(a - w) < abs(b - w) } ?? 0 } ?? 0 }
        }
        p.shots[i] = s
    }
}

private extension Cell {
    // a slow drift towards what matters, small enough to stay whole
    func cxOf(_ c: Candidate) -> Double { 0.5 + (min(0.7, max(0.3, c.look.focus.cx)) - 0.5) * 0.3 }
    func cyOf(_ c: Candidate) -> Double { 0.5 + (min(0.7, max(0.3, c.look.focus.cy)) - 0.5) * 0.3 }
}
