import CoreGraphics
import AVFoundation
import Foundation
import Vision

/// The director's special moments: how pictures are joined, the opening, the faces, the ending.
extension Director {
    // MARK: Joining two pictures

    /// Remembers what was used, so nothing becomes a habit.
    struct Joins { var since = 9; var last: [TransitionKind] = [] }

    /// Most cuts are cuts. Anything else needs a reason in the pictures or in the music.
    func connect(_ a: Candidate, _ b: Candidate, before: Slot, _ s: Slot, chapter: Bool, beat T: Double = 0.5, _ j: inout Joins) -> Transition {
        let room = min(before.dur, s.dur)
        j.since += 1
        func take(_ k: TransitionKind, _ d: Double, dx: Double = 1, dy: Double = 0) -> Transition { j.since = 0; j.last.append(k); if j.last.count > 3 { j.last.removeFirst() }; return Transition(k, d, dx: dx, dy: dy) }
        let single = a.mates.isEmpty && b.mates.isEmpty
        // the camera already moves: carry that on instead of inventing a direction
        let pan = abs(b.panX) > 0.10 && b.isVideo ? -b.panX.sign1 : abs(a.panX) > 0.10 && a.isVideo ? -a.panX.sign1 : 0
        let dir = pan != 0 ? pan : rng.unit() < 0.5 ? 1.0 : -1.0
        let night = a.look.luma < 0.24 && b.look.luma < 0.34
        if s.drop || (s.first && s.energy - before.energy > 0.3) { return take(.flash, 0.6) }
        // the four quarters open on half beats around the cut
        let four = min(2 * (T < 0.36 ? 2 * T : T), room * 1.5), F = flair
        /// The livelier ways, chosen by weight, none of them twice in a row.
        func lively(_ list: [(TransitionKind, Double)]) -> Transition? {
            let l = list.map { ($0.0, j.last.contains($0.0) ? 0 : $0.1) }, sum = l.map(\.1).reduce(0, +); guard sum > 0 else { return nil }
            var r = rng.unit() * sum
            for (k, w) in l where w > 0 { r -= w; if r <= 0 {
                switch k {
                case .tiles: return four > 0.6 ? take(.tiles, four) : nil
                case .strips: return take(.strips, min(0.85, room * 0.9), dx: rng.unit() < 0.75 ? 1 : 0, dy: 1)
                case .spin: return take(.spin, min(0.7, room * 0.85), dx: dir)
                case .glass: return take(.glass, min(s.energy > 0.55 ? 0.9 : 1.4, room * 0.8), dx: dir)
                case .aperture: return take(.aperture, min(0.95, room * 0.8))
                default: return nil
                }
            } }
            return nil
        }
        if chapter, room > 0.8, rng.unit() < 0.28 + 0.55 * F, F > 0.12, let t = lively(s.energy > 0.55 ? [(.strips, 1), (.tiles, 1.1), (.spin, 0.8), (.glass, 0.8), (.aperture, 0.5)] : [(.glass, 1), (.aperture, 0.8), (.tiles, 0.4)]) { return t }
        if chapter {
            var kinds: [(TransitionKind, Double)] = s.energy > 0.55
                ? [(.cut, 1.2), (.slide, 1), (.whip, pan != 0 ? 1.8 : 0.5), (.push, single && b.look.focus.w < 0.6 ? 0.9 : 0), (.leak, 0.6)]
                : s.energy > 0.3 ? [(.leak, 1), (.focus, 1), (.slide, 0.8), (.dissolve, 0.5)] : [(.focus, night ? 2 : 1), (.dip, 1), (.leak, night ? 0.3 : 0.8), (.dissolve, 0.8)]
            kinds = kinds.map { ($0.0, j.last.contains($0.0) ? $0.1 * 0.12 : $0.1) }
            var r = rng.unit() * kinds.map(\.1).reduce(0, +), k = kinds[0].0
            for x in kinds { r -= x.1; if r <= 0 { k = x.0; break } }
            switch k {
            case .slide: return take(.slide, min(0.7, room * 0.8), dx: dir)
            case .whip: return take(.whip, min(0.6, room * 0.8), dx: dir)
            case .push: return take(.push, min(0.62, room * 0.8))
            case .leak: return take(.leak, min(s.energy > 0.5 ? 0.9 : 1.3, room * 0.7))
            case .focus: return take(.focus, min(1.1, room * 0.6))
            case .dip: return take(.dip, min(1.3, room * 0.7))
            case .dissolve: return take(.dissolve, min(1.0, room * 0.5))
            default: j.last.append(.cut); return Transition()
            }
        }
        if s.energy < 0.42, room > 1.7 {
            if !a.isVideo, single, a.look.people > 0 || !a.look.faces.isEmpty, !j.last.contains(.depth) { return take(.depth, min(1.1, room * 0.45)) }
            // lights in the dark turn into soft discs: made for it
            if night, !j.last.contains(.focus) { return take(.focus, min(1.0, room * 0.45)) }
            return take(.dissolve, min(0.8, room * 0.45))
        }
        if s.phrase, Double(j.since) > 12 - 8 * F, s.energy > 0.5, room > 0.75, F > 0.25, rng.unit() < 0.4 + 0.45 * F, let t = lively([(.tiles, 1.2), (.strips, 0.9), (.spin, pan != 0 ? 1.2 : 0.6), (.glass, 0.5)]) { return t }
        if s.phrase, j.since > 8, s.energy > 0.55, room > 0.7, single, pan != 0 { return take(.whip, min(0.5, room * 0.6), dx: dir) }
        return Transition()
    }

    // MARK: Eye trace

    /// After a cut the eye is still where it was. Put the next face (or whatever matters) there, and about as large, and the cut disappears.
    func trace(_ p: inout Project, _ c: [Candidate], _ slots: [Slot], skip: Range<Int>?, leaps: Set<Int> = []) {
        let A = p.aspect
        func on(_ f: Framing, _ cell: Cell) -> (x: Double, y: Double, w: Double, h: Double) {
            let k = Renderer.crop(f, aspect: cell.item.aspect, cell: A)
            return ((cell.fx - (k.0 - k.2 / 2)) / k.2, (cell.fy - (k.1 - k.3 / 2)) / k.3, k.2, k.3)
        }
        for i in 1..<p.shots.count {
            if let skip, skip.contains(i) || skip.contains(i - 1) { continue }
            // the pieces of one clip keep the same frame, that is what makes them jump
            if leaps.contains(i) { continue }
            let was = p.shots[i - 1]
            guard was.layout == .full, p.shots[i].layout == .full, [.cut, .flash, .dissolve].contains(p.shots[i].transition.kind), p.shots[i].cells[0].burst.isEmpty else { continue }
            var cell = p.shots[i].cells[0]
            let look = c[i].look, box = look.focus, seen = !look.faces.isEmpty || look.people > 0
            let eye = on(was.cells[0].to, was.cells[0]), ex = min(0.70, max(0.30, eye.x)), ey = min(0.58, max(0.32, eye.y))
            var here = on(cell.from, cell)
            let fast = slots[i].dur < 1.6
            // a little closer, when that makes the two faces the same size
            if fast, let f = c[i - 1].look.faces.first, let g = look.faces.first, f.area > 0.006, g.area > 0.004 {
                let r = (f.h / eye.h) / (g.h / here.h)
                if r > 1.03, r < 1.5 { let z = min(r, cell.item.isRaw || cell.item.width > 5000 ? 1.35 : 1.14); cell.from.zoom *= z; cell.to.zoom *= z }
            } else if fast, here.w > 0.97, seen { cell.from.zoom *= 1.06; cell.to.zoom *= 1.06 }
            here = on(cell.from, cell)
            let pull = (seen ? 0.85 : 0.35) * (fast ? 1 : 0.6)
            var cx = cell.fx - (ex - 0.5) * here.w, cy = cell.fy - (ey - 0.5) * here.h
            // never at the price of cutting someone off
            if box.w < here.w * 0.94 { cx = min(box.x + here.w * 0.485, max(box.x + box.w - here.w * 0.485, cx)) } else { cx = box.cx }
            let top = box.y - (look.faces.first?.h ?? 0) * 0.8
            if box.h < here.h * 0.9 { cy = min(max(top + here.h * 0.49, 0), max(box.y + box.h - here.h * 0.49, cy)) } else { cy = cell.from.cy }
            let dx = (min(1 - here.w / 2, max(here.w / 2, cx)) - min(1 - here.w / 2, max(here.w / 2, cell.from.cx))) * pull
            let dy = (min(1 - here.h / 2, max(here.h / 2, cy)) - min(1 - here.h / 2, max(here.h / 2, cell.from.cy))) * pull * 0.8
            cell.from.cx += dx; cell.to.cx += dx; cell.from.cy += dy; cell.to.cy += dy
            p.shots[i].cells[0] = cell
        }
    }

    /// Chapter names go to the side where they cover nobody's face.
    func sides(_ p: inout Project, _ c: [Candidate]) {
        for k in p.titles.indices where p.titles[k].style == .chapter {
            let t = p.titles[k]
            // how much face lies under the left and the right third, for as long as the name is there
            var cover = [0.0, 0.0]
            for i in p.shots.indices where p.shots[i].start < t.end - 0.3 && p.shots[i].end > t.start + 0.2 && c.indices.contains(i) && p.shots[i].layout == .full {
                let cell = p.shots[i].cells[0], v = Renderer.crop(Framing.lerp(cell.from, cell.to, 0.4), aspect: cell.item.aspect, cell: p.aspect)
                let time = min(t.end, p.shots[i].end) - max(t.start, p.shots[i].start)
                for f in c[i].look.faces.prefix(6) {
                    let x0 = (f.x - (v.0 - v.2 / 2)) / v.2, y1 = (f.y + f.h * 1.15 - (v.1 - v.3 / 2)) / v.3, w = f.w / v.2
                    let long = min(0.6, 0.04 * Double(max(6, t.text.count)))
                    guard y1 > 0.74 else { continue }
                    for s in 0...1 { let a = s == 0 ? 0.05 : 0.95 - long; cover[s] += max(0, min(x0 + w, a + long) - max(x0, a)) * time }
                }
            }
            p.titles[k].right = cover[0] > 0.02 && cover[1] < cover[0] * 0.5
            // an upright picture makes room for the name
            for i in p.shots.indices where p.shots[i].layout == .whole && p.shots[i].start < t.end - 0.3 && p.shots[i].end > t.start + 0.2 && Self.upright(p.shots[i].item, p.aspect) {
                if p.shots[i].start <= t.start + 0.2 { p.titles[k].right = false }
                p.shots[i].stand?.side = p.titles[k].right ? -1 : 1
            }
        }
    }

    // MARK: Faces

    /// One bar or two of nothing but faces, each on its own beat, eyes always in the same place.
    func flurry(_ slots: inout [Slot], _ all: [Candidate], _ m: MusicAnalysis, from: Int, until: Int) -> (at: Int, who: [Candidate])? {
        guard m.duration > 60, m.beatPeriod > 0.2 else { return nil }
        var who: [Candidate] = []
        let good = all.filter { c in
            guard let f = c.look.faces.first, c.mates.isEmpty else { return false }
            let other = c.look.faces.dropFirst().first?.area ?? 0
            return f.area > 0.008 && f.area < 0.2 && other < f.area * 0.3 && abs(f.yaw) < 0.55 && f.eyesOpen && f.quality > 0.35 && portraitCrop(c, aspect: Double(brief.width) / Double(brief.height)) != nil
        }.sorted { a, b in a.score + (a.look.faces[0].smile ? 0.25 : 0) - (a.isVideo ? 0.35 : 0) > b.score + (b.look.faces[0].smile ? 0.25 : 0) - (b.isVideo ? 0.35 : 0) }
        for c in good where who.count < 24 { if who.allSatisfy({ abs($0.date - c.date) > 20 * 3600 }) { who.append(c) } }
        guard who.count >= 6 else { return nil }
        // in the last loud part of the song, where a phrase starts
        let beat = m.beatPeriod < 0.36 ? 2 : 1, step = m.beatPeriod * Double(beat)
        let spots = slots.indices.filter { i in i >= max(from + 4, slots.count / 3) && i < until - 6 && slots[i].phrase && !slots[i].first && !slots[i].drop && slots[i].energy > 0.55 }
        guard let at = spots.max(by: { a, b in slots[a].energy + Double(a) / Double(slots.count) * 0.5 < slots[b].energy + Double(b) / Double(slots.count) * 0.5 }) else { return nil }
        // as many beats as there are faces, but never more than two bars
        let n = min(8, who.count)
        guard let b0 = m.beats.firstIndex(where: { abs($0 - slots[at].start) < 0.08 }) else { return nil }
        let end = b0 + n * beat
        guard end < m.beats.count, let next = slots.indices.first(where: { $0 > at && slots[$0].start > m.beats[end] - 0.08 }), next < until, next - at < 14 else { return nil }
        // the phrase must end on one of the existing cuts, or be handed the rest of its slot
        var new: [Slot] = (0..<n).map { k in var s = slots[at]; s.start = m.beats[b0 + k * beat]; s.dur = m.beats[b0 + (k + 1) * beat] - s.start; s.beats = beat; s.phrase = k == 0; s.first = false; return s }
        let gap = slots[next].start - m.beats[end]
        if gap > 0.08 { var r = slots[next - 1]; r.start = m.beats[end]; r.dur = gap; r.beats = max(1, Int((gap / step).rounded())); if gap > 0.75 { new.append(r) } else { new[n - 1].dur += gap } }
        slots.replaceSubrange(at..<next, with: new)
        return (at, who.prefix(n).sorted { $0.date < $1.date })
    }

    /// The crop that puts a face at a fixed size and place; nil when the picture has not enough pixels or room for it.
    func portraitCrop(_ c: Candidate, aspect A: Double) -> Framing? {
        guard let f = c.look.faces.first else { return nil }
        let a = c.item.aspect, H = min(1, a / A), W = min(1, A / a), h = f.h / 0.36, z = H / h
        guard z >= 0.94, z < 3.2, h * Double(c.item.height) > 760 else { return nil }
        let k = max(1, z), w = W / k, hh = H / k, cx = f.cx, cy = f.cy + hh * 0.04
        // room on every side, or the face would not land where the others are
        guard abs(min(1 - w / 2, max(w / 2, cx)) - cx) < w * 0.07, abs(min(1 - hh / 2, max(hh / 2, cy)) - cy) < hh * 0.07 else { return nil }
        return Framing(cx: cx, cy: cy, zoom: k)
    }

    func portrait(_ c: Candidate, step k: Int, of n: Int, aspect A: Double) -> Cell {
        var x = frame(c, slot: Slot(start: 0, dur: 0.6, energy: 0.8, beats: 1, section: 0, first: false, drop: false, phrase: false), aspect: A, index: 0)
        guard let f = portraitCrop(c, aspect: A) else { return x }
        // one slow push runs through all of them
        x.from = f; x.to = f; x.from.zoom *= 1 + 0.02 * Double(k); x.to.zoom *= 1 + 0.02 * Double(k + 1); x.parallax = 0; x.rateIn = 1; x.rateOut = 1
        return x
    }

    // MARK: Opening

    func open(_ p: inout Project, at i: Int, evs: [Event], all: [Candidate], nIntro: Int, names: Bool = true) {
        let s = p.shots[i]
        let used = Set(p.shots.flatMap { $0.cells.map(\.item.id) }).subtracting(s.cells.map(\.item.id))
        var way = brief.opening, spot: (Candidate, Double, Double)?
        if way == .auto, !back {
            // mostly the two that need the most work; sometimes one of the livelier ones
            let r = rng.unit(); if r < 0.36 * flair { way = [.split, .beat, .trace][Int(rng.next() % 3)] }
        }
        if back { way = .rewind }
        if way == .auto || way == .behind || way == .trace { spot = standBehind(evs, used: used, nIntro: nIntro, aspect: p.aspect); if spot == nil, way != .trace { way = way == .auto ? .letters : .simple } }
        if way == .auto { way = rng.unit() < 0.6 ? .behind : .letters }
        if way == .behind, p.design == .quiet { way = .simple }
        if way == .trace, p.design == .quiet { way = .simple }
        if way == .rewind, let m = p.music {
            // lands on a picture from the first days, and there the name appears
            let first = all.first!.date, last = all.last!.date
            let early = all.filter { !used.contains($0.item.id) && $0.date < first + (last - first) * 0.12 && $0.mates.isEmpty && Self.fits($0, aspect: p.aspect) && $0.look.focus.h < 0.62 }
            func v(_ c: Candidate) -> Double { c.score + 0.5 * c.scenic + (c.isVideo ? 0 : 0.35) - 1.2 * max(0, (c.look.faces.first?.h ?? 0) - 0.22) }
            if let c = (early.max { v($0) < v($1) }) {
                var x = frame(c, slot: Slot(start: s.start, dur: s.duration, energy: 0.1, beats: 8, section: 0, first: true, drop: false, phrase: true), aspect: p.aspect, index: 0)
                if c.isVideo { x.rateIn = 1; x.rateOut = 1; x.sourceIn = Self.start(c, s.duration) }
                p.shots[i].cells = [x]
            }
            let land = beat(m, Slot(start: s.start, dur: s.duration, energy: 0, beats: 0, section: 0, first: false, drop: false, phrase: false), max(2.8, s.duration - 2.7), from: 2.4, to: s.duration - 1.9)
            p.titles.append(rewind(&p.shots[i], all, count: min(48, max(18, Int(land * 11))), aspect: p.aspect, land: land))
            p.shots[i].why = "opening: time runs back to the first day"
        }
        // in a finished film the letters may show clips that also appear later
        if way == .letters, !letters(&p, at: i, all: all, used: used), names || !letters(&p, at: i, all: all, used: []) { way = spot != nil ? .behind : .simple }
        let start = s.start + (way == .rewind ? p.shots[i].mark + 0.1 : way == .letters ? 0 : i == 0 ? 0.45 : 0.15)
        var t = Title(text: brief.title, sub: way == .letters ? "" : brief.subtitle, start: start, duration: max(1.5, s.end - start), style: .hero)
        if way == .behind || way == .trace, let (c, y, hid) = spot {
            var cell = frame(c, slot: Slot(start: s.start, dur: s.duration, energy: 0.1, beats: 8, section: 0, first: true, drop: false, phrase: true), aspect: p.aspect, index: 0)
            cell.from = Framing(cx: 0.5, cy: 0.5, zoom: 1.02); cell.to = Framing(cx: 0.5, cy: 0.5, zoom: 1.08); cell.parallax = 1
            p.shots[i].cells = [cell]; p.shots[i].layout = .full; p.shots[i].sound = 0; p.shots[i].pulses = []
            p.shots[i].why = "title picture: a clear subject the lettering can stand behind"
            t.behind = true; t.y = y; t.outline = hid > 0.24
            if way == .trace { t.motion = .trace; t.outline = false }
        } else if [.simple, .split, .trace, .beat, .rewind].contains(way), let f = p.shots[i].cells.first {
            // away from the subject: people above, letters below, or the other way round
            t.y = f.fy < 0.45 ? 0.74 : 0.30
            if way == .trace { t.motion = .trace }
            if way == .beat, let m = p.music { t.motion = .beat; t.steps = Self.steps(t, m) }
            if way == .split, i + 1 < p.shots.count {
                let d = min(1.1, p.shots[i + 1].duration * 0.9)
                t.motion = .hold; t.duration = s.end - start + d / 2 + 0.05; t.y = f.fy < 0.45 ? 0.70 : 0.34
                p.shots[i + 1].transition = Transition(.split, d, dx: 0, dy: 1); p.shots[i].why = "opening: the picture parts along the title"
            }
            if way == .simple, names, p.shots[i].cells.count == 1, f.item.kind == .photo { t.behind = Cutout.info(f.item).map { $0.score >= Cutout.fine } ?? false }
        }
        p.titles.removeAll { $0.style == .chapter && $0.start < p.shots[i].end && $0.end > p.shots[i].start }
        p.titles.append(t)
        // a chapter that begins under the title still gets its name, on its next picture
        if let ch = p.chapters.indices.first(where: { $0 == p.shots[i].chapter }), names, nIntro == 0, brief.chapterTitles, p.chapters.count > 1, i + 1 < p.shots.count, p.shots[i + 1].chapter == ch {
            let a = p.shots[i + 1].start + 0.12 + (way == .letters ? 0.5 : 0), z = p.chapters[ch].to
            if z - a > 2 { var x = Title(text: p.chapters[ch].title, sub: p.chapters[ch].sub, start: a, duration: min(4.2, z - a - 0.2)); x.ruler = rulers[ch]; p.titles.append(x) }
        }
    }

    /// A picture whose subject leaves room for big letters behind it, and whose outline is clean enough for that.
    private func standBehind(_ evs: [Event], used: Set<String>, nIntro: Int, aspect A: Double) -> (Candidate, Double, Double)? {
        let first = nIntro > 0 ? evs.last?.cands ?? [] : []
        var seen = Set<String>()
        let pool = (first + heroPool).filter { c in
            guard !c.isVideo, seen.insert(c.item.id).inserted, !used.contains(c.item.id), c.item.aspect > 1.2, c.item.width > 3000, c.look.people + c.look.faces.count > 0 else { return false }
            let f = c.look.focus
            return f.w < 0.42 && f.h < 0.45 && f.cx > 0.2 && f.cx < 0.8 && f.y > 0.16 && f.y < 0.62
        }.sorted { $0.score + 0.5 * $0.scenic > $1.score + 0.5 * $1.scenic }.prefix(hasty ? 14 : 28)
        var found: [(Double, Candidate, Double, Double)] = []
        let lock = NSLock(), list = Array(pool)
        DispatchQueue.concurrentPerform(iterations: list.count) { k in
            let c = list[k]
            guard let u = try? Fetch.mid(c.item, pool: hasty ? NASPool.of(c.item, urgent: true) : nil), let mt = Depth.matte(c.item, image: { ImageIOHelper.load(u, maxPixel: 1600, orientation: ImageIOHelper.previewOrientation(c.item)) }), let (hid, y) = Self.titleSpot(mt, look: c.look) else { return }
            // a head in front of the letters is lovely; half a word gone is not
            let v = c.score + 0.5 * c.scenic + 0.3 * c.joy - abs(hid - 0.14) * 4.5 - (c.look.luma > 0.58 ? 0.6 : 0)
            lock.lock(); found.append((v, c, y, hid)); lock.unlock()
        }
        // the rough cut-out chose the place; the real one decides
        var best = Array(found.sorted { $0.0 > $1.0 }.prefix(6)); let t0 = Date()
        if hasty { best = best.filter { Cutout.info($0.1.item) != nil } + best.filter { Cutout.info($0.1.item) == nil } }
        for (_, c, y0, _) in best {
            if hasty, -t0.timeIntervalSinceNow > 15, Cutout.info(c.item) == nil { break }
            guard let (g, info) = Cutout.matte(c.item, image: { (try? Fetch.big(c.item, pool: self.hasty ? NASPool.of(c.item, urgent: true) : nil)).flatMap { ImageIOHelper.load($0, maxPixel: 6600, orientation: ImageIOHelper.previewOrientation(c.item)) } }), info.score >= 0.9 else { continue }
            let (hid, y) = Self.titleSpot(g, look: c.look) ?? (0.1, y0)
            if hid < 0.34 { return (c, y, hid) }
        }
        return nil
    }

    /// Every letter another season.
    private func letters(_ p: inout Project, at i: Int, all: [Candidate], used: Set<String>) -> Bool {
        let s = p.shots[i], L = TitlePainter.windows(Title(text: brief.title, start: 0, duration: 1, style: .hero), .modern, aspect: p.aspect)
        let n = min(6, L.count); guard n >= 1, s.duration > 2.4 else { return false }
        var pool = all.filter { $0.isVideo && $0.item.duration > s.duration + 1 && !used.contains($0.item.id) && $0.mates.isEmpty && $0.shake < 0.5 && $0.look.focus.w < 0.75 }.sorted { v($0) > v($1) }
        // the NAS takes a minute to get a video ready, so those that are come first
        if hasty { let quick = pool.filter { Fetch.hasSkim($0.item) }; if Set(quick.map(\.item.id)).count >= n * 2 { pool = quick } }
        // a face has to fit into a stroke of a letter, or the letter cuts through it
        func v(_ c: Candidate) -> Double {
            let f = c.look.faces.first?.h ?? 0, fit = f == 0 ? -0.1 : f < 0.09 ? -0.05 : f <= 0.27 ? 0.55 : f < 0.36 ? 0 : -0.6
            return c.score + 0.3 * c.joy + 0.2 * c.scenic + fit - 0.25 * Double(max(0, c.look.faces.count - 1))
        }
        let a = all.first!.date, span = max(1, all.last!.date - a)
        var pick: [Candidate] = [], ways: [String: [Box]] = [:]; let t0 = Date()
        for k in 0..<n {
            func far(_ c: Candidate) -> Double { abs((c.date - a) / span - (Double(k) + 0.5) / Double(n)) }
            // the best ones from its part of the time, and unlike the ones before
            let list = Array(pool.filter { c in !pick.contains { $0.item.id == c.item.id || Sight.alike($0.emb, c.emb) > 0.86 } }.sorted { v($0) - far($0) * 2.2 > v($1) - far($1) * 2.2 }.prefix(hasty ? 8 : 32))
            guard let first = list.first else { break }
            // of those, one whose face stays inside the letter while the clip runs
            let A = L[min(L.count - 1, k * L.count / n)]
            var good: Candidate?, paths: [String: [Box]] = [:]
            // each letter gets its share of the time when somebody is waiting
            for part in stride(from: 0, to: list.count, by: hasty ? 4 : 8) where good == nil && !(hasty && -t0.timeIntervalSinceNow > 12 * Double(k + 1) / Double(n)) {
                let some = Array(list[part..<min(list.count, part + (hasty ? 4 : 8))]).filter { !hasty || Fetch.hasSkim($0.item) }; paths = Self.follow(some, duration: s.duration, urgent: hasty)
                good = some.first { c in paths[c.item.id].map { Self.fit($0, A, aspect: A.box.w * p.aspect / A.box.h, video: c.item.aspect) != nil } ?? false }
            }
            let b = good ?? list.first { $0.look.faces.isEmpty } ?? first
            ways[b.item.id] = paths[b.item.id]; pick.append(b)
        }
        guard pick.count == n else { return false }
        // in order of time, unless a letter would then cut through a face
        let sorted = pick.sorted { $0.date < $1.date }
        func clear(_ l: [Candidate]) -> Int { l.enumerated().filter { k, c in let W = L[min(L.count - 1, k * L.count / n)]; return ways[c.item.id].map { Self.fit($0, W, aspect: W.box.w * p.aspect / W.box.h, video: c.item.aspect) != nil } ?? false }.count }
        if clear(sorted) >= clear(pick) { pick = sorted }
        let beat = p.music?.beatPeriod ?? 0.5, slot = Slot(start: s.start, dur: s.duration, energy: 0.3, beats: 8, section: 0, first: true, drop: false, phrase: true)
        let step = min(beat < 0.4 ? beat * 2 : beat, (s.duration - Renderer.fly - 1.2) / Double(n))
        p.shots[i].cells = pick.enumerated().map { k, c in
            let mine = L.indices.filter { $0 * n / L.count == k }, box = mine.dropFirst().reduce(L[mine[0]].box) { $0.union(L[$1].box) }
            var x = frame(c, slot: slot, aspect: box.w * p.aspect / box.h, index: k)
            if mine.count == 1, let way = ways[c.item.id], let (a, b) = Self.fit(way, L[mine[0]], aspect: box.w * p.aspect / box.h, video: c.item.aspect) { x.from = a; x.to = b }
            x.rateIn = 1; x.rateOut = 1; x.sourceIn = Self.start(c, s.duration); x.steady = false; x.delay = Double(k) * step
            return x
        }
        p.shots[i].layout = .letters; p.shots[i].sound = 0; p.shots[i].pulses = []; p.shots[i].ease = .settle
        p.shots[i].why = "opening: every letter is a window onto another part of the story"
        if i + 1 < p.shots.count { p.shots[i + 1].transition = Transition(.into, Renderer.fly) }
        return true
    }

    /// Where the main face is at the start, middle and end of a clip.
    static func follow(_ cs: [Candidate], duration d: Double, urgent: Bool = false) -> [String: [Box]] {
        var out: [String: [Box]] = [:]; let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: cs.count) { k in
            let c = cs[k], t0 = start(c, d)
            guard let u = try? Fetch.skim(c.item, pool: urgent ? NASPool.of(c.item, urgent: true) : nil) else { return }
            let g = AVAssetImageGenerator(asset: AVURLAsset(url: u)); g.appliesPreferredTrackTransform = true; g.maximumSize = CGSize(width: 960, height: 960)
            g.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 8); g.requestedTimeToleranceAfter = g.requestedTimeToleranceBefore
            var way: [Box] = []
            for x in [0.12, 0.5, 0.9] {
                let sem = DispatchSemaphore(value: 0); nonisolated(unsafe) var img: CGImage?
                g.generateCGImageAsynchronously(for: CMTime(seconds: t0 + d * x, preferredTimescale: 600)) { i, _, _ in img = i; sem.signal() }
                sem.wait()
                guard let img else { return }
                let r = VNDetectFaceRectanglesRequest(); try? VNImageRequestHandler(cgImage: img, options: [:]).perform([r])
                let all = (r.results ?? []).map { Box(x: $0.boundingBox.minX, y: 1 - $0.boundingBox.maxY, w: $0.boundingBox.width, h: $0.boundingBox.height) }
                // stay with the same person
                guard let f = way.last.map({ l in all.min { hypot($0.cx - l.cx, $0.cy - l.cy) < hypot($1.cx - l.cx, $1.cy - l.cy) } }) ?? all.max(by: { $0.h < $1.h }) else { return }
                way.append(f)
            }
            lock.lock(); out[c.item.id] = way; lock.unlock()
        }
        return out
    }
    static func start(_ c: Candidate, _ d: Double) -> Double { max(0.1, min(c.item.duration - d - 0.3, c.at - d * 0.5)) }

    /// A crop that keeps a face where a letter has the most ink; nil when the letter would cut through it.
    static func fit(_ way: [Box], _ W: TitlePainter.Window, aspect A: Double, video a: Double) -> (Framing, Framing)? {
        guard way.count == 3 else { return nil }
        let z = 1.05, k = Renderer.crop(Framing(zoom: z), aspect: a, cell: A)
        var best: (gain: Double, x: Double, cy: Double)?
        for cy in stride(from: k.3 / 2, through: 1 - k.3 / 2, by: 0.004) {
            // the narrowest piece of ink the face passes on its way
            var lo = 0.0, hi = 1.0
            for f in way { let y0 = (f.y - (cy - k.3 / 2)) / k.3, y1 = y0 + f.h / k.3
                for r in W.rows.indices { let y = (Double(r) + 0.5) / 24; if y > y0, y < y1 { lo = max(lo, W.rows[r].x - W.rows[r].r); hi = min(hi, W.rows[r].x + W.rows[r].r) } }
                if y0 < 0.02 || y1 > 0.98 { hi = lo }
            }
            if hi - lo > best?.gain ?? 0 { best = (hi - lo, (lo + hi) / 2, cy) }
        }
        // two thirds of the face have to be in the clear, also in the middle of the clip
        guard let b = best, let w = way.map(\.w).max(), b.gain * k.2 > w * 0.66 else { return nil }
        let mid = abs(way[1].cx - (way[0].cx + way[2].cx) / 2)
        guard mid < w * 0.35 else { return nil }
        func at(_ f: Box) -> Framing { Framing(cx: f.cx - (b.x - 0.5) * k.2, cy: b.cy, zoom: z) }
        var from = at(way[0]), to = at(way[2]); to.zoom = z * 1.03
        guard from.cx - k.2 / 2 > -0.03, to.cx - k.2 / 2 > -0.03, from.cx + k.2 / 2 < 1.03, to.cx + k.2 / 2 < 1.03 else { return nil }
        from.cx = min(1 - k.2 / 2, max(k.2 / 2, from.cx)); to.cx = min(1 - k.2 / 2, max(k.2 / 2, to.cx))
        return (from, to)
    }

    // MARK: The year as a line

    func ruler(_ p: inout Project, _ evs: [Event], from a: Double, to z: Double) {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        func month(_ t: Double) -> Double { let d = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: t)); return Double(d.year! * 12 + d.month! - 1) + Double(d.day! - 1) / 31 }
        let m0 = month(a).rounded(.down), n = Int(month(z).rounded(.down) - m0) + 1
        guard n >= 5, n <= 14 else { return }
        let f = DateFormatter(); f.locale = brief.language.locale; f.dateFormat = "LLL"; f.timeZone = cal.timeZone
        let labels = (0..<n).map { k in f.string(from: cal.date(from: DateComponents(year: (Int(m0) + k) / 12, month: (Int(m0) + k) % 12 + 1, day: 15))!).replacingOccurrences(of: ".", with: "").uppercased() }
        var last = 0.0
        for k in evs.indices where p.chapters.indices.contains(k) && p.chapters[k].title != "Prologue" && p.chapters[k].to > 0 {
            let x = month((evs[k].from + evs[k].to) / 2) - m0
            rulers[k] = Ruler(labels: labels, from: last, to: x); last = x
            for i in p.titles.indices where p.titles[i].style == .chapter && p.titles[i].start > p.chapters[k].from - 0.1 && p.titles[i].start < min(p.chapters[k].to, p.chapters[k].from + 7) { p.titles[i].ruler = rulers[k] }
        }
    }

    // MARK: Ending

    /// The last picture stays a moment, then turns out to be one of all of them.
    func finale(_ p: inout Project, _ all: [Candidate], from a: Double, to z: Double, counts: [Count] = [], _ m: MusicAnalysis) {
        guard let i = p.shots.indices.last, p.shots[i].duration > 6 else { return }
        // chapter names don't reach into the ending
        p.titles = p.titles.compactMap { t in var t = t; if t.style == .chapter, t.end > p.shots[i].start { t.duration = p.shots[i].start - t.start }; return t.duration > 1.3 ? t : nil }
        var way = brief.ending
        if way == .auto { let r = rng.unit(); way = r < 0.22 * flair ? .prints : r < 0.48 * flair && !back && z - a > 60 * 86400 ? .rewind : .wall }
        func words(_ t0: Double) {
            let s = p.shots[i]; guard !p.title.isEmpty, s.end - t0 > 1.8 else { return }
            var t = Title(text: p.title, sub: when(a, z), start: t0, duration: s.end - t0 + 0.6, style: .closing); if s.end - t0 > 3.2 { t.counts = counts }
            p.titles.append(t)
        }
        if way != .wall {
            p.shots[i].cells = [p.shots[i].cells[0]]; p.shots[i].layout = .full; p.shots[i].pulses = []; p.shots[i].ease = .drift
            let s = p.shots[i], slot = Slot(start: s.start, dur: s.duration, energy: 0.2, beats: 8, section: 0, first: false, drop: false, phrase: true)
            if way == .rewind {
                // the very first good picture of the story is where it lands
                let shown = Set(p.shots.dropLast().suffix(12).flatMap { $0.cells.map(\.item.id) })
                if let c = all.filter({ $0.date < a + (z - a) * 0.06 && !shown.contains($0.item.id) && $0.mates.isEmpty && Self.fits($0, aspect: p.aspect) && ($0.look.faces.first?.h ?? 0) < 0.3 }).max(by: { $0.score + 0.4 * $0.tender + ($0.isVideo ? 0 : 0.4) < $1.score + 0.4 * $1.tender + ($1.isVideo ? 0 : 0.4) }) {
                    var x = frame(c, slot: slot, aspect: p.aspect, index: 0); if c.isVideo { x.rateIn = 1; x.rateOut = 1; x.sourceIn = Self.start(c, s.duration) }; p.shots[i].cells = [x]
                }
                let land = beat(m, slot, min(4.6, s.duration * 0.48), from: 2.6, to: s.duration * 0.6)
                p.titles.append(rewind(&p.shots[i], all, count: min(48, Int(land * 11)), aspect: p.aspect, land: land))
                p.shots[i].why = "ending: back to the first day"; words(s.start + land + 0.9); return
            }
            var seen = Set([s.item.id]), list: [(Double, Cell)] = []
            for x in p.shots.dropLast() { for c in x.cells where seen.insert(c.item.id).inserted && c.item.aspect > p.aspect * 0.6 { list.append((c.item.date, c)) } }
            let n = min(26, list.count); guard n >= 10 else { return }
            list = (0..<n).map { list[$0 * list.count / n] }.sorted { $0.0 < $1.0 }
            // slowly at first, then they rain
            let rain = min(4.6, s.duration * 0.42)
            p.shots[i].tiles = list.enumerated().map { k, x in var c = x.1; let u = Double(k) / Double(n); c.delay = rain * (1 - (1 - u) * (1 - u)); return c }
            p.shots[i].cells[0].delay = rain + m.beatPeriod; p.shots[i].cells[0].parallax = 0; p.shots[i].mark = s.duration + 9; p.shots[i].layout = .prints
            p.shots[i].why = "ending: all the pictures on one table"; words(s.start + rain + m.beatPeriod + 0.6); return
        }
        var seen = Set([p.shots[i].item.id]), tiles: [(Double, Cell)] = []
        for s in p.shots.dropLast() { for c in s.cells where seen.insert(c.item.id).inserted { tiles.append((c.item.date, c)) } }
        // more of the good ones, until the wall is a full square
        let slot = Slot(start: 0, dur: 2, energy: 0.3, beats: 4, section: 0, first: false, drop: false, phrase: false)
        var side = [5, 7, 9, 11].last { $0 * $0 - 1 <= tiles.count } ?? 5
        let spare = all.filter { !seen.contains($0.item.id) && $0.mates.isEmpty && Self.fits($0, aspect: p.aspect) }.sorted { $0.score > $1.score }
        if side < 11, (side + 2) * (side + 2) - 1 <= tiles.count + spare.count / 3 { side += 2 }
        for c in spare where tiles.count < side * side - 1 { if seen.insert(c.item.id).inserted { tiles.append((c.item.date, frame(c, slot: slot, aspect: p.aspect, index: 0))) } }
        // too many: leave some out evenly
        let n = side * side - 1
        guard tiles.count >= n else { return }
        tiles.sort { $0.0 < $1.0 }
        if tiles.count > n { tiles = (0..<n).map { tiles[$0 * tiles.count / n] } }
        p.shots[i].layout = .wall; p.shots[i].tiles = tiles.map(\.1); p.shots[i].pulses = []; p.shots[i].ease = .drift; p.shots[i].cells[0].delay = 0
        p.shots[i].cells = [p.shots[i].cells[0]]
        p.shots[i].why = "ending: the last picture is one of all of them"
        let s = p.shots[i], t0 = s.start + Renderer.wallText(s.duration)
        words(t0)
    }

    /// "January – December", "14 – 28 July 2025"
    func when(_ a: Double, _ z: Double) -> String {
            let f = DateFormatter(); f.locale = brief.language.locale; f.timeZone = TimeZone(identifier: "UTC")
            func say(_ x: String, _ d: Double) -> String { f.dateFormat = x; return f.string(from: Date(timeIntervalSince1970: d)) }
            return z - a > 40 * 86400 ? say(say("yyyy", a) == say("yyyy", z) ? "LLLL" : "LLLL yyyy", a) + " – " + say("LLLL yyyy", z) : say("d", a) == say("d", z) ? say("d MMMM yyyy", a) : say("d MMMM", a) + " – " + say("d MMMM yyyy", z)
    }
}

extension Double { var sign1: Double { self < 0 ? -1 : 1 } }
