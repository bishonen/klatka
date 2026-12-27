import Foundation

extension KeyedDecodingContainer {
    /// Films saved by an earlier version lack the newer settings: use the default then.
    func or<T: Decodable>(_ k: Key, _ d: T) -> T { (try? decodeIfPresent(T.self, forKey: k)) ?? d }
}

/// Where the camera looks inside a picture: centre in source coordinates (0…1, top-left) and zoom over the smallest crop that fills the cell.
public struct Framing: Codable, Hashable, Sendable {
    public var cx = 0.5, cy = 0.5, zoom = 1.0, roll = 0.0
    public init(cx: Double = 0.5, cy: Double = 0.5, zoom: Double = 1, roll: Double = 0) { self.cx = cx; self.cy = cy; self.zoom = zoom; self.roll = roll }
    public static func lerp(_ a: Framing, _ b: Framing, _ t: Double) -> Framing {
        // zoom multiplies, so interpolate its logarithm: a constant-looking push
        .init(cx: a.cx + (b.cx - a.cx) * t, cy: a.cy + (b.cy - a.cy) * t, zoom: exp(log(a.zoom) + (log(b.zoom) - log(a.zoom)) * t), roll: a.roll + (b.roll - a.roll) * t)
    }
}

/// Which way a clip's time runs.
public enum Play: String, Codable, CaseIterable, Sendable, Identifiable {
    case forward, backward, boomerang, stutter
    public var id: String { rawValue }
    public var title: String { switch self { case .forward: "Forwards"; case .backward: "Backwards"; case .boomerang: "There and back"; case .stutter: "Beat repeat" } }
}

/// A point in the picture at one second of a clip.
public struct Aim: Codable, Hashable, Sendable { public var t: Double, x: Double, y: Double }

public struct Cell: Codable, Hashable, Sendable {
    public var item: MediaItem
    public var from = Framing(), to = Framing()
    /// Strength of the 3D move on stills, 0 = flat.
    public var parallax = 0.0
    public var parallaxDir = [1.0, 0.0]
    /// The point of interest; the 3D move pivots around it.
    public var fx = 0.5, fy = 0.5
    /// Seconds after the shot starts that this cell appears.
    public var delay = 0.0
    /// Video: source time at the start of the shot, and playback rate at the start and end.
    public var sourceIn = 0.0
    public var rateIn = 1.0, rateOut = 1.0
    /// Where between the two rates the ramp sits, 0…1 of the shot.
    public var knee = 0.35
    /// Exposure in stops, applied on top of the look.
    public var ev = 0.0
    /// Still frames of a burst played as stop-motion: (time in shot, item)
    public var burst: [MediaItem] = []
    public var burstStep = 0.0
    /// Video: take the wobble out of it.
    public var steady = true
    public var play = Play.forward
    /// Beat repeat: how long the repeated piece is, in seconds, and how often it is heard and seen.
    public var loop = 0.5, loops = 3
    /// Video: where the picture looks as time goes by, so a tight crop stays on whoever moves. In seconds of the clip.
    public var path: [Aim]?
    public init(item: MediaItem) { self.item = item }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        item = try c.decode(MediaItem.self, forKey: .item)
        from = c.or(.from, Framing()); to = c.or(.to, Framing()); parallax = c.or(.parallax, 0); parallaxDir = c.or(.parallaxDir, [1, 0])
        fx = c.or(.fx, 0.5); fy = c.or(.fy, 0.5); delay = c.or(.delay, 0); sourceIn = c.or(.sourceIn, 0)
        rateIn = c.or(.rateIn, 1); rateOut = c.or(.rateOut, 1); knee = c.or(.knee, 0.35); ev = c.or(.ev, 0)
        burst = c.or(.burst, []); burstStep = c.or(.burstStep, 0); steady = c.or(.steady, true)
        play = c.or(.play, .forward); loop = c.or(.loop, 0.5); loops = c.or(.loops, 3); path = c.or(.path, nil)
    }
    /// The centre of the crop at one second of the clip, without corners in the movement.
    /// Someone frames it by hand: from now on it stays where it was at that moment.
    public mutating func hold(at t: Double, of d: Double) {
        guard let p = aim(sourceTime(t, d)) else { path = nil; return }
        from.cx = p.0; from.cy = p.1; to.cx = p.0; to.cy = p.1; path = nil
    }
    func aim(_ t: Double) -> (Double, Double)? {
        guard let p = path, p.count > 1 else { return nil }
        func at(_ t: Double) -> (Double, Double) {
            guard let k = p.lastIndex(where: { $0.t <= t }) else { return (p[0].x, p[0].y) }
            guard k + 1 < p.count else { return (p[k].x, p[k].y) }
            let u = (t - p[k].t) / max(0.01, p[k + 1].t - p[k].t); return (p[k].x + (p[k + 1].x - p[k].x) * u, p[k].y + (p[k + 1].y - p[k].y) * u)
        }
        let v = [-0.8, -0.4, 0, 0.4, 0.8].map { at(t + $0) }
        return (v.map(\.0).reduce(0, +) / 5, v.map(\.1).reduce(0, +) / 5)
    }

    func rate(_ u: Double) -> Double {
        if rateIn == rateOut { return rateIn }
        let x = min(1, max(0, (u - (knee - 0.14)) / 0.28)), s = x * x * (3 - 2 * x)
        return rateIn + (rateOut - rateIn) * s
    }
    /// Which second of the clip is seen `t` seconds into a shot lasting `d`.
    public func sourceTime(_ t: Double, _ d: Double) -> Double {
        switch play {
        case .forward: return straight(t, d)
        case .backward: return straight(d - t, d)
        case .boomerang:
            // slows down before it turns, like a swing
            let h = d / 2, x = min(1.15, abs(t - h) / h), r = 0.16
            return straight(h * (1 - (sqrt(x * x + r * r) - r) / (sqrt(1 + r * r) - r)), d)
        case .stutter:
            let l = max(0.1, loop), n = Double(max(1, loops))
            return straight(t < 0 ? t : t < n * l ? t.truncatingRemainder(dividingBy: l) : t - (n - 1) * l, d)
        }
    }
    /// The first and last second of the clip a shot can ever ask for.
    public func reach(_ d: Double) -> (Double, Double) {
        if play == .forward { return (sourceTime(-0.7, d), sourceTime(d + 0.7, d)) }
        let v = (0...60).map { sourceTime(-0.7 + (d + 1.4) * Double($0) / 60, d) }
        return (v.min()! - 0.1, v.max()! + 0.1)
    }
    func straight(_ t: Double, _ d: Double) -> Double {
        if rateIn == rateOut { return sourceIn + t * rateIn }
        if t <= 0 { return sourceIn + t * rateIn }
        let n = 48, h = min(t, d * 1.5) / Double(n)
        var s = 0.0
        for i in 0..<n { s += rate((Double(i) + 0.5) * h / d) * h }
        return sourceIn + s
    }
}

/// `letters`: every letter of the film's name is a window onto another moment. `wall`: the camera pulls back until the picture is one of many.
/// `quad`: four panels uncover one by one, then one of them takes over. `prints`: photographs fall on a table. `gallery`: a flight past pictures hanging in a dark room.
/// `rewind`: the whole film runs backwards. `map`: the way from one place to the next.
/// `whole`: a picture of another shape than the film, uncropped, standing in its own light.
public enum Layout: String, Codable, CaseIterable, Sendable {
    case full, duo, trio, letters, wall, quad, prints, gallery, rewind, map, whole
    /// Drawn by the camera that moves through space.
    public var spatial: Bool { [.prints, .gallery, .rewind, .map].contains(self) }
    public var title: String {
        switch self {
        case .full: "One picture"; case .duo: "Side by side"; case .trio: "Three upright"; case .letters: "In the letters"; case .wall: "Picture wall"
        case .quad: "Four panels"; case .prints: "Prints on a table"; case .gallery: "Gallery flight"; case .rewind: "Rewind"; case .map: "Travel map"; case .whole: "The whole picture"
        }
    }
}

/// How a picture stands that is shown whole.
public struct Stand: Codable, Hashable, Sendable {
    /// `back`: starts close and pulls back until all of it is there. `into`: starts whole and goes in on what matters.
    public enum Move: String, Codable, CaseIterable, Sendable { case still, back, into
        public var title: String { switch self { case .still: "Stays whole"; case .back: "Pulls back"; case .into: "Goes in" } }
    }
    /// -1 left … 1 right
    public var side = 0.0
    public var move = Move.still
    /// How much of the way to filling the frame it is opened, as far as nobody is cut off: 0 all of the picture … 1 the whole frame.
    public var open = 0.0
    public init(side: Double = 0, move: Move = .still, open: Double = 0) { self.side = side; self.move = move; self.open = open }
    public init(from d: Decoder) throws { let c = try d.container(keyedBy: CodingKeys.self); side = c.or(.side, 0); move = c.or(.move, .still); open = c.or(.open, 0) }
}

/// SwiftUI has a Layout too.
public typealias ShotLayout = Layout

/// A journey shown on a map.
public struct Route: Codable, Hashable, Sendable {
    public struct Stop: Codable, Hashable, Sendable { public var name: String, lat: Double, lon: Double; public init(name: String, lat: Double, lon: Double) { self.name = name; self.lat = lat; self.lon = lon } }
    public var from: Stop, to: Stop, km: Int
    public init(from: Stop, to: Stop, km: Int) { self.from = from; self.to = to; self.km = km }
}

public enum TransitionKind: String, Codable, CaseIterable, Sendable {
    // the shader knows them by position: only ever add at the end
    case cut, dissolve, whip, push, depth, leak, dip, flash, focus, into, slide, tiles, strips, aperture, spin, glass, split
    public var title: String {
        switch self {
        case .cut: "Cut"; case .dissolve: "Dissolve"; case .whip: "Whip pan"; case .push: "Push through"
        case .depth: "Depth reveal"; case .leak: "Light leak"; case .dip: "Dip to black"; case .flash: "Flash"
        case .focus: "Rack focus"; case .into: "Into the letters"; case .slide: "Slide"
        case .tiles: "Four quarters"; case .strips: "Strips"; case .aperture: "Aperture"; case .spin: "Spin"; case .glass: "Ribbed glass"; case .split: "Parting"
        }
    }
    /// What it says to a viewer, for the editor.
    public var hint: String {
        switch self {
        case .cut: "Straight on the beat"; case .dissolve: "Time passes, gently"; case .whip: "One fast pan joins both"; case .push: "Fly through into the next"
        case .depth: "People stay a moment longer"; case .leak: "Warm light sweeps across"; case .dip: "A breath between chapters"; case .flash: "A burst of light on the drop"
        case .focus: "Blur out, sharpen in"; case .into: "The title opens up"; case .slide: "Pushed along by the next picture"
        case .tiles: "Uncovered quarter by quarter, on the beat"; case .strips: "Strips run past each other"; case .aperture: "A lens opens onto the next picture"
        case .spin: "The camera turns, fast"; case .glass: "Seen through ribbed glass for a moment"; case .split: "The picture parts in the middle"
        }
    }
}

public struct Transition: Codable, Hashable, Sendable {
    public var kind = TransitionKind.cut
    public var duration = 0.0
    public var dx = 1.0, dy = 0.0
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        kind = c.or(.kind, .cut); duration = c.or(.duration, 0); dx = c.or(.dx, 1); dy = c.or(.dy, 0)
    }
    public init(_ k: TransitionKind = .cut, _ d: Double = 0, dx: Double = 1, dy: Double = 0) { kind = k; duration = d; self.dx = dx; self.dy = dy }
}

public enum Ease: String, Codable, Sendable { case drift, settle }

public struct Shot: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var start: Double
    public var duration: Double
    public var layout = Layout.full
    public var cells: [Cell]
    /// How we get into this shot.
    public var transition = Transition()
    public var ease = Ease.drift
    /// Times in the shot at which the picture gives a small kick, with strength.
    public var pulses: [Accent] = []
    /// Volume of the original sound, 0…1.
    public var sound = 0.0
    public var chapter = 0
    /// Why the director put it here.
    public var why = ""
    public var locked = false
    /// Everything on the picture wall besides the picture in its middle.
    public var tiles: [Cell] = []
    /// When the camera's last movement ends (prints, gallery, rewind) or begins (four panels), in seconds of the shot.
    public var mark = 0.0
    /// Four panels: the one that takes over.
    public var dive = 0
    /// When the person steps out of the photograph like a paper cut-out, in seconds of the shot.
    public var pop: Double?
    public var route: Route?
    public var stand: Stand?
    /// Shots with the same mark are pieces of one clip that jumps ahead on the beat.
    public var run: UUID?
    /// One picture has the frame to itself.
    public var single: Bool { layout == .full || layout == .whole }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        mark = c.or(.mark, 0); dive = c.or(.dive, 0); pop = c.or(.pop, nil); route = c.or(.route, nil); stand = c.or(.stand, nil); run = c.or(.run, nil)
        id = c.or(.id, UUID()); start = try c.decode(Double.self, forKey: .start); duration = try c.decode(Double.self, forKey: .duration)
        layout = c.or(.layout, .full); cells = try c.decode([Cell].self, forKey: .cells); transition = c.or(.transition, Transition()); ease = c.or(.ease, .drift)
        pulses = c.or(.pulses, []); sound = c.or(.sound, 0); chapter = c.or(.chapter, 0); why = c.or(.why, ""); locked = c.or(.locked, false); tiles = c.or(.tiles, [])
    }
    public init(start: Double, duration: Double, cells: [Cell]) { self.start = start; self.duration = duration; self.cells = cells }
    public var end: Double { start + duration }
    /// Which cell has the main part.
    public var hero: Int { layout == .quad ? max(0, min(dive, cells.count - 1)) : 0 }
    public var item: MediaItem { cells[0].item }
    /// How long the shot before still shines through between panels that are arriving.
    public var covers: Double { layout == .duo || layout == .trio || layout == .quad ? (cells.map(\.delay).max() ?? 0) + 0.45 : 0 }
}

/// `counter`: a date that runs along with a rewind.
public enum TitleStyle: String, Codable, CaseIterable, Sendable { case hero, chapter, closing, counter }

/// How a big title arrives.
public enum TitleMotion: String, Codable, CaseIterable, Sendable, Identifiable {
    case rise, trace, beat, hold
    public var id: String { rawValue }
    public var title: String { switch self { case .rise: "Rises"; case .trace: "Draws itself"; case .beat: "Letter by letter on the beat"; case .hold: "Rises and stays" } }
}

/// One line of "the year in numbers".
public struct Count: Codable, Hashable, Sendable { public var value: Int, label: String; public init(_ v: Int, _ l: String) { value = v; label = l } }

/// The lettering of a film, used by all of its titles.
public enum TitleDesign: String, Codable, CaseIterable, Sendable, Identifiable {
    case classic, modern, editorial, quiet
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
    public var hint: String {
        switch self {
        case .classic: "Strong numbers, elegant chapters"
        case .modern: "Tall, bold, confident"
        case .editorial: "Fine serifs, like a magazine"
        case .quiet: "Small and calm"
        }
    }
}

/// Where in the year a chapter lies: a fine line of months with a marker that moves on from chapter to chapter.
public struct Ruler: Codable, Hashable, Sendable {
    public var labels: [String]
    /// In months from the left end of the line.
    public var from: Double, to: Double
    public init(labels: [String], from: Double, to: Double) { self.labels = labels; self.from = from; self.to = to }
}

public struct Title: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var text: String
    public var sub = ""
    public var start: Double
    public var duration: Double
    public var style = TitleStyle.chapter
    /// Sits behind the subject of the shot below it.
    public var behind = false
    /// Vertical centre of a hero title, 0 = top.
    public var y = 0.5
    /// Only when this title differs from the rest of the film.
    public var design: TitleDesign?
    /// Also trace the letters in front of the people, so nothing of the word is lost.
    public var outline = false
    public var ruler: Ruler?
    /// Chapter names stand on the left unless someone's face is there.
    public var right = false
    public var motion = TitleMotion.rise
    /// Counter: the dates and when each begins. Letters on the beat: when each letter arrives.
    public var labels: [String] = [], steps: [Double] = []
    public var counts: [Count] = []
    public var end: Double { start + duration }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = c.or(.id, UUID()); text = c.or(.text, ""); sub = c.or(.sub, ""); start = try c.decode(Double.self, forKey: .start); duration = try c.decode(Double.self, forKey: .duration)
        style = c.or(.style, .chapter); behind = c.or(.behind, false); y = c.or(.y, 0.5); design = c.or(.design, nil); outline = c.or(.outline, false); ruler = c.or(.ruler, nil); right = c.or(.right, false)
        motion = c.or(.motion, .rise); labels = c.or(.labels, []); steps = c.or(.steps, []); counts = c.or(.counts, [])
    }
    public init(text: String, sub: String = "", start: Double, duration: Double, style: TitleStyle = .chapter, behind: Bool = false, y: Double = 0.5) {
        self.y = y
        self.text = text; self.sub = sub; self.start = start; self.duration = duration; self.style = style; self.behind = behind
    }
}

public struct GradeLook: Codable, Hashable, Sendable, Identifiable {
    public var name: String
    public var exposure = 0.0, contrast = 1.0, saturation = 1.0
    public var shadows = [0.0, 0.0, 0.0], highlights = [1.0, 1.0, 1.0]
    public var fade = 0.0, vignette = 0.2, grain = 0.5, halation = 0.3
    public var id: String { name }

    public static let presets: [GradeLook] = [
        .init(name: "Portra", exposure: 0.05, contrast: 1.07, saturation: 0.97, shadows: [-0.004, 0.001, 0.008], highlights: [1.025, 1.0, 0.955], fade: 0.012, vignette: 0.2, grain: 0.5, halation: 0.35),
        .init(name: "Clean", contrast: 1.04, saturation: 1.02, vignette: 0.1, grain: 0.15, halation: 0.12),
        .init(name: "Golden", exposure: 0.08, contrast: 1.1, saturation: 1.03, shadows: [0.004, 0.0, -0.004], highlights: [1.07, 1.0, 0.86], fade: 0.015, vignette: 0.28, grain: 0.5, halation: 0.55),
        .init(name: "Nordic", contrast: 1.12, saturation: 0.82, shadows: [-0.006, 0.002, 0.014], highlights: [0.97, 1.0, 1.03], fade: 0.01, vignette: 0.25, grain: 0.45, halation: 0.2),
        .init(name: "Silver", contrast: 1.18, saturation: 0, highlights: [1.01, 1.0, 0.98], fade: 0.012, vignette: 0.32, grain: 0.9, halation: 0.3),
    ]
    public static func named(_ n: String) -> GradeLook { presets.first { $0.name == n } ?? presets[0] }
}

public struct Chapter: Codable, Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var title: String
    public var sub: String
    public var from: Double
    public var to: Double
    public init(title: String, sub: String, from: Double, to: Double) { self.title = title; self.sub = sub; self.from = from; self.to = to }
}

public struct Project: Codable, Sendable {
    public var title = ""
    public var width = 3840, height = 2160
    public var fps = 30.0
    public var look = GradeLook.presets[0]
    public var musicPath: String?
    public var musicEdits: [MusicEdit] = []
    public var music: MusicAnalysis?
    public var shots: [Shot] = []
    public var titles: [Title] = []
    public var chapters: [Chapter] = []
    /// Good pictures that did not make the cut, per chapter: offered when you swap a shot.
    public var bench: [[MediaItem]] = []
    public var musicGain = 1.0
    public var design = TitleDesign.classic
    /// Volume of the quiet whooshes and hits under transitions and titles, 0…1.
    public var effects = 0.5
    /// What the film was made from, so it can be made again or changed later.
    public var material: Material?
    /// For names on maps and numbers.
    public var language = FilmLanguage.pl
    public init() {}
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        title = c.or(.title, ""); width = c.or(.width, 3840); height = c.or(.height, 2160); fps = c.or(.fps, 30); look = c.or(.look, GradeLook.presets[0])
        musicPath = c.or(.musicPath, nil); musicEdits = c.or(.musicEdits, []); music = c.or(.music, nil)
        shots = try c.decode([Shot].self, forKey: .shots); titles = c.or(.titles, []); chapters = c.or(.chapters, []); bench = c.or(.bench, []); musicGain = c.or(.musicGain, 1)
        design = c.or(.design, .classic); effects = c.or(.effects, 0); material = c.or(.material, nil)
        language = c.or(.language, material?.brief.language ?? .pl)
    }
    public var duration: Double { shots.last?.end ?? 0 }
    public var aspect: Double { Double(width) / Double(height) }

    public func shotIndex(at t: Double) -> Int? {
        guard !shots.isEmpty else { return nil }
        var lo = 0, hi = shots.count - 1
        while lo < hi { let m = (lo + hi + 1) / 2; if shots[m].start <= t + 1e-9 { lo = m } else { hi = m - 1 } }
        return lo
    }

    /// The same film in another size and with another number of frames per second. Cuts are made for whole frames of the
    /// old rate, so they move to the nearest new one: at 24 instead of 30 all of them would come a little late.
    public func sized(_ short: Int? = nil, fps new: Double? = nil) -> Project {
        var p = self
        if let short {
            let k = Double(short) / Double(min(width, height))
            p.width = Int((Double(width) * k / 2).rounded()) * 2; p.height = Int((Double(height) * k / 2).rounded()) * 2
        }
        if let new, new != fps, new > 0 {
            p.fps = new
            for i in p.shots.indices.dropFirst() {
                let x = (p.shots[i].start * new).rounded() / new, end = p.shots[i].end
                guard x > p.shots[i - 1].start, x < end else { continue }
                p.shots[i - 1].duration = x - p.shots[i - 1].start; p.shots[i].start = x; p.shots[i].duration = end - x
            }
        }
        return p
    }

    public static func load(_ u: URL) throws -> Project { try JSONDecoder().decode(Project.self, from: Data(contentsOf: u)) }
    public func save(_ u: URL) throws {
        let e = JSONEncoder(); e.outputFormatting = [.withoutEscapingSlashes]
        try e.encode(self).write(to: u, options: .atomic)
    }
}

/// The choices someone made before a film was cut.
public struct Material: Codable, Sendable, Equatable {
    public var from: Double, to: Double
    public var folders: [String] = []
    public var photos = true, videos = true
    /// Pictures from chats too. Films from before version 3.2 don't say.
    public var chats: Bool?
    public var brief = Brief()
    public init(from: Double, to: Double) { self.from = from; self.to = to }
}
