import KlatkaCore
import SwiftUI

struct FilmEditor: View {
    @ObservedObject var model: Model
    @State private var tall = 292.0
    @State private var from = 0.0
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if model.library, !model.theatre { Library(model: model).frame(width: 236).background(Ink.panel); Rule() }
                VStack(spacing: 0) {
                    ZStack {
                        FilmPreview(model: model)
                        if model.guides { Thirds(aspect: model.project?.aspect ?? 1.78) }
                        if let t = model.trim { TwoUp(model: model, trim: t) }
                    }
                    .padding(model.theatre ? 0 : 14)
                    Transport(model: model, player: model.player)
                }
                if !model.theatre { Rule(); Inspector(model: model).frame(width: 322).background(Ink.panel) }
            }
            if !model.theatre {
                Rectangle().fill(Ink.line).frame(height: 1).overlay { Color.clear.frame(height: 9).contentShape(.rect).gesture(DragGesture(coordinateSpace: .global).onChanged { v in if from == 0 { from = tall }; tall = min(480, max(210, from - v.translation.height)) }.onEnded { _ in from = 0 }).pointerStyle(.rowResize) }
                VStack(spacing: 0) { StripBar(model: model); Strip(model: model) }.frame(height: tall).background(Ink.panel)
            }
        }
    }
}

struct Rule: View { var body: some View { Rectangle().fill(Ink.line).frame(width: 1) } }

/// Small square buttons used everywhere in the editor.
struct Tool: View {
    let icon: String, tip: String; var on = false, size = 13.0; let f: () -> Void
    init(_ i: String, _ t: String, on: Bool = false, size: Double = 13, _ f: @escaping () -> Void) { icon = i; tip = t; self.on = on; self.size = size; self.f = f }
    @State private var over = false
    var body: some View {
        Button(action: f) { Image(systemName: icon).font(.system(size: size, weight: .medium)).foregroundStyle(on ? Ink.amber : Ink.text.opacity(over ? 1 : 0.8)).frame(width: 28, height: 26).background(RoundedRectangle(cornerRadius: 5).fill(.white.opacity(over ? 0.08 : 0))).contentShape(.rect) }
            .buttonStyle(.plain).onHover { over = $0 }.help(tip).accessibilityLabel(tip)
    }
}

struct Transport: View {
    @ObservedObject var model: Model
    @ObservedObject var player: Player
    var body: some View {
        HStack(spacing: 2) {
            Text(code(player.time)).font(Ink.edge(13)).foregroundStyle(Ink.amber).frame(width: 84, alignment: .leading)
            Tool("sidebar.left", "Pictures (P)", on: model.library) { withAnimation(.easeOut(duration: 0.16)) { model.library.toggle() } }
            Tool("squareshape.split.3x3", "Composition lines (G)", on: model.guides) { model.guides.toggle() }
            Spacer()
            Tool("backward.end.fill", "To the start (Home)") { player.seek(0) }
            Tool("backward.frame.fill", "One frame back (←)") { player.step(-1) }
            Button { player.toggle() } label: { Group { if player.waiting { ProgressView().controlSize(.small) } else { Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.system(size: 21)) } }.frame(width: 44, height: 32).contentShape(.rect) }.buttonStyle(.plain).help("Play (Space)")
            Tool("forward.frame.fill", "One frame on (→)") { player.step(1) }
            Tool("repeat", "Repeat this shot (/)", on: player.loop != nil) { model.toggleLoop() }
            Spacer()
            if player.waiting { Text("Mixing the sound").font(.system(size: 11.5)).foregroundStyle(Ink.dim).padding(.trailing, 6) }
            if player.playing, player.shuttle != 1 { Text("\(Int(player.shuttle))×").font(Ink.edge(12)).foregroundStyle(Ink.amber).padding(.trailing, 6) }
            Tool("scissors", "Split at the playhead (⌘B)") { model.split(at: player.now) }
            Tool(model.theatre ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right", "Only the picture (F)") { withAnimation(.easeOut(duration: 0.2)) { model.theatre.toggle() } }
            Text(code(model.project?.duration ?? 0)).font(Ink.edge(13)).foregroundStyle(Ink.dim).frame(width: 84, alignment: .trailing)
        }.padding(.horizontal, 16).frame(height: 42)
    }
    func code(_ t: Double) -> String { let f = model.project?.fps ?? 30; return String(format: "%d:%02d:%02d", Int(t) / 60, Int(t) % 60, Int((t - t.rounded(.down)) * f)) }
}

struct StripBar: View {
    @ObservedObject var model: Model
    var body: some View {
        HStack(spacing: 10) {
            if let p = model.project {
                Text(model.chosen.count > 1 ? "\(model.chosen.count) of \(p.shots.count) shots" : p.mix).foregroundStyle(model.chosen.count > 1 ? Ink.amber : Ink.dim)
                OnlyPicker(model: model)
                if model.only != .all { Button("Choose") { model.chooseShown() }.controlSize(.small).disabled(!p.shots.contains(where: model.shows)).help("Choose all of these, then replace or change them on the right") }
                if let m = p.music { Text("\(Int(m.bpm.rounded())) BPM, \(m.key)").foregroundStyle(Ink.faint) }
            }
            if let w = model.working ?? model.originals.map({ "Fetching originals, \($0.0) of \($0.1)" }) { ProgressView().controlSize(.mini).scaleEffect(0.8); Text(w).foregroundStyle(Ink.faint) }
            if model.originals == nil, let s = model.safe { Image(systemName: "sdcard").foregroundStyle(Ink.dim); Text(s).foregroundStyle(Ink.dim).lineLimit(1) }
            Spacer()
            Tool("rectangle.badge.plus", "When a shot gets shorter, a new picture takes the time. Off: the shot next to it gets longer (⇧ while dragging)", on: model.filling, size: 12) { model.filling.toggle() }
            Tool("hand.point.up.left", "Skimming: the picture follows the mouse over the timeline (S)", on: model.skimming, size: 12) { model.skimming.toggle() }
            Tool("arrow.left.and.right.square", "Whole film (⇧Z)", size: 12) { model.fit() }
            Image(systemName: "minus.magnifyingglass").foregroundStyle(Ink.dim)
            Slider(value: Binding(get: { log(model.zoom) }, set: { model.zoom = exp($0) }), in: log(StripView.zooms.lowerBound)...log(StripView.zooms.upperBound)).frame(width: 130).controlSize(.mini)
            Image(systemName: "plus.magnifyingglass").foregroundStyle(Ink.dim)
        }.font(.system(size: 11)).padding(.horizontal, 14).frame(height: 30)
    }
}

struct Thirds: View {
    let aspect: Double
    var body: some View {
        GeometryReader { g in
            let w = min(g.size.width, g.size.height * aspect), h = w / aspect, r = CGRect(x: (g.size.width - w) / 2, y: (g.size.height - h) / 2, width: w, height: h)
            Path { p in for k in 1...2 { let x = r.minX + r.width * Double(k) / 3, y = r.minY + r.height * Double(k) / 3; p.move(to: .init(x: x, y: r.minY)); p.addLine(to: .init(x: x, y: r.maxY)); p.move(to: .init(x: r.minX, y: y)); p.addLine(to: .init(x: r.maxX, y: y)) } }.stroke(.white.opacity(0.35), lineWidth: 0.75)
        }.allowsHitTesting(false)
    }
}

/// Both sides of a cut while it is being moved: the last picture before it, the first one after it.
struct TwoUp: View {
    @ObservedObject var model: Model
    let trim: Model.Trim
    @State private var pics: [CGImage?] = [nil, nil]
    @State private var asked = 0.0
    var body: some View {
        if let p = model.project, p.shots.indices.contains(trim.shot) {
            let s = p.shots[trim.shot], one = 1 / p.fps
            VStack(spacing: 10) {
                HStack(spacing: 6) {
                    side(pics[0], stand(trim.slip ? s : p.shots[max(0, trim.shot - 1)], trim.slip ? 0 : 1), trim.slip ? "Begins with" : "Last picture of \(trim.shot)", trim.slip ? nil : p.shots[max(0, trim.shot - 1)].duration)
                    side(pics[1], stand(s, trim.slip ? 1 : 0), trim.slip ? "Ends with" : "First picture of \(trim.shot + 1)", trim.slip ? nil : s.duration)
                }
                Group {
                    if trim.slip { Text("Starts at \(clock(trim.now)) of \(clock(s.cells[0].item.duration))  \(signed(trim.now - trim.was))") }
                    else { Text("\(signed(trim.now - trim.was))  \(trim.beat ? "on the beat" : "free")") }
                }.font(Ink.edge(13)).foregroundStyle(Ink.amber)
            }
            .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
            .task(id: "\(trim.now)") {
                let at = trim.slip ? [s.start + 0.02, s.end - one * 1.5] : [max(0, s.start - one * 1.5), s.start + 0.01]
                // small pictures stand in until the sharp ones are there
                pics = [nil, nil]
                for _ in 0..<12 {
                    let r = await model.player.view?.stills(at, width: 900) ?? [nil, nil]; if Task.isCancelled { return }
                    pics = r; if r.allSatisfy({ $0 != nil }) { break }
                }
            }
        }
    }
    func stand(_ s: Shot, _ u: Double) -> Thumb { let c = s.cells[0]; return Thumb(item: c.item, at: c.item.kind == .video ? c.sourceTime(s.duration * u, s.duration) : nil, focus: CGPoint(x: c.fx, y: c.fy)) }
    func side(_ i: CGImage?, _ small: Thumb, _ t: String, _ d: Double?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Group { if let i { Image(decorative: i, scale: 1).resizable() } else { small } }.aspectRatio(model.project?.aspect ?? 1.78, contentMode: .fit).clipShape(.rect(cornerRadius: 3))
            HStack { Text(t); Spacer(); if let d { Text(String(format: "%.2f s", d)).font(Ink.edge(11)) } }.font(.system(size: 11)).foregroundStyle(Ink.dim)
        }
    }
    func signed(_ d: Double) -> String { String(format: "%@%.2f s", d < -0.004 ? "−" : "+", abs(d)) }
}

// MARK: - Pictures

/// Everything that could go into the film, to be dragged onto the timeline or the storyboard.
struct Library: View {
    @ObservedObject var model: Model
    @State private var scope = Model.Scope.chapter
    @State private var kind: MediaKind?
    @State private var fresh = false
    @State private var words = ""
    @State private var list: [MediaItem] = []
    var body: some View {
        let ch = chapter, used = used, l = list.filter { !fresh || !used.contains($0.id) }
        VStack(spacing: 0) {
            HStack(spacing: 7) { Image(systemName: "magnifyingglass").foregroundStyle(Ink.dim); TextField("Find a picture", text: $words).textFieldStyle(.plain); if !words.isEmpty { Button { words = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).foregroundStyle(Ink.faint) } }.font(.system(size: 12)).padding(.horizontal, 10).frame(height: 30).background(Ink.well).clipShape(.rect(cornerRadius: 6)).padding([.horizontal, .top], 10)
            VStack(spacing: 6) {
                Picker("", selection: $scope) { ForEach(Model.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().controlSize(.small).help("From this chapter, from the time the film is about, or from the whole folder")
                KindPicker(kind: $kind)
                HStack { Toggle("Only unused", isOn: $fresh).toggleStyle(.checkbox); Spacer(); Text(l.count.formatted()).foregroundStyle(Ink.faint) }.font(.system(size: 11))
            }.padding(10)
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 4) {
                    ForEach(l) { m in
                        SkimThumb(item: m).aspectRatio(1.4, contentMode: .fit).clipShape(.rect(cornerRadius: 4))
                            .overlay { if used.contains(m.id) { RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.45)).overlay { Image(systemName: "checkmark").foregroundStyle(Ink.amber) }.allowsHitTesting(false) } }
                            .overlay(alignment: .bottomTrailing) { if m.kind == .video { Text(clock(m.duration)).font(Ink.edge(9)).padding(3).allowsHitTesting(false) } }
                            .draggable(Carry.item(m)) { Thumb(item: m).frame(width: 110, height: 74).clipShape(.rect(cornerRadius: 4)) }
                            .onTapGesture(count: 2) { if let i = model.selected { model.swap(i, m) } }
                            .contextMenu { if let i = model.selected { Button("Use for Shot \(i + 1)") { model.swap(i, m) }; Button("Add After Shot \(i + 1)") { model.insert(m, at: i, after: true) } } }
                            .help(m.name + ", " + stamp(m.date))
                    }
                }.padding(.horizontal, 10)
                if l.isEmpty { Text(words.isEmpty ? "Nothing here" : "Nothing like that here").font(.system(size: 12)).foregroundStyle(Ink.faint).padding(.top, 30) }
            }
            Text(model.selected == nil ? (model.mode == .board ? "Drag a picture onto a shot" : "Drag a picture onto the timeline") : "Double-click to use it for the chosen shot").font(.system(size: 10.5)).foregroundStyle(Ink.faint).padding(8)
        }
        .task(id: "\(words) \(scope) \(String(describing: kind)) \(scope == .chapter ? ch : 0) \(model.items.count) \(model.filmURL?.path ?? "")") {
            var l = model.stock(scope, ch).filter { kind == nil || $0.kind == kind }
            let q = words.trimmingCharacters(in: .whitespaces)
            if q.count > 1 {
                try? await Task.sleep(for: .milliseconds(250)); if Task.isCancelled { return }
                let h = await Model.find(q, model.analyses); if Task.isCancelled { return }
                l = l.filter { h[$0.id] != nil }.sorted { h[$0.id]! > h[$1.id]! }
            } else if scope == .chapter, let p = model.project, p.bench.indices.contains(ch) {
                // what the director liked comes first
                let have = Set(l.map(\.id)), good = p.bench[ch].filter { have.contains($0.id) }, g = Set(good.map(\.id)); l = good + l.filter { !g.contains($0.id) }
            }
            list = l
        }
    }
    private var used: Set<String> { Set(model.project?.shots.flatMap { $0.cells.map(\.item.id) } ?? []) }
    private var chapter: Int { guard let p = model.project else { return 0 }; let i = model.selected ?? p.shotIndex(at: model.player.now) ?? 0; return p.shots.indices.contains(i) ? p.shots[i].chapter : 0 }
}

func stamp(_ d: Double) -> String { Date(timeIntervalSince1970: d).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: TimeZone(identifier: "UTC")!)) }

// MARK: - Inspector

struct Inspector: View {
    @ObservedObject var model: Model
    var body: some View {
        ScrollView {
            if let p = model.project {
                if let id = model.titleID, let t = p.titles.first(where: { $0.id == id }) { TitlePanel(model: model, t: t, p: p).padding(18).id(id) }
                else if model.chosen.count > 1 { ManyPanel(model: model, p: p).padding(18) }
                else if let i = model.selected, p.shots.indices.contains(i) { ShotPanel(model: model, i: i, s: p.shots[i], p: p).padding(18) }
                else { FilmPanel(model: model, p: p).padding(18) }
            }
        }.scrollIndicators(.never)
    }
}

struct Head<T: View>: View {
    let title: String; let tools: T
    init(_ t: String, @ViewBuilder _ b: () -> T) { title = t; tools = b() }
    var body: some View { HStack(spacing: 0) { Text(title).font(Ink.serif(22)).lineLimit(1); Spacer(minLength: 8); tools } }
}

/// Four ways of lettering, shown as they are.
struct DesignPicker: View {
    let now: TitleDesign?; let pick: (TitleDesign) -> Void
    var body: some View {
        HStack(spacing: 6) { ForEach(TitleDesign.allCases) { d in
            let on = d == now
            Button { pick(d) } label: {
                VStack(spacing: 5) { sample(d).frame(height: 26); Text(d.title).font(.system(size: 10)).foregroundStyle(on ? Ink.amber : Ink.dim) }
                    .frame(maxWidth: .infinity).padding(.vertical, 8).background(Ink.well).clipShape(.rect(cornerRadius: 6)).overlay { if on { RoundedRectangle(cornerRadius: 6).strokeBorder(Ink.amber, lineWidth: 1.5) } }.contentShape(.rect)
            }.buttonStyle(.plain).help(d.hint)
        } }
    }
    @ViewBuilder func sample(_ d: TitleDesign) -> some View {
        switch d {
        case .classic: Text("Klatka").font(.system(size: 18, weight: .semibold, design: .serif)).fixedSize()
        case .modern: Text("KLATKA").font(.system(size: 23, weight: .black).width(.compressed)).fixedSize()
        case .editorial: Text("Klatka").font(.system(size: 19, design: .serif).italic()).fixedSize()
        case .quiet: Text("KLATKA").font(.system(size: 9.5, weight: .medium)).tracking(2.4).fixedSize()
        }
    }
}

struct FilmPanel: View {
    @ObservedObject var model: Model
    let p: Project
    func bind<T>(_ k: WritableKeyPath<Project, T>) -> Binding<T> { Binding(get: { model.project?[keyPath: k] ?? p[keyPath: k] }, set: { v in model.nudge { $0[keyPath: k] = v } }) }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Head(p.title.isEmpty ? "Untitled" : p.title) { EmptyView() }
                Text("\(p.mix). Choose a shot, a cut or a title to change it.").font(.system(size: 12)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            }
            Row("Beginning") { Ways(model: model, p: p, ending: false) }
            Row("Ending") { VStack(alignment: .leading, spacing: 7) { Ways(model: model, p: p, ending: true); Text("Click one to see it. The rest of the film stays, and ⌘Z brings the old one back.").font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) } }
            Row("Lettering") { DesignPicker(now: p.design) { d in model.edit { $0.design = d } } }
            Row("Film stock") {
                VStack(spacing: 10) {
                    HStack(spacing: 4) { ForEach(GradeLook.presets) { l in
                        let on = p.look.name == l.name
                        Button { model.edit { $0.look = l } } label: { Text(l.name).font(.system(size: 11.5, weight: on ? .semibold : .regular)).foregroundStyle(on ? .black : Ink.text).frame(maxWidth: .infinity).frame(height: 26).background(on ? Ink.amber : Ink.well).clipShape(.rect(cornerRadius: 5)) }.buttonStyle(.plain)
                    } }
                    VStack(spacing: 6) {
                        Dial("Exposure", bind(\.look.exposure), -1...1, mark: model.mark); Dial("Contrast", bind(\.look.contrast), 0.9...1.4, mark: model.mark); Dial("Colour", bind(\.look.saturation), 0...1.5, mark: model.mark)
                        Dial("Grain", bind(\.look.grain), 0...1.5, mark: model.mark); Dial("Glow", bind(\.look.halation), 0...1, mark: model.mark); Dial("Vignette", bind(\.look.vignette), 0...0.8, mark: model.mark)
                    }
                }
            }
            Row("Music") { FilmSong(model: model, listener: model.listener, p: p) }
            Row("Sound") { VStack(spacing: 6) { Dial("Loudness", bind(\.musicGain), 0.3...1.2, mark: model.mark); Dial("Effects", bind(\.effects), 0...1, mark: model.mark).help("Quiet whooshes and hits under transitions and titles") } }
            if p.material != nil {
                Row("Cut it again") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker(p.aspect > 1 ? "Upright pictures" : "Wide pictures", selection: $model.brief.upright) { ForEach(Upright.allCases) { Text($0.title).tag($0) } }
                        Dial("Videos", $model.brief.video, 0...1).help("How much of the film should be video: a little, or as much as there is")
                        Dial("Pace", $model.brief.pace, 0...1).help("Calm to hectic; in the middle it follows the music")
                        Dial("Effects", $model.brief.flair, 0...1).help("Restrained to spectacular: how often panels, prints, gallery flights, maps, cut-outs and time tricks appear")
                        Toggle("Close with the time in numbers", isOn: $model.brief.numbers).toggleStyle(.checkbox)
                        HStack { Button("Apply") { model.apply() }.help("Same film with these choices"); Button("Surprise me") { model.apply(another: true) }.help("Same material and choices, a different film"); Spacer() }.controlSize(.regular)
                        Text("Locked shots stay where they are. ⌘Z brings this version back.").font(.system(size: 11)).foregroundStyle(Ink.faint).fixedSize(horizontal: false, vertical: true)
                    }.font(.system(size: 12))
                }
            }
            Row("Titles") {
                VStack(spacing: 1) { ForEach(p.titles) { t in
                    Button { model.titleID = t.id; model.player.seek(t.start + min(1.6, t.duration * 0.6)) } label: {
                        HStack { Text(clock(t.start)).font(Ink.edge(10)).foregroundStyle(Ink.amber).frame(width: 34, alignment: .leading); Text(t.text).font(Ink.serif(13.5)).lineLimit(1); Spacer(); Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(Ink.faint) }.frame(height: 25).contentShape(.rect)
                    }.buttonStyle(.plain)
                }; Button { model.addTitle(at: model.player.now) } label: { Label("Add a title at the playhead", systemImage: "plus").font(.system(size: 12)).foregroundStyle(Ink.amber).frame(maxWidth: .infinity, alignment: .leading).frame(height: 28).contentShape(.rect) }.buttonStyle(.plain) }
            }
        }
    }
}

struct Dial: View {
    let name: String; @Binding var v: Double; let r: ClosedRange<Double>; var mark: (() -> Void)?
    init(_ n: String, _ b: Binding<Double>, _ r: ClosedRange<Double>, mark: (() -> Void)? = nil) { name = n; _v = b; self.r = r; self.mark = mark }
    var body: some View { HStack { Text(name).font(.system(size: 12)).foregroundStyle(Ink.dim).frame(width: 72, alignment: .leading); Slider(value: $v, in: r) { if $0 { mark?() } }.controlSize(.mini) } }
}

struct TitlePanel: View {
    @ObservedObject var model: Model
    let t: Title, p: Project
    func bind<T>(_ k: WritableKeyPath<Title, T>) -> Binding<T> { Binding(get: { model.project?.titles.first { $0.id == t.id }?[keyPath: k] ?? t[keyPath: k] }, set: { v in model.title(t.id) { $0[keyPath: k] = v } }) }
    var body: some View {
        let design = t.design ?? p.design, under = p.shotIndex(at: t.start + 0.05).map { p.shots[$0] }
        VStack(alignment: .leading, spacing: 20) {
            Head(t.style == .hero ? "Film title" : t.style == .closing ? "Closing title" : "Title") {
                Tool("trash", "Remove (⌫)") { model.removeTitle(t.id) }; Tool("xmark", "Close (Esc)") { model.titleID = nil }
            }
            VStack(spacing: 6) {
                TextField("Title", text: bind(\.text)).font(Ink.serif(17)); Rectangle().fill(Ink.line).frame(height: 1)
                TextField("Line below", text: bind(\.sub)).font(.system(size: 12.5)); Rectangle().fill(Ink.line).frame(height: 1)
            }.textFieldStyle(.plain)
            Row("Kind") { Picker("", selection: Binding(get: { t.style }, set: { v in model.mark(); model.title(t.id) { $0.style = v; if v != .hero { $0.behind = false } } })) { Text("Film title").tag(TitleStyle.hero); Text("Chapter").tag(TitleStyle.chapter); Text("Closing").tag(TitleStyle.closing) }.pickerStyle(.segmented).labelsHidden() }
            if t.style == .hero, under?.layout != .letters {
                Row("Comes in") { Picker("", selection: Binding(get: { t.motion }, set: { model.motion(t.id, $0) })) { ForEach(TitleMotion.allCases) { Text($0.title).tag($0) } }.labelsHidden() }
            }
            Row("Lettering") {
                VStack(alignment: .leading, spacing: 8) {
                    DesignPicker(now: design) { d in model.mark(); model.title(t.id) { $0.design = d == p.design ? nil : d } }
                    if t.design != nil { Button("Same as the rest of the film") { model.mark(); model.title(t.id) { $0.design = nil } }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Ink.amber) }
                }
            }
            if t.style == .hero, under?.layout != .letters {
                Row("Place") {
                    VStack(alignment: .leading, spacing: 8) {
                        Dial("Height", bind(\.y), 0.15...0.85, mark: model.mark)
                        if design != .quiet {
                            Toggle("Stand behind the people", isOn: bind(\.behind)).toggleStyle(.checkbox)
                            if t.behind { Toggle("Trace hidden parts with a fine line", isOn: bind(\.outline)).toggleStyle(.checkbox); if let u = under { quality(u) } }
                        }
                    }.font(.system(size: 12))
                }
            }
            if t.style == .chapter { Row("Side") { Picker("", selection: bind(\.right)) { Text("Left").tag(false); Text("Right").tag(true) }.pickerStyle(.segmented).labelsHidden().disabled(design == .quiet) } }
            Row("Time") { VStack(spacing: 6) { Dial("Begins", Binding(get: { t.start }, set: { v in model.title(t.id) { $0.start = v } }), max(0, t.start - 4)...min(p.duration, t.start + 4), mark: model.mark); Dial("Lasts", bind(\.duration), 0.8...10, mark: model.mark) } }
            Text("On the timeline, drag the title to move it and its ends to make it longer.").font(.system(size: 11)).foregroundStyle(Ink.faint).fixedSize(horizontal: false, vertical: true)
        }
    }
    @ViewBuilder func quality(_ s: Shot) -> some View {
        if s.item.kind != .photo { note("exclamationmark.triangle", "Only works on photos. On this video the lettering stands in front.") }
        else if let i = Cutout.info(s.item) {
            if i.score >= Cutout.fine { note("checkmark.circle", "Clean outline, \(Int(i.score * 100)) %") } else { note("exclamationmark.triangle", "The outline of this picture is too uncertain (\(Int(i.score * 100)) %), so the lettering stands in front.") }
        } else { note("hourglass", "The people are being cut out, this takes a few seconds.") }
    }
    func note(_ i: String, _ t: String) -> some View { Label(t, systemImage: i).font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
}

/// Says whether the person in a photograph can be cut out cleanly.
struct Cutting: View {
    let item: MediaItem
    @State private var score: Double?
    var body: some View {
        Group {
            if let q = score { if q < Cutout.fine { Label("The outline is too uncertain in this picture, so nothing happens.", systemImage: "exclamationmark.triangle") } else { Label("Clean outline, \(Int(q * 100)) %", systemImage: "checkmark.circle") } }
            else { Label("The people are being cut out, this takes a few seconds.", systemImage: "hourglass") }
        }
        .font(.system(size: 11)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
        .task(id: item.id) { score = Cutout.info(item)?.score; while score == nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(400)); score = Cutout.info(item)?.score } }
    }
}

struct TransitionPicker: View {
    let now: TransitionKind?, letters: Bool; let pick: (TransitionKind) -> Void
    @State private var over: TransitionKind?
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 5), spacing: 5) {
                ForEach(TransitionKind.allCases.filter { $0 != .into || letters }, id: \.self) { k in
                    let on = k == now
                    Button { pick(k) } label: { Image(systemName: k.icon).font(.system(size: 14, weight: .medium)).foregroundStyle(on ? .black : Ink.text).frame(maxWidth: .infinity).frame(height: 32).background(on ? Ink.amber : over == k ? Ink.line : Ink.well).clipShape(.rect(cornerRadius: 6)).contentShape(.rect) }
                        .buttonStyle(.plain).onHover { if $0 { over = k } else if over == k { over = nil } }.help(k.title).accessibilityLabel(k.title)
                }
            }
            let k = over ?? now
            Text(k.map { "\($0.title). \($0.hint)" } ?? "Different kinds").font(.system(size: 11)).foregroundStyle(Ink.dim)
        }
    }
}

/// Several shots at once.
struct ManyPanel: View {
    @ObservedObject var model: Model
    let p: Project
    var body: some View {
        let s = model.chosen.sorted().filter { p.shots.indices.contains($0) }.map { p.shots[$0] }, kinds = Set(s.map(\.transition.kind)), locked = s.allSatisfy(\.locked)
        VStack(alignment: .leading, spacing: 20) {
            Head("\(s.count) shots") { Tool(locked ? "lock.fill" : "lock.open", "Lock (⌘L)", on: locked) { model.each { $0.locked = !locked } }; Tool("trash", "Remove (⌫)") { model.removeChosen() }; Tool("xmark", "Close (Esc)") { model.selected = nil } }
            Text(String(format: "%.1f seconds together", s.map(\.duration).reduce(0, +))).font(.system(size: 12)).foregroundStyle(Ink.dim)
            Row("Replace with") { HStack { Button("Other pictures") { model.renew(model.chosen.sorted(), nil) }; Button("Videos") { model.renew(model.chosen.sorted(), .video) }; Button("Photos") { model.renew(model.chosen.sorted(), .photo) } }.help("What fits best and isn't in the film yet. Locked shots stay.") }
            Row("Come in with") { TransitionPicker(now: kinds.count == 1 ? kinds.first : nil, letters: false) { k in if let i = model.chosen.first { model.transition(i, k) } } }
            Row("Exposure") { HStack { Button("Darker") { model.each { for k in $0.cells.indices { $0.cells[k].ev -= 0.15 } } }; Button("Brighter") { model.each { for k in $0.cells.indices { $0.cells[k].ev += 0.15 } } } } }
            Row("3D depth") { HStack { ForEach([("None", 0.0), ("Subtle", 0.6), ("Normal", 0.9)], id: \.0) { n, v in Button(n) { model.each { for k in $0.cells.indices where $0.cells[k].item.kind == .photo { $0.cells[k].parallax = v } } } } } }
        }.controlSize(.small)
    }
}

struct ShotPanel: View {
    @ObservedObject var model: Model
    let i: Int, s: Shot, p: Project
    func set(_ f: @escaping (inout Shot) -> Void) { model.edit { if $0.shots.indices.contains(i) { f(&$0.shots[i]) } } }
    func slide(_ get: @escaping (Shot) -> Double, _ put: @escaping (inout Shot, Double) -> Void) -> Binding<Double> { Binding(get: { get(s) }, set: { v in model.nudge { if $0.shots.indices.contains(i) { put(&$0.shots[i], v) } } }) }

    var body: some View {
        let c = s.cells[0], video = c.item.kind == .video
        VStack(alignment: .leading, spacing: 20) {
            Head("Shot \(i + 1)") {
                Tool("arrow.triangle.2.circlepath", "Try the next picture (R)") { model.next(i) }
                Tool(s.locked ? "lock.fill" : "lock.open", "Locked shots survive “Another version” (⌘L)", on: s.locked) { set { $0.locked.toggle() } }
                Tool("trash", "Remove; the shot before it gets longer (⌫)") { model.removeChosen() }
                Tool("xmark", "Close (Esc)") { model.selected = nil }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(s.why.prefix(1).uppercased() + s.why.dropFirst()).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                Text("\(c.item.name), \(stamp(c.item.date))").font(.system(size: 11)).foregroundStyle(Ink.dim).textSelection(.enabled)
            }
            if let t = p.titles.first(where: { $0.style == .hero }), p.shotIndex(at: t.start + 0.05) == i { Row("Beginning") { Ways(model: model, p: p, ending: false) } }
            if i == p.shots.count - 1 { Row("Ending") { Ways(model: model, p: p, ending: true) } }
            if s.layout != .letters { Row("Replace with") { Replacing(model: model, i: i, s: s) } }
            Row("Length") { Lasting(model: model, i: i, s: s, p: p) }
            if video, s.single, i < p.shots.count - 1 { Row("Jump cuts") { Jumping(model: model, i: i, s: s, p: p) } }
            if i > 0 {
                Row("Comes in with") {
                    VStack(spacing: 8) {
                        TransitionPicker(now: s.transition.kind, letters: p.shots[i - 1].layout == .letters) { model.transition(i, $0) }
                        if ![.cut, .into].contains(s.transition.kind) { Dial("Lasts", slide({ $0.transition.duration }, { $0.transition.duration = $1 }), 0.2...max(0.5, min(2.4, min(s.duration, p.shots[i - 1].duration) * 1.2)), mark: model.mark) }
                    }
                }
            }
            let odd = Director.odd(s.cells[s.hero].item, p.aspect), ways: [ShotLayout] = odd ? (Director.upright(s.cells[s.hero].item, p.aspect) ? [.full, .whole, .duo, .trio, .quad] : [.full, .whole, .quad]) : [.full, .quad, .prints, .gallery]
            if ways.contains(s.layout) || [.prints, .gallery].contains(s.layout), i < p.shots.count - 1 {
                Row("Shown as") {
                    HStack(spacing: 5) { ForEach(ways, id: \.self) { l in
                        let on = s.layout == l
                        Button { model.reshape(i, l) } label: { Image(systemName: l.icon).font(.system(size: 14, weight: .medium)).foregroundStyle(on ? .black : Ink.text).frame(maxWidth: .infinity).frame(height: 32).background(on ? Ink.amber : Ink.well).clipShape(.rect(cornerRadius: 5)).contentShape(.rect) }
                            .buttonStyle(.plain).help(l == .full && odd ? "Fills the frame, cropped" : l.title + (s.single && [.full, .whole].contains(l) ? "" : ", with other pictures of this chapter")).accessibilityLabel(l == .full && odd ? "Fills the frame" : l.title)
                    } }
                }
            }
            if s.layout == .whole {
                let st = s.stand ?? Stand()
                Row("Where it stands") {
                    Picker("", selection: Binding(get: { st.side < -0.2 ? -1 : st.side > 0.2 ? 1 : 0 }, set: { v in set { $0.stand = Stand(side: v, move: st.move, open: st.open) } })) { Text("Left").tag(-1.0); Text("Middle").tag(0.0); Text("Right").tag(1.0) }.pickerStyle(.segmented).labelsHidden()
                }
                Row("Movement") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("", selection: Binding(get: { st.move }, set: { model.stand(i, .whole, Stand(side: st.side, move: $0, open: 0)) })) { ForEach(Stand.Move.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
                        Dial("Width", slide({ $0.stand?.open ?? 0 }, { s, v in s.stand?.open = v }), 0...0.9, mark: model.mark).help("How much of the frame it fills. Wider means more is cut off above and below.")
                    }
                }
            }
            if s.layout == .map, s.route != nil {
                Row("Names on the map") {
                    VStack(spacing: 6) {
                        TextField("From", text: Binding(get: { s.route?.from.name ?? "" }, set: { v in model.nudge { if $0.shots.indices.contains(i) { $0.shots[i].route?.from.name = v } } })).textFieldStyle(.roundedBorder)
                        TextField("To", text: Binding(get: { s.route?.to.name ?? "" }, set: { v in model.nudge { if $0.shots.indices.contains(i) { $0.shots[i].route?.to.name = v } } })).textFieldStyle(.roundedBorder)
                    }
                }
            } else if [.quad, .prints, .gallery, .rewind, .wall].contains(s.layout) {
                Text(s.layout == .quad ? "The panels open one after another, then “\(s.cells[s.hero].item.name)” takes over. Choose another picture above to change which one." : "Made of \(s.tiles.count + 1) pictures. The one above has the main part; choose another to change it.").font(.system(size: 12)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            } else if s.layout == .letters {
                Text("Each letter shows another moment. Choose another beginning above to change it.").font(.system(size: 12)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
            } else if video {
                Row("Part of the video") {
                    VStack(alignment: .leading, spacing: 6) {
                        Slider(value: Binding(get: { c.sourceIn }, set: { model.slip(i, to: $0) }), in: 0...max(0.5, c.item.duration - s.duration)) { on in if on { model.mark() } else { model.fetchOriginals() } }.controlSize(.mini)
                        if let a = model.analyses[c.item.id]?.0 {
                            let best = a.moments.sorted { $0.look.aesthetic + ($0.sounds["laughter"] ?? 0) > $1.look.aesthetic + ($1.sounds["laughter"] ?? 0) }.prefix(8).sorted { $0.time < $1.time }
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) { ForEach(best, id: \.time) { m in Thumb(item: c.item, at: m.time).aspectRatio(1.5, contentMode: .fit).clipShape(.rect(cornerRadius: 4)).overlay(alignment: .bottomLeading) { Text(clock(m.time)).font(Ink.edge(9)).padding(3) }.overlay(alignment: .topTrailing) { if (m.sounds["laughter"] ?? 0) > 0.3 { Text("ha").font(Ink.edge(9)).foregroundStyle(Ink.amber).padding(3) } }.onTapGesture { set { $0.cells[0].sourceIn = max(0, m.time - s.duration * 0.4) }; model.fetchOriginals() } } }
                        }
                    }
                }
                Row("Time runs") {
                    HStack(spacing: 5) { ForEach(Play.allCases) { k in
                        let on = c.play == k
                        Button { model.play(i, k) } label: { Image(systemName: k.icon).font(.system(size: 13, weight: .medium)).foregroundStyle(on ? .black : Ink.text).frame(maxWidth: .infinity).frame(height: 30).background(on ? Ink.amber : Ink.well).clipShape(.rect(cornerRadius: 5)).contentShape(.rect) }
                            .buttonStyle(.plain).help(k.title).accessibilityLabel(k.title)
                    } }
                }
                if c.play != .stutter { Row("Speed") {
                    Picker("", selection: Binding(get: { c.rateIn != c.rateOut ? 9 : c.rateIn }, set: { v in set { for k in $0.cells.indices { if v == 9 { $0.cells[k].rateIn = 2.4; $0.cells[k].rateOut = 0.5 } else { $0.cells[k].rateIn = v; $0.cells[k].rateOut = v } } } })) {
                        Text("½×").tag(0.5); Text("1×").tag(1.0); Text("2×").tag(2.0); Text("Ramp").tag(9.0); if ![0.5, 1, 2].contains(c.rateIn), c.rateIn == c.rateOut { Text(String(format: "%.1f×", c.rateIn)).tag(c.rateIn) }
                    }.pickerStyle(.segmented).labelsHidden()
                }
                }
                Row("Original sound") { VStack(alignment: .leading, spacing: 8) { Slider(value: slide({ $0.sound }, { $0.sound = $1 }), in: 0...1) { if $0 { model.mark() } }.controlSize(.mini); Toggle("Hold the picture steady", isOn: Binding(get: { c.steady }, set: { v in set { for k in $0.cells.indices { $0.cells[k].steady = v } } })).toggleStyle(.checkbox) } }
            } else if s.layout != .whole {
                Row("Camera move") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 4) { ForEach([("plus.magnifyingglass", "Closer"), ("minus.magnifyingglass", "Away"), ("arrow.left", "Left"), ("arrow.right", "Right"), ("pause", "Still")], id: \.1) { ic, n in Button { move(n) } label: { Image(systemName: ic).font(.system(size: 13)).frame(maxWidth: .infinity).frame(height: 30).background(Ink.well).clipShape(.rect(cornerRadius: 6)).contentShape(.rect) }.buttonStyle(.plain).help(n).accessibilityLabel(n) } }
                        Dial("3D depth", slide({ $0.cells[0].parallax }, { s, v in for k in s.cells.indices { s.cells[k].parallax = v } }), 0...1.6, mark: model.mark)
                        if s.layout == .full, s.duration > 0.9, !p.titles.contains(where: { $0.behind && $0.start < s.end && $0.end > s.start }) {
                            Toggle("Step out of the photograph on the beat", isOn: Binding(get: { s.pop != nil }, set: { model.pop(i, $0) })).toggleStyle(.checkbox)
                            if s.pop != nil { Cutting(item: c.item) }
                        }
                        if c.parallax > 0, let q = Cutout.info(c.item), q.faces > 0, q.score < Cutout.usable { Text("No clean outline in this picture, so it stays flat.").font(.system(size: 11)).foregroundStyle(Ink.faint).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                }
            }
            if [.full, .duo, .trio, .whole].contains(s.layout) {
                Row("Picture") {
                    VStack(spacing: 6) {
                        Dial("Zoom", slide({ $0.cells[0].from.zoom }, { s, v in for k in s.cells.indices { let d = s.cells[k].to.zoom / s.cells[k].from.zoom; s.cells[k].from.zoom = v; s.cells[k].to.zoom = v * d } }), 1...2.5, mark: model.mark)
                        Dial("Exposure", slide({ $0.cells[0].ev }, { s, v in for k in s.cells.indices { s.cells[k].ev = v } }), -1.5...1.5, mark: model.mark)
                        Text("Drag in the picture to reframe it, pinch to zoom.").font(.system(size: 11)).foregroundStyle(Ink.faint).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
    func move(_ n: String) {
        set { s in for k in s.cells.indices {
            var c = s.cells[k]
            let z = min(c.from.zoom, c.to.zoom), cx = (c.from.cx + c.to.cx) / 2, cy = (c.from.cy + c.to.cy) / 2
            c.from = Framing(cx: cx, cy: cy, zoom: z); c.to = c.from
            if n != "Still", c.parallax == 0 { c.parallax = 0.8 }
            switch n {
            case "Closer": c.to.zoom = z * 1.12
            case "Away": c.from.zoom = z * 1.12
            case "Left": c.from.zoom = max(z, 1.1); c.to.zoom = c.from.zoom; c.from.cx += 0.05; c.to.cx -= 0.05; c.parallaxDir = [-1, 0]
            case "Right": c.from.zoom = max(z, 1.1); c.to.zoom = c.from.zoom; c.from.cx -= 0.05; c.to.cx += 0.05; c.parallaxDir = [1, 0]
            default: c.parallax = 0
            }
            s.cells[k] = c
        } }
    }
}
