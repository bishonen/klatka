import KlatkaCore
import SwiftUI

/// The whole film at a glance, chapter by chapter: reorder, remove, lock, rename.
struct Board: View {
    @ObservedObject var model: Model
    @State private var size = 172.0
    @State private var over: Int?
    var body: some View {
        if let p = model.project {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ScrollViewReader { sc in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 26) {
                                ForEach(groups(p), id: \.first) { g in section(p, g) }
                            }.padding(22)
                        }.onAppear { if let i = model.selected { sc.scrollTo(i, anchor: .center) } }
                    }
                    HStack(spacing: 10) {
                        Text("Drag shots to reorder them. The rhythm stays, only the pictures move. Double-click to open one in the film.").foregroundStyle(Ink.faint)
                        Spacer(); Image(systemName: "photo").font(.system(size: 9)).foregroundStyle(Ink.dim); Slider(value: $size, in: 110...300).frame(width: 130).controlSize(.mini); Image(systemName: "photo").font(.system(size: 14)).foregroundStyle(Ink.dim)
                    }.font(.system(size: 11)).padding(.horizontal, 16).frame(height: 34).background(Ink.panel)
                }
                Rule(); Inspector(model: model).frame(width: 322).background(Ink.panel)
            }
        }
    }
    /// Neighbouring shots of the same chapter.
    private func groups(_ p: Project) -> [[Int]] {
        var r: [[Int]] = []
        for i in p.shots.indices { if let l = r.last?.last, p.shots[l].chapter == p.shots[i].chapter { r[r.count - 1].append(i) } else { r.append([i]) } }
        return r
    }
    @ViewBuilder private func section(_ p: Project, _ g: [Int]) -> some View {
        let c = p.shots[g[0]].chapter, ch = p.chapters.indices.contains(c) ? p.chapters[c] : nil
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if ch != nil {
                    TextField("Name of the chapter", text: Binding(get: { model.project.flatMap { $0.chapters.indices.contains(c) ? $0.chapters[c].title : nil } ?? "" }, set: { model.rename(chapter: c, $0) })).textFieldStyle(.plain).font(Ink.serif(19)).fixedSize()
                    Text(ch!.sub).font(.system(size: 12)).foregroundStyle(Ink.dim)
                }
                Spacer(); Text("\(g.count) shots, " + String(format: "%.0f s", g.map { p.shots[$0].duration }.reduce(0, +))).font(.system(size: 11)).foregroundStyle(Ink.faint)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: size, maximum: size * 1.5), spacing: 8)], alignment: .leading, spacing: 8) { ForEach(g, id: \.self) { i in card(p, i) } }
        }
    }
    private func card(_ p: Project, _ i: Int) -> some View {
        let s = p.shots[i], c = s.cells[0], on = model.chosen.contains(i)
        return ZStack {
            if s.cells.count > 1 { HStack(spacing: 1) { ForEach(s.cells.indices, id: \.self) { k in Thumb(item: s.cells[k].item, at: s.cells[k].item.kind == .video ? s.cells[k].sourceTime(s.duration * 0.4, s.duration) : nil, focus: CGPoint(x: s.cells[k].fx, y: s.cells[k].fy)) } } }
            else { Thumb(item: c.item, at: c.item.kind == .video ? c.sourceTime(s.duration * 0.4, s.duration) : nil, focus: CGPoint(x: c.fx, y: c.to.cy)) }
        }
        .aspectRatio(max(1, p.aspect), contentMode: .fit)
        .overlay(alignment: .bottom) {
            HStack(spacing: 5) {
                Text("\(i + 1)").foregroundStyle(Ink.amber); Text(String(format: "%.1f s", s.duration)).foregroundStyle(.white.opacity(0.85)); Spacer()
                ForEach(s.signs, id: \.self) { Image(systemName: $0) }; if s.transition.kind != .cut { Image(systemName: s.transition.kind.icon) }
            }.font(Ink.edge(9.5)).padding(.horizontal, 7).padding(.vertical, 5).background(LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .top, endPoint: .bottom))
        }
        .overlay(alignment: .topTrailing) { if s.locked { Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(.black).padding(5).background(Ink.amber).clipShape(.rect(cornerRadius: 4)).padding(5) } }
        .clipShape(.rect(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(on ? Ink.amber : over == i ? .white : .clear, lineWidth: on ? 2.5 : 2) }
        .contentShape(.rect).id(i)
        .onTapGesture(count: 2) { model.select(i); model.player.seek(s.start + 0.01); model.mode = .film }
        .simultaneousGesture(TapGesture().onEnded { let f = NSEvent.modifierFlags; model.select(i, extend: f.contains(.shift), toggle: f.contains(.command)) })
        .draggable(Carry.shot(i)) { Thumb(item: c.item).frame(width: 130, height: 80).clipShape(.rect(cornerRadius: 5)) }
        .dropDestination(for: String.self) { d, _ in
            over = nil; guard let x = d.first else { return false }
            if let a = Carry.shot(in: x) { model.moveShot(a, to: i); return true }
            if let id = Carry.item(in: x), let m = model.item(id) { model.swap(i, m); return true }
            return false
        } isTargeted: { t in if t { over = i } else if over == i { over = nil } }
        .contextMenu {
            Button("Try the Next Picture") { model.next(i) }; Button(s.locked ? "Unlock" : "Lock") { if !model.chosen.contains(i) { model.select(i) }; let v = !s.locked; model.each { $0.locked = v } }
            Divider(); Button("Remove") { if !model.chosen.contains(i) { model.select(i) }; model.removeChosen() }
        }
        .help(s.why)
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
        ("Change", [("R  ⇧R", "Next, previous picture for this shot"), ("⌘B", "Split at the playhead"), ("⌫", "Remove"), ("T", "Add a title"), ("⌘L", "Lock"), ("⌘Z  ⇧⌘Z", "Undo, redo")]),
        ("On the timeline", [("Drag a cut", "Snaps to the beat, ⌥ to be free"), ("⌥ drag a video", "Use another part of it"), ("Drag a shot", "Move it, ⌥ to swap two"), ("⇧ or ⌘ click", "Choose several"), ("Pinch, ⌘ + −", "Zoom, ⇧Z for the whole film"), ("S", "Skimming on, off")]),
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
