import KlatkaCore
import SwiftUI

/// The whole film at a glance, chapter by chapter: watch it, reorder, replace, add, lock and move whole chapters.
struct Board: View {
    @ObservedObject var model: Model
    @State private var size = 172.0
    @State private var at: Int?
    var body: some View {
        if let p = model.project {
            HStack(spacing: 0) {
                if model.library { Library(model: model).frame(width: 236).background(Ink.panel); Rule() }
                ScrollViewReader { sc in
                    VStack(spacing: 0) {
                        HStack(spacing: 18) {
                            VStack(spacing: 4) { FilmPreview(model: model).aspectRatio(p.aspect, contentMode: .fit).clipShape(.rect(cornerRadius: 5)); MiniTransport(model: model, player: model.player) }.frame(maxWidth: 330)
                            VStack(alignment: .leading, spacing: 10) {
                                Overview(model: model, p: p) { show($0, p, sc) }
                                HStack(spacing: 14) { key(Ink.amber, "Video"); key(Color(white: 0.62), "Photo"); Text(p.mix).foregroundStyle(Ink.dim); Spacer() }.font(.system(size: 11))
                            }
                        }.padding(.horizontal, 18).padding(.vertical, 12).frame(height: 226).background(Ink.panel)
                        Rectangle().fill(Ink.line).frame(height: 1)
                        bar(p)
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 26) { ForEach(groups(p), id: \.first) { g in section(p, g).id("group \(g[0])") } }.padding(.horizontal, 18).padding(.bottom, 22).padding(.top, 6)
                            if !p.shots.contains(where: model.shows) { Text("No shots like that in this film").foregroundStyle(Ink.dim).padding(.top, 40) }
                        }
                        .onAppear { if let i = model.selected { show(i, p, sc) } }
                        .onReceive(model.player.$time.map { [weak model] t in model?.project?.shotIndex(at: t) }.removeDuplicates()) { i in at = i; if model.player.playing, let i { show(i, p, sc) } }
                    }
                }
                Rule(); Inspector(model: model).frame(width: 322).background(Ink.panel)
            }
        }
    }
    private func key(_ c: Color, _ t: String) -> some View { HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 12, height: 8); Text(t) }.foregroundStyle(Ink.dim) }
    private func show(_ i: Int, _ p: Project, _ sc: ScrollViewProxy) {
        // the section first: cards that were never on screen can't be scrolled to
        if let g = groups(p).first(where: { $0.contains(i) }) { sc.scrollTo("group \(g[0])", anchor: .top) }
        DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.2)) { sc.scrollTo(i, anchor: .center) } }
    }
    private func bar(_ p: Project) -> some View {
        HStack(spacing: 12) {
            Tool("sidebar.left", "Pictures to drag in (P)", on: model.library) { withAnimation(.easeOut(duration: 0.16)) { model.library.toggle() } }
            OnlyPicker(model: model)
            if model.only != .all { let n = p.shots.filter(model.shows).count; Button("Choose \(n == 1 ? "this one" : "these \(n)")") { model.chooseShown() }.controlSize(.small).disabled(n == 0).help("Then change or replace all of them on the right") }
            Text("Drag to reorder, double-click to play from there").foregroundStyle(Ink.faint).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "photo").font(.system(size: 9)).foregroundStyle(Ink.dim); Slider(value: $size, in: 110...300).frame(width: 110).controlSize(.mini); Image(systemName: "photo").font(.system(size: 14)).foregroundStyle(Ink.dim)
        }.font(.system(size: 11)).padding(.horizontal, 14).frame(height: 40)
    }
    /// Neighbouring shots of the same chapter.
    private func groups(_ p: Project) -> [[Int]] {
        var r: [[Int]] = []
        for i in p.shots.indices { if let l = r.last?.last, p.shots[l].chapter == p.shots[i].chapter { r[r.count - 1].append(i) } else { r.append([i]) } }
        return r.filter { $0.contains { model.shows(p.shots[$0]) } }
    }
    @ViewBuilder private func section(_ p: Project, _ g: [Int]) -> some View {
        let c = p.shots[g[0]].chapter, ch = p.chapters.indices.contains(c) ? p.chapters[c] : nil, b = Director.blocks(p), k = b.firstIndex { $0.chapter == c }, v = g.filter { p.shots[$0].film }.count, locked = g.allSatisfy { p.shots[$0].locked }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if ch != nil {
                    TextField("Name of the chapter", text: Binding(get: { model.project.flatMap { $0.chapters.indices.contains(c) ? $0.chapters[c].title : nil } ?? "" }, set: { model.rename(chapter: c, $0) })).textFieldStyle(.plain).font(Ink.serif(19)).fixedSize()
                    Text(ch!.sub).font(.system(size: 12)).foregroundStyle(Ink.dim)
                }
                Text(Project.mix(g.count - v, v) + ", " + String(format: "%.0f s", g.map { p.shots[$0].duration }.reduce(0, +))).font(.system(size: 11)).foregroundStyle(Ink.faint)
                Spacer()
                if ch != nil {
                    HStack(spacing: 0) {
                        Tool("arrow.triangle.2.circlepath", "Other pictures for this chapter; locked shots stay", size: 12) { model.renew(g, nil) }
                        Tool("video.badge.plus", "More videos in this chapter", size: 12) { model.renew(g, .video) }
                        Tool("photo.badge.plus", "More photos in this chapter", size: 12) { model.renew(g, .photo) }
                        Tool(locked ? "lock.fill" : "lock.open", locked ? "Unlock the chapter" : "Lock the chapter", on: locked, size: 12) { model.edit { p in for i in g { p.shots[i].locked = !locked } } }
                        Tool("arrow.up", "Move this chapter up", size: 12) { model.move(chapter: c, by: -1) }.disabled(k == nil || k == 0)
                        Tool("arrow.down", "Move this chapter down", size: 12) { model.move(chapter: c, by: 1) }.disabled(k == nil || k == b.count - 1)
                    }
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: size * 1.5), spacing: 8)], alignment: .leading, spacing: 8) { ForEach(g.filter { model.shows(p.shots[$0]) }, id: \.self) { i in Card(model: model, p: p, i: i, playing: at == i).id(i) } }
        }
    }
}

/// Which shots to look at.
struct OnlyPicker: View {
    @ObservedObject var model: Model
    var body: some View { Picker("", selection: $model.only) { ForEach(Model.Only.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize().help("Show only the photos, the videos or the locked shots of this film") }
}

/// One shot in the storyboard.
struct Card: View {
    @ObservedObject var model: Model
    let p: Project, i: Int, playing: Bool
    @State private var target = false
    @State private var over = false
    @State private var width = 170.0
    var body: some View {
        let s = p.shots[i], c = s.cells[0], on = model.chosen.contains(i)
        ZStack {
            if s.cells.count > 1 { HStack(spacing: 1) { ForEach(s.cells.indices, id: \.self) { k in Thumb(item: s.cells[k].item, at: s.cells[k].item.kind == .video ? s.cells[k].sourceTime(s.duration * 0.4, s.duration) : nil, focus: CGPoint(x: s.cells[k].fx, y: s.cells[k].fy)) } } }
            else { Thumb(item: c.item, at: c.item.kind == .video ? c.sourceTime(s.duration * 0.4, s.duration) : nil, focus: CGPoint(x: c.fx, y: c.to.cy)) }
        }
        .aspectRatio(max(1, p.aspect), contentMode: .fit)
        .background { GeometryReader { g in Color.clear.onAppear { width = g.size.width }.onChange(of: g.size.width) { width = $1 } } }
        .overlay(alignment: .bottom) {
            HStack(spacing: 5) {
                Text("\(i + 1)").foregroundStyle(Ink.amber); Text(String(format: "%.1f s", s.duration)).foregroundStyle(.white.opacity(0.85)); Spacer()
                ForEach(s.signs, id: \.self) { Image(systemName: $0) }; if s.film { Image(systemName: "video.fill") }; if s.transition.kind != .cut { Image(systemName: s.transition.kind.icon) }
            }.font(Ink.edge(9.5)).padding(.horizontal, 7).padding(.vertical, 5).background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
        }
        .overlay(alignment: .topTrailing) { if s.locked, !over { Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(.black).padding(5).background(Ink.amber).clipShape(.rect(cornerRadius: 4)).padding(5) } }
        .clipShape(.rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Ink.amber : target || playing ? .white : .clear, lineWidth: on ? 2.5 : 2) }
        .contentShape(.rect)
        .onTapGesture(count: 2) { model.select(i); model.player.seek(s.start + 0.01); model.player.play() }
        .simultaneousGesture(TapGesture().onEnded { let f = NSEvent.modifierFlags; model.select(i, extend: f.contains(.shift), toggle: f.contains(.command)); if !model.player.playing { model.player.seek(s.start + min(0.5, s.duration * 0.4)) } })
        .draggable(Carry.shot(i)) { Thumb(item: c.item).frame(width: 130, height: 80).clipShape(.rect(cornerRadius: 5)) }
        .dropDestination(for: String.self) { d, q in
            target = false; guard let x = d.first else { return false }
            if let a = Carry.shot(in: x) { model.moveShot(a, to: i); return true }
            // on the picture it takes its place, at the edges it comes before or after
            if let id = Carry.item(in: x), let m = model.item(id) { if q.x < width * 0.2 { model.insert(m, at: i, after: false) } else if q.x > width * 0.8 { model.insert(m, at: i, after: true) } else { model.swap(i, m) }; return true }
            return false
        } isTargeted: { target = $0 }
        .overlay(alignment: .top) {
            if over { HStack(spacing: 2) {
                small("square.grid.3x3", "Replace with…") { model.select(i); model.replacing = i }
                small("arrow.triangle.2.circlepath", "Try the next picture") { model.next(i) }
                if s.film, s.single { small("forward.frame.fill", s.run == nil ? "Jump through the clip on the beat" : "One continuous shot again") { model.leap(i, s.run == nil ? 3 : 1) } }
                Spacer(minLength: 0)
                small(s.locked ? "lock.fill" : "lock.open", s.locked ? "Unlock" : "Lock") { model.edit { $0.shots[i].locked.toggle() } }
            }.padding(4) }
        }
        .overlay(alignment: .trailing) { if over, i < p.shots.count - 1 { small("plus", "Add a picture after this one") { model.add(after: i) }.padding(4) } }
        .onHover { over = $0 }
        .contextMenu {
            Button("Replace With…") { model.select(i); model.replacing = i }; Button("Try the Next Picture") { model.next(i) }; if i < p.shots.count - 1 { Button("Add a Picture After It") { model.add(after: i) } }
            Button("One Beat Shorter") { model.longer(i, beats: -1) }; Button("One Beat Longer") { model.longer(i, beats: 1) }
            Button(s.locked ? "Unlock" : "Lock") { if !model.chosen.contains(i) { model.select(i) }; let v = !s.locked; model.each { $0.locked = v } }
            Divider(); Button("Open in the Film Editor") { model.select(i); model.player.seek(s.start + 0.01); model.mode = .film }; Button("Remove") { if !model.chosen.contains(i) { model.select(i) }; model.removeChosen() }
        }
        .help(s.why)
    }
    private func small(_ icon: String, _ t: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white).frame(width: 24, height: 22).background(.black.opacity(0.68)).clipShape(.rect(cornerRadius: 5)).contentShape(.rect) }.buttonStyle(.plain).help(t).accessibilityLabel(t)
    }
}

/// Films made so far.
struct FilmList: View {
    @ObservedObject var model: Model
    @State private var naming: URL?
    @State private var name = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Your films").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim)
            ForEach(model.films) { f in
                let on = model.filmURL == f.url
                HStack(spacing: 10) {
                    ZStack { if let c = f.cover { Thumb(item: c, at: f.coverAt) } else { Rectangle().fill(Ink.well) } }.frame(width: 84, height: 48).clipShape(.rect(cornerRadius: 4)).overlay { if on { RoundedRectangle(cornerRadius: 4).strokeBorder(Ink.amber, lineWidth: 2) } }
                    VStack(alignment: .leading, spacing: 2) {
                        if naming == f.url { TextField("Name", text: $name).textFieldStyle(.plain).font(Ink.serif(14)).onSubmit { model.rename(f, name); naming = nil }.onExitCommand { naming = nil } }
                        else { Text(f.name).font(Ink.serif(14)).lineLimit(1).foregroundStyle(on ? Ink.amber : Ink.text) }
                        Text("\(clock(f.length)), \(f.shots) shots").font(.system(size: 11)).foregroundStyle(Ink.dim)
                    }
                    Spacer(minLength: 0)
                }.contentShape(.rect)
                .onTapGesture { if naming != f.url { if on { model.mode = .film } else { model.open(f.url) } } }
                .contextMenu { Button("Open") { model.open(f.url) }; Button("Rename…") { name = f.name; naming = f.url }; Button("Duplicate") { model.duplicate(f) }; Divider(); Button("Move to Trash") { model.discard(f) } }
                .help("Click to open, right-click to rename, copy or delete")
            }
        }
    }
}

/// All keys on one page.
struct Shortcuts: View {
    let close: () -> Void
    static let list: [(String, [(String, String)])] = [
        ("Play", [("Space", "Play, pause"), ("J  K  L", "Back, stop, forward; again for faster"), ("←  →", "One frame, with ⇧ ten"), ("↑  ↓", "Previous, next cut"), ("Home  End", "Start, end"), ("/", "Repeat the shot"), ("F", "Only the picture")]),
        ("Change", [("R  ⇧R", "Next, previous picture for this shot"), ("⌘B", "Split at the playhead"), ("⌫", "Remove"), ("E", "Replace from all material"), ("[  ]", "One beat shorter, longer"), ("T", "Add a title"), ("⌘L", "Lock"), ("⌘Z  ⇧⌘Z", "Undo, redo")]),
        ("On the timeline", [("Drag a cut", "Snaps to the beat, ⌥ to be free"), ("⇧ drag a cut", "The neighbour gets longer, no new picture"), ("⌥ drag a video", "Use another part of it"), ("Drag a shot", "Move it, ⌥ to swap two"), ("⇧ or ⌘ click", "Choose several"), ("Pinch, ⌘ + −", "Zoom, ⇧Z for the whole film"), ("S", "Skimming on, off")]),
        ("Show", [("P", "Pictures"), ("G", "Composition lines"), ("⌘1  ⌘2  ⌘3", "Material, storyboard, film"), ("⌘4", "Library: folders, files, storage"), ("Esc", "Choose nothing"), ("?", "This page")]),
    ]
    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 20) {
                HStack { Text("Keys and gestures").font(Ink.serif(22)); Spacer(); Tool("xmark", "Close", close) }
                HStack(alignment: .top, spacing: 44) { ForEach([0, 2], id: \.self) { c in VStack(alignment: .leading, spacing: 22) { ForEach(Self.list[c...c + 1], id: \.0) { g in
                    VStack(alignment: .leading, spacing: 7) { Text(g.0).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.amber); ForEach(g.1, id: \.0) { k in HStack(alignment: .firstTextBaseline) { Text(k.0).font(.system(size: 12, weight: .medium)).frame(width: 118, alignment: .leading); Text(k.1).font(.system(size: 12)).foregroundStyle(Ink.dim) } } }
                } } } }
            }.padding(28).background(Ink.panel).clipShape(.rect(cornerRadius: 12)).fixedSize()
        }
    }
}
