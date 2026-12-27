import Foundation

/// Getting more out of long videos: the same clip at several places, and clips that jump ahead on the beat.
extension Director {
    struct Leap { var run: UUID, number: Int, count: Int, source: Double, jump: Double }

    // MARK: Jumping ahead

    /// Where in a clip each piece begins: one after the other, every time one to three seconds further on (or exactly `ahead`).
    /// Nil when the clip is too short for that.
    static func jumps(_ durs: [Double], length len: Double, around: [VideoMoment], shun: [Double], near t: Double, ahead: Double? = nil) -> [Double]? {
        let n = durs.count, sum = durs.reduce(0, +), last = len - 0.25, most = (last - 0.1 - sum) / Double(max(1, n - 1))
        guard n > 1, most >= 0.4 else { return nil }
        let lo = min(ahead ?? 1, most), hi = ahead == nil ? min(3, most) : lo
        func worth(_ a: Double, _ d: Double) -> Double {
            if shun.contains(where: { $0 > a - 0.7 && $0 < a + d + 0.7 }) { return -6 }
            let v = around.filter { $0.time > a - 0.6 && $0.time < a + d + 0.6 }; guard !v.isEmpty else { return 0 }
            return v.map { $0.look.aesthetic + 0.6 * $0.motion - min(1, $0.shake) + ($0.look.faces.isEmpty ? 0 : 0.2) }.reduce(0, +) / Double(v.count)
        }
        /// The latest a piece may begin, if the ones after it are to fit.
        let latest = durs.indices.map { k in last - durs[k...].reduce(0, +) - Double(n - 1 - k) * lo + 1e-6 }
        var best: (Double, [Double])?
        for a in stride(from: 0.1, through: max(0.1, latest[0]), by: 0.5) where abs(a - t) < 16 || latest[0] < 1 {
            var r = [a], v = worth(a, durs[0]) - 0.05 * abs(a - t)
            for k in 1..<n {
                let from = r[k - 1] + durs[k - 1] + lo, to = max(from, min(latest[k], r[k - 1] + durs[k - 1] + hi))
                var pick = (from, -Double.infinity)
                for x in stride(from: from, through: to, by: 0.25) { let w = worth(x, durs[k]) - 0.03 * abs(x - from - (1.8 - lo)); if w > pick.1 { pick = (x, w) } }
                r.append(pick.0); v += pick.1
            }
            if v > best?.0 ?? -.infinity { best = (v, r) }
        }
        return best?.1
    }

    /// The beats that divide a stretch of the film, as lengths. `n`: this many pieces, otherwise what suits the music.
    static func pieces(_ m: MusicAnalysis, from a: Double, to z: Double, energy e: Double, count n: Int? = nil, fps: Double) -> [Double] {
        func whole(_ cuts: [Double]) -> [Double] { let c = [a] + cuts + [z]; return zip(c.dropFirst(), c).map { $0 - $1 } }
        func frame(_ t: Double) -> Double { (t * fps).rounded() / fps }
        let on = m.beats.filter { $0 > a + 0.12 && $0 < z - 0.12 }.map(frame)
        if let n {
            // on beats as long as there are enough of them, then on halves, then evenly
            let half = zip([a] + on, on + [z]).flatMap { [frame(($0 + $1) / 2), $1] }.dropLast()
            for grid in [on, Array(half)] where grid.count >= n - 1 {
                var cuts: [Double] = []
                for k in 1..<n { let want = a + (z - a) * Double(k) / Double(n); if let x = grid.filter({ $0 > (cuts.last ?? a) + 0.15 }).min(by: { abs($0 - want) < abs($1 - want) }) { cuts.append(x) } }
                if cuts.count == n - 1, z - (cuts.last ?? a) > 0.15 { return whole(cuts) }
            }
            return whole((1..<n).map { frame(a + (z - a) * Double($0) / Double(n)) })
        }
        var step = (m.beatPeriod < 0.36 ? 2 : 1) * (e < 0.5 ? 2 : 1)
        while (on.count + 1) / step > 8 { step *= 2 }
        var cuts = on.enumerated().filter { ($0.offset + 1) % step == 0 }.map(\.element)
        if let l = cuts.last, z - l < m.beatPeriod * Double(step) * 0.6 { cuts.removeLast() }
        return whole(cuts)
    }

    /// Chooses clips that are long and lively enough, and cuts them into pieces. A run may take the place of the picture after it.
    func leaps(_ slots: inout [Slot], _ owner: inout [Int], _ chosen: inout [Candidate], _ pieces: inout [Int: Piece], _ faces: inout (at: Int, who: [Candidate])?, _ m: MusicAnalysis, from: Int, tail: Int, aspect A: Double) -> [Int: Leap] {
        let share = min(1, max(0, brief.video)); guard share > 0.15, m.beatPeriod > 0.2 else { return [:] }
        func busy(_ i: Int) -> Bool { pieces[i] != nil || (faces.map { i >= $0.at && i < $0.at + $0.who.count } ?? false) }
        func plain(_ i: Int) -> Bool { i < slots.count - tail && !busy(i) }
        let good = slots.indices.filter { i in
            guard i >= max(1, from), plain(i), owner[i] == owner[i - 1] else { return false }
            let c = chosen[i], s = slots[i]
            // someone laughs or sings: let them finish
            return c.isVideo && c.mates.isEmpty && c.item.duration > 6 && c.shake < 0.6 && s.energy > 0.38 && !(c.soundLevel > 0.12 && s.energy < 0.6)
        }.sorted { a, b in
            func v(_ i: Int) -> Double { let c = chosen[i]; return c.motion + 0.5 * c.joy + 0.9 * slots[i].energy + 0.4 * min(1, c.item.duration / 30) + (slots[i].phrase ? 0.3 : 0) }
            return v(a) > v(b)
        }
        var left = max(1, Int((m.duration / 60 * 4.5 * share).rounded())), plan: [(at: Int, n: Int, durs: [Double], from: [Double])] = []
        let gap = 24 - 16 * share
        for i in good where left > 0 {
            let c = chosen[i], e = slots[i].energy
            guard plan.allSatisfy({ abs(slots[$0.at].start - slots[i].start) > gap && (chosen[$0.at].item.id != c.item.id || c.item.duration > 40) }) else { continue }
            let step = m.beatPeriod * (m.beatPeriod < 0.36 ? 2 : 1) * (e < 0.5 ? 2 : 1)
            var n = 1, d = slots[i].dur
            while d < 4 * step - 0.1, plain(i + n), owner[i + n] == owner[i], !slots[i + n].first, !slots[i + n].drop, !brief.must.contains(chosen[i + n].item.id), !plan.contains(where: { $0.at <= i + n && $0.at + $0.n > i }) { d += slots[i + n].dur; n += 1 }
            guard !plan.contains(where: { $0.at < i + n && i < $0.at + $0.n }) else { continue }
            let durs = Self.pieces(m, from: slots[i].start, to: slots[i].start + d, energy: e, fps: brief.fps)
            guard durs.count >= 3, let at = Self.jumps(durs, length: c.item.duration, around: c.around, shun: c.shun, near: c.at - durs[0] / 2),
                  !zip(at, durs).contains(where: { a, d in c.shun.contains { $0 > a - 0.7 && $0 < a + d + 0.7 } }) else { continue }
            plan.append((i, n, durs, at)); left -= 1
        }
        var out: [Int: Leap] = [:]
        // from the end, so the places before stay where they are
        for x in plan.sorted(by: { $0.at > $1.at }) {
            let more = x.durs.count - x.n, run = UUID(), lead = slots[x.at], c = chosen[x.at]
            var t = lead.start, new: [Slot] = [], who: [Candidate] = []
            for (k, d) in x.durs.enumerated() {
                var s = lead; s.start = t; s.dur = d; s.beats = max(1, Int((d / m.beatPeriod).rounded())); if k > 0 { s.first = false; s.drop = false; s.phrase = false }
                t += d; new.append(s)
                var y = c; y.at = x.from[k] + d / 2; y.sound = nil; y.ambient = false
                if let v = c.around.min(by: { abs($0.time - y.at) < abs($1.time - y.at) }) { y.look = v.look; y.motion = v.motion; y.panX = v.panX; y.shake = v.shake }
                who.append(y)
            }
            let r = x.at..<x.at + x.n
            slots.replaceSubrange(r, with: new); chosen.replaceSubrange(r, with: who); owner.replaceSubrange(r, with: [Int](repeating: owner[x.at], count: new.count))
            pieces = Dictionary(uniqueKeysWithValues: pieces.map { ($0.key > x.at ? $0.key + more : $0.key, $0.value) })
            out = Dictionary(uniqueKeysWithValues: out.map { ($0.key + more, $0.value) })
            if let f = faces, f.at > x.at { faces!.at += more }
            for k in new.indices { out[x.at + k] = Leap(run: run, number: k, count: new.count, source: x.from[k], jump: k == 0 ? 0 : x.from[k] - x.from[k - 1] - x.durs[k - 1]) }
            log.append("\(new.count) jumps through \(c.item.name) at \(String(format: "%.1f", lead.start))")
        }
        return out
    }

    func build(_ l: Leap, _ shot: inout Shot, _ c: Candidate, _ s: Slot, aspect A: Double) {
        var x = frame(c, slot: s, aspect: A, index: 0)
        x.rateIn = 1; x.rateOut = 1; x.sourceIn = l.source; x.steady = false; x.path = path(c, A, from: l.source, to: l.source + s.dur)
        // a little closer with every jump
        let z = 1 + min(0.2, 0.045 * Double(l.number)); x.from.zoom = z; x.to = x.from
        shot.cells = [x]; shot.run = l.run; shot.ease = .drift
        if Self.odd(c.item, A), brief.upright != .fill, !fills(c, A, from: l.source, to: l.source + s.dur) {
            shot.layout = .whole; shot.stand = Stand(); shot.cells[0].path = nil; shot.cells[0].from = Framing(cx: 0.5, cy: 0.5, zoom: z); shot.cells[0].to = shot.cells[0].from
        }
        shot.why = l.number == 0 ? "the same clip in \(l.count) pieces, jumping ahead on the beat" : "\(String(format: "%.1f", l.jump)) seconds further on in the same clip"
    }

    /// The first and the last second of a clip that a shot shows.
    static func seen(_ c: Cell, _ d: Double) -> (Double, Double) {
        let v: [Double] = [0, 0.25, 0.5, 0.75, 1].map { c.sourceTime(d * $0, d) }
        return (v.min()!, v.max()!)
    }

    /// Nobody should see the same second twice: shots of one clip move apart as far as it is long enough.
    func apart(_ p: inout Project, shun: [String: [Double]]) {
        struct Part { var shots: [Int], from: Double, to: Double, fixed: Bool }
        var by: [String: [Part]] = [:]
        for (i, s) in p.shots.enumerated() where s.single && s.cells[0].item.kind == .video {
            let c = s.cells[0], (a, z) = Self.seen(c, s.duration)
            var list = by[c.item.id] ?? []
            if let r = s.run, let k = list.lastIndex(where: { p.shots[$0.shots[0]].run == r }) { list[k].shots.append(i); list[k].from = min(a, list[k].from); list[k].to = max(z, list[k].to) }
            else { list.append(Part(shots: [i], from: a, to: z, fixed: s.sound > 0.3 || s.run != nil)) }
            by[c.item.id] = list
        }
        for (id, parts) in by where parts.count > 1 {
            let len = p.shots[parts[0].shots[0]].cells[0].item.duration, no = shun[id] ?? []
            var set: [(Double, Double)] = []
            for x in parts.filter(\.fixed) + parts.filter({ !$0.fixed }) {
                let d = x.to - x.from
                func free(_ a: Double) -> Bool {
                    guard a >= 0.05, a + d <= len - 0.1 else { return false }
                    for s in set where a + d >= s.0 - 0.15 && a <= s.1 + 0.15 { return false }
                    return true
                }
                func fine(_ a: Double) -> Bool { free(a) && !no.contains { t in t > a - 0.6 && t < a + d + 0.6 } }
                var a = x.from
                if !x.fixed, !free(a) {
                    let near: [Double] = set.flatMap { [$0.1 + 0.2, $0.0 - d - 0.2] }.filter(fine)
                    a = near.min { abs($0 - x.from) < abs($1 - x.from) } ?? a
                }
                if a != x.from { for i in x.shots { p.shots[i].cells[0].sourceIn += a - x.from } }
                set.append((a, a + d))
            }
        }
    }

    /// Cuts one shot into pieces of its clip, each a little further on. False if it isn't a video or too short.
    public static func leap(_ p: inout Project, shot i: Int, pieces n: Int, ahead: Double?, analyses an: [String: (Analysis, [Float])]) -> Bool {
        guard p.shots.indices.contains(i), n > 1, let m = p.music else { return false }
        var r = p; let i = join(&r, shot: i), s = r.shots[i]
        guard s.single, s.item.kind == .video, s.duration / Double(n) > 0.18 else { return false }
        let a = an[s.item.id]?.0, durs = pieces(m, from: s.start, to: s.end, energy: 0.6, count: n, fps: p.fps)
        guard let at = jumps(durs, length: s.item.duration, around: a?.moments ?? [], shun: an[s.item.id].map(shunned) ?? [], near: s.cells[0].sourceIn, ahead: ahead) else { return false }
        let run = UUID(); var t = s.start, new: [Shot] = []
        for (k, d) in durs.enumerated() {
            var x = s; x.id = k == 0 ? s.id : UUID(); x.start = t; x.duration = d; x.run = run; x.pulses = []; x.pop = nil; t += d
            if k > 0 { x.transition = Transition(); x.sound = 0 }
            x.cells[0].play = .forward; x.cells[0].rateIn = 1; x.cells[0].rateOut = 1; x.cells[0].steady = false; x.cells[0].sourceIn = at[k]
            let f = Framing.lerp(s.cells[0].from, s.cells[0].to, 0.5); x.cells[0].from = f; x.cells[0].from.zoom *= 1 + min(0.2, 0.04 * Double(k)); x.cells[0].to = x.cells[0].from
            x.why = k == 0 ? "one clip in \(n) pieces, jumping ahead on the beat" : "\(String(format: "%.1f", at[k] - at[k - 1] - durs[k - 1])) seconds further on in the same clip"
            new.append(x)
        }
        r.shots.replaceSubrange(i...i, with: new); p = r; return true
    }

    /// Seconds of a video that show something private or nothing at all.
    static func shunned(_ a: (Analysis, [Float])) -> [Double] {
        let ax = Axes.shared, n = Sight.size; guard ax.whole else { return [] }
        return a.0.moments.enumerated().filter { k, _ in a.1.count >= (k + 1) * n && { ax.isPrivate($0) || ax.isJunk($0) }(Array(a.1[k * n..<(k + 1) * n])) }.map(\.element.time)
    }

    /// Makes one shot of all pieces of a clip that jumps. Returns where it is.
    @discardableResult public static func join(_ p: inout Project, shot i: Int) -> Int {
        guard p.shots.indices.contains(i), p.shots[i].run != nil else { return i }
        let r = pieces(p, of: i), end = p.shots[r.upperBound - 1].end; guard let a = r.first else { return i }
        p.shots[a].run = nil; p.shots[a].duration = end - p.shots[a].start; p.shots[a].why = "one shot again"
        let c = p.shots[a].cells[0], used = c.straight(p.shots[a].duration, p.shots[a].duration) - c.sourceIn
        p.shots[a].cells[0].sourceIn = max(0, min(c.sourceIn, c.item.duration - used - 0.1))
        p.shots.removeSubrange(a + 1..<r.upperBound); return a
    }
    /// The neighbouring shots that belong to the same jumping clip.
    public static func pieces(_ p: Project, of i: Int) -> Range<Int> {
        guard p.shots.indices.contains(i), let run = p.shots[i].run else { return i..<i + 1 }
        var a = i, z = i
        while a > 0, p.shots[a - 1].run == run { a -= 1 }
        while z + 1 < p.shots.count, p.shots[z + 1].run == run { z += 1 }
        return a..<z + 1
    }
}
