import KlatkaCore
import SwiftUI

@main struct KlatkaApp: App {
    @StateObject private var model = Model()
    @NSApplicationDelegateAdaptor private var delegate: Delegate
    var body: some Scene {
        Window("Klatka", id: "main") {
            Root(model: model).frame(minWidth: 1180, minHeight: 720).preferredColorScheme(.dark)
        }
        .defaultSize(width: 1560, height: 960)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .appSettings) { Button("Photos and NAS…") { model.player.pause(); model.settling = true }.keyboardShortcut(",").disabled(model.settling) }
            CommandGroup(replacing: .newItem) {
                Button("New Film") { model.player.pause(); model.mode = .material }.keyboardShortcut("n")
                Button("Open…") { model.openPanel() }.keyboardShortcut("o")
                Menu("Your Films") { ForEach(model.films) { f in Button(f.name) { model.open(f.url) } } }
                Button("Save a Copy…") { model.save() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(model.project == nil)
                Divider()
                Button("Music…") { model.browse = model.mode != .material && model.project?.material != nil ? .film : .next }.keyboardShortcut("m", modifiers: [.command, .shift])
                Button("Export…") { model.player.pause(); model.browse = nil; model.choosingExport = true }.keyboardShortcut("e").disabled(model.project == nil)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.undoLast() }.keyboardShortcut("z")
                Button("Redo") { model.redoLast() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .sidebar) {
                Button("Material") { model.mode = .material }.keyboardShortcut("1")
                Button("Storyboard") { model.mode = .board }.keyboardShortcut("2").disabled(model.project == nil)
                Button("Film") { model.mode = .film }.keyboardShortcut("3").disabled(model.project == nil)
                Button("Library") { model.player.pause(); model.exploring = model.exploring == nil ? .files : nil }.keyboardShortcut("4").disabled(model.settling)
                Divider()
                Button("Zoom In") { model.zoom = min(260, model.zoom * 1.4) }.keyboardShortcut("+")
                Button("Zoom Out") { model.zoom = max(4, model.zoom / 1.4) }.keyboardShortcut("-")
                Button("Whole Film") { model.fit() }
                Divider()
            }
            CommandMenu("Film") {
                Button("Another Version") { model.another() }.keyboardShortcut("r").disabled(model.project == nil)
                Divider()
                Button("Split at Playhead") { model.split(at: model.player.now) }.keyboardShortcut("b").disabled(model.project == nil)
                Button("Replace With…") { model.replacing = model.selected }.disabled(model.selected == nil)
                Button("Try the Next Picture") { if let i = model.selected { model.next(i) } }.disabled(model.selected == nil)
                Button("Lock or Unlock") { if let i = model.selected, let v = model.project?.shots[i].locked { model.each { $0.locked = !v } } }.keyboardShortcut("l").disabled(model.selected == nil)
                Button("Add a Title") { model.addTitle(at: model.player.now) }.disabled(model.project == nil)
                Button("Choose All Shots") { model.selectAll() }.keyboardShortcut("a", modifiers: [.command, .shift]).disabled(model.project == nil)
            }
            CommandGroup(replacing: .help) { Button("Keys and Gestures") { model.help = true }.keyboardShortcut("/", modifiers: [.command, .shift]) }
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) { NSApp.setActivationPolicy(.regular); NSApp.activate() }
    func applicationWillTerminate(_ n: Notification) { Model.current?.saveNow() }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

struct Root: View {
    @ObservedObject var model: Model
    var body: some View {
        ZStack {
            Ink.base.ignoresSafeArea()
            if model.mode == .material || model.project == nil { MaterialView(model: model) } else if model.mode == .board { Board(model: model) } else { FilmEditor(model: model) }
            if let b = model.busy { Working(text: b.0, value: b.1, cancel: model.seeing ? { model.thatsEnough() } : nil, label: "Cut with what you have so far") }
            if let x = model.exporting { Working(text: x < 0.25 ? "Getting the originals" : "Rendering your film", value: x, cancel: model.cancelExport) }
        }
        .overlay { if model.choosingExport, let p = model.project { ExportView(model: model, film: p) } }
        .overlay { if let i = model.replacing { AllMaterial(model: model, i: i) } }
        .overlay { if model.help { Shortcuts { model.help = false } } }
        .overlay { if model.exploring != nil { Explorer(model: model) } }
        .overlay { if model.settling { SetupView(model: model) } }
        .overlay { if model.browse != nil { MusicBrowser(model: model, listener: model.listener) } }
        .foregroundStyle(Ink.text).tint(Ink.amber)
        .navigationTitle(model.filmURL?.deletingPathExtension().lastPathComponent ?? "Klatka")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("", selection: $model.mode) { Text("Material").tag(Model.Mode.material); Text("Storyboard").tag(Model.Mode.board); Text("Film").tag(Model.Mode.film) }
                    .pickerStyle(.segmented).frame(width: 290).disabled(model.project == nil)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { model.player.pause(); model.exploring = .files } label: { Label("Library", systemImage: "tray.full") }.help("Library: folders, files, films and storage (⌘4)").disabled(model.settling)
                if model.project != nil {
                    Button { model.help = true } label: { Label("Keys and gestures", systemImage: "keyboard") }.help("Keys and gestures (?)")
                    Button { model.another() } label: { Label("Another version", systemImage: "dice") }.help("Cut the same material again, differently. Locked shots stay.")
                    Button { model.player.pause(); model.choosingExport = true } label: { Label("Export", systemImage: "square.and.arrow.up") }.help("Export (⌘E)")
                }
            }
        }
        .alert("That didn't work", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("OK") {} } message: { Text(model.error ?? "") }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.cameBack() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in Keys.shared.install(model) }
        .onAppear { Snapshot.arm(model); Snapshot.exercise(model) }
    }
}

/// Transport keys, unless someone is typing.
@MainActor final class Keys {
    static let shared = Keys()
    private var on = false
    func install(_ m: Model) {
        if on { return }; on = true
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak m] e in
            guard let m else { return e }
            return Self.handle(e, m)
        }
    }
    /// Nil when the key has done something.
    static func handle(_ e: NSEvent, _ m: Model) -> NSEvent? {
        if m.settling { return e }
        if m.exploring != nil { if e.keyCode == 53 { m.exploring = nil; return nil }; return e }
        if m.choosingExport { if e.keyCode == 53 { m.choosingExport = false; return nil }; return e }
        if m.browse != nil {
            if e.keyCode == 53 { m.browse = nil; return nil }
            if e.keyCode == 49, !(NSApp.keyWindow?.firstResponder is NSTextView), let u = m.listener.url { m.listener.toggle(u); return nil }
            return e
        }
        if m.replacing != nil { if e.keyCode == 53 { m.replacing = nil; return nil }; return e }
        guard m.mode != .material, let p = m.project, !(NSApp.keyWindow?.firstResponder is NSTextView), e.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return e }
        let t = m.player.now, big = e.modifierFlags.contains(.shift)
        @MainActor func cut(_ s: Shot?) { guard let s else { return }; m.player.seek(s.start + 0.001); if m.titleID == nil { m.selected = p.shotIndex(at: s.start + 0.01) } }
        switch e.keyCode {
        case 49: m.player.toggle()
        case 123: m.player.step(big ? -10 : -1)
        case 124: m.player.step(big ? 10 : 1)
        case 126: cut(p.shots.last { $0.start < t - 0.15 } ?? p.shots.first)
        case 125: cut(p.shots.first { $0.start > t + 0.05 })
        case 115: m.player.seek(0)
        case 119: m.player.seek(p.duration - 0.05)
        case 53: if m.help { m.help = false } else if m.theatre { m.theatre = false } else { m.selected = nil; m.titleID = nil }
        case 51, 117: if let id = m.titleID { m.removeTitle(id) } else if !m.chosen.isEmpty { m.removeChosen() } else { return e }
        default:
            switch e.charactersIgnoringModifiers ?? "" {
            case "j": m.player.run(-1)
            case "k": m.player.pause()
            case "l": m.player.run(1)
            case "r": if let i = m.selected { m.next(i) }
            case "R": if let i = m.selected { m.next(i, back: true) }
            case "t": m.addTitle(at: t)
            case "s": m.skimming.toggle(); m.player.skim = nil
            case "g": m.guides.toggle()
            case "p": m.library.toggle()
            case "f": if m.mode == .board { m.mode = .film; m.theatre = true } else { m.theatre.toggle() }
            case "e": if let i = m.selected, p.shots[i].layout != .letters { m.replacing = i }
            case "[": if let i = m.selected { m.longer(i, beats: -1) }
            case "]": if let i = m.selected { m.longer(i, beats: 1) }
            case "/": m.toggleLoop()
            case "Z": m.fit()
            case "?": m.help.toggle()
            default: return e
            }
        }
        return nil
    }
}

struct Working: View {
    let text: String, value: Double
    var cancel: (() -> Void)? = nil
    var label = "Cancel"
    var body: some View {
        ZStack {
            Color.black.opacity(0.62).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                Text(text).font(Ink.serif(20)).lineLimit(2)
                GeometryReader { g in ZStack(alignment: .leading) { Rectangle().fill(Ink.line); Rectangle().fill(Ink.amber).frame(width: g.size.width * value) } }.frame(height: 3)
                if let cancel { Button(label, action: cancel) }
            }
            .padding(26).frame(width: 440).background(Ink.panel).clipShape(.rect(cornerRadius: 10))
        }
    }
}

// MARK: - Material

struct MaterialView: View {
    @ObservedObject var model: Model
    var body: some View {
        HStack(spacing: 0) {
            Sources(model: model).frame(width: 270).background(Ink.panel)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Ink.dim)
                    TextField("Describe what you're looking for, e.g. “child on a scooter” or “sunset by the sea”", text: $model.query).textFieldStyle(.plain).font(.system(size: 14))
                    Text("\(model.shown.count.formatted())").font(Ink.edge(11)).foregroundStyle(Ink.amber)
                }.padding(.horizontal, 16).frame(height: 44).background(Ink.panel.opacity(0.5))
                Grid(model: model).dropDestination(for: URL.self) { l, _ in guard let u = l.first(where: \.hasDirectoryPath) else { return false }; model.useOnce(u); return true }
                HStack(spacing: 12) {
                    Text(model.indexing ?? model.status)
                    if model.indexing == nil { Button("Look for new files") { model.lookForNew() }.buttonStyle(.plain).foregroundStyle(Ink.amber) } else { ProgressView().controlSize(.mini) }
                    if let s = model.seeingNow { Text("Looking at \(s.0.formatted()) of \(s.1.formatted())").monospacedDigit(); Button("Stop") { model.stopSeeing() }.buttonStyle(.plain).foregroundStyle(Ink.amber) }
                    Spacer()
                    if !model.must.isEmpty || !model.never.isEmpty { Text("\(model.must.count) pinned, \(model.never.count) kept out").monospacedDigit(); Button("Clear") { model.must = []; model.never = [] }.buttonStyle(.plain).foregroundStyle(Ink.amber) }
                    Text("Click to make sure a picture is used, ⌥-click to keep it out. Right-click for more") }.font(.system(size: 11)).foregroundStyle(Ink.dim).padding(.horizontal, 16).frame(height: 28)
            }
            BriefPanel(model: model).frame(width: 300).background(Ink.panel)
        }
    }
}

struct Sources: View {
    @ObservedObject var model: Model
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PlaceMenu(model: model)
                CardNotes(model: model)
                if !model.films.isEmpty { FilmList(model: model) }
                VStack(alignment: .leading, spacing: 8) {
                    Text("When").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim)
                    HStack { DatePicker("", selection: $model.from, displayedComponents: .date).labelsHidden(); Text("to").foregroundStyle(Ink.dim); DatePicker("", selection: $model.to, displayedComponents: .date).labelsHidden() }
                        .environment(\.timeZone, TimeZone(identifier: "UTC")!)
                    DayPicker(model: model)
                    HStack(spacing: 14) { Toggle("Photos", isOn: $model.photos); Toggle("Videos", isOn: $model.videos); if !model.chats.isEmpty { Toggle("WhatsApp", isOn: $model.fromChats) } }.toggleStyle(.checkbox).font(.system(size: 12))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Found in your library").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim)
                    if model.suggestions.isEmpty { Text(model.seeingNow != nil || model.indexing != nil || model.everything.contains { model.analyses[$0.id] != nil } ? "Sorting pictures into occasions…" : "Occasions appear once the pictures have been looked at.").font(.system(size: 12)).foregroundStyle(Ink.faint) }
                    ForEach(model.suggestions) { s in
                        Button { model.use(s) } label: {
                            HStack(spacing: 10) {
                                Thumb(item: s.cover).frame(width: 72, height: 48).clipShape(.rect(cornerRadius: 3))
                                VStack(alignment: .leading, spacing: 2) { Text(s.title).font(Ink.serif(14)).lineLimit(1); Text(s.sub).font(.system(size: 11)).foregroundStyle(Ink.dim).lineLimit(1) }
                                Spacer(minLength: 0)
                            }.contentShape(.rect)
                        }.buttonStyle(.plain)
                    }
                }
                if model.albums.count > 1 { VStack(alignment: .leading, spacing: 6) {
                    HStack { Text("Folders").font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim); Spacer(); if !model.folders.isEmpty { Button("All") { model.folders = [] }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(Ink.amber) } }
                    ForEach(model.albums, id: \.name) { a in
                        let on = model.folders.contains(a.name)
                        Button { if on { model.folders.remove(a.name) } else { model.folders.insert(a.name) } } label: {
                            HStack { Image(systemName: on ? "checkmark.square.fill" : "square").foregroundStyle(on ? Ink.amber : Ink.faint); Text(a.name.isEmpty ? "Not in a folder" : a.name).lineLimit(1); Spacer(); Text(a.count.formatted()).foregroundStyle(Ink.faint) }.font(.system(size: 12)).contentShape(.rect)
                        }.buttonStyle(.plain)
                    }
                } }
            }.padding(16)
        }
    }
}

struct Grid: View {
    @ObservedObject var model: Model
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132, maximum: 200), spacing: 3)], spacing: 3) {
                ForEach(model.shown) { m in
                    let use = model.must.contains(m.id), no = model.never.contains(m.id)
                    SkimThumb(item: m).aspectRatio(1.5, contentMode: .fit)
                        .overlay(alignment: .bottomTrailing) { if m.kind == .video { Text(clock(m.duration)).font(Ink.edge(10)).padding(.horizontal, 5).padding(.vertical, 2).background(.black.opacity(0.6)).padding(4) } }
                        .overlay { if use { Rectangle().strokeBorder(Ink.amber, lineWidth: 3) } }
                        .overlay(alignment: .topLeading) { if use { Image(systemName: "pin.fill").font(.system(size: 11)).foregroundStyle(.black).padding(5).background(Ink.amber) } }
                        .opacity(no ? 0.22 : 1)
                        .contentShape(.rect)
                        .onTapGesture {
                            if NSEvent.modifierFlags.contains(.option) { model.must.remove(m.id); if no { model.never.remove(m.id) } else { model.never.insert(m.id) } }
                            else { model.never.remove(m.id); if use { model.must.remove(m.id) } else { model.must.insert(m.id) } }
                        }
                        .contextMenu {
                            let d = (m.date / Model.day).rounded(.down) * Model.day
                            Button("Only This Day") { model.only(d) }
                            Button("From This Day On") { model.from = Date(timeIntervalSince1970: d) }
                            Button("Up to This Day") { model.to = Date(timeIntervalSince1970: d) }
                            Button("All Days") { model.everyDay() }
                            Divider()
                            Button("Keep This Day Out of the Film") { let l = Set(model.everything.filter { $0.date >= d && $0.date < d + Model.day }.map(\.id)); model.must.subtract(l); model.never.formUnion(l) }
                            Button("Keep Out Everything Before This") { let l = Set(model.everything.filter { $0.date < m.date }.map(\.id)); model.must.subtract(l); model.never.formUnion(l) }
                            Divider()
                            Button("Never Use in Any Film") { model.keepOut([m], true) }
                        }
                        .help(m.path + "\n" + Date(timeIntervalSince1970: m.date).formatted(Date.FormatStyle(date: .long, time: .shortened, timeZone: TimeZone(identifier: "UTC")!)))
                }
            }.padding(3)
        }
    }
}

func clock(_ t: Double) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }

struct BriefPanel: View {
    @ObservedObject var model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Title of the film", text: $model.brief.title).textFieldStyle(.plain).font(Ink.serif(24))
                        TextField("Line below it (optional)", text: $model.brief.subtitle).textFieldStyle(.plain).font(.system(size: 13)).foregroundStyle(Ink.dim)
                        Rectangle().fill(Ink.line).frame(height: 1)
                    }
                    Row("Music") { SongCard(model: model, listener: model.listener) }
                    Row("Length") {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("The whole song", isOn: $model.wholeSong).toggleStyle(.checkbox)
                            if !model.wholeSong { HStack { Slider(value: $model.seconds, in: 20...240, step: 5); Text(clock(model.seconds)).font(Ink.edge(12)).foregroundStyle(Ink.amber).frame(width: 40) } }
                            Toggle("Skip the quiet start of the song", isOn: $model.brief.late).toggleStyle(.checkbox).help("Begins shortly before the song opens up. Silence at the start is always left out.")
                        }
                    }
                    Row("Photos and videos") { VStack(spacing: 2) { Slider(value: $model.brief.video, in: 0...1); HStack { Text("Mostly photos"); Spacer(); Text("Mostly videos") }.font(.system(size: 10)).foregroundStyle(Ink.faint) } }.help("Long videos are used more than once, each time another part. Some jump ahead on the beat.")
                    Row("Pace") { VStack(spacing: 2) { Slider(value: $model.brief.pace, in: 0...1); HStack { Text("Calm"); Spacer(); Text("Follows the music"); Spacer(); Text("Hectic") }.font(.system(size: 10)).foregroundStyle(Ink.faint) } }
                    Row("Effects") { VStack(spacing: 2) { Slider(value: $model.brief.flair, in: 0...1); HStack { Text("Restrained"); Spacer(); Text("Spectacular") }.font(.system(size: 10)).foregroundStyle(Ink.faint) } }.help("How often panels, prints on a table, gallery flights, maps, cut-outs and time tricks appear")
                    Row("Opening") { Picker("", selection: $model.brief.opening) { ForEach(Opening.allCases) { Text($0.title).tag($0) } }.labelsHidden() }
                    Row("Ending") { EndingPicker(brief: $model.brief).labelsHidden() }
                    Row("Lettering") { DesignPicker(now: model.brief.design) { model.brief.design = $0 } }
                    Row("Shape") { Picker("", selection: $model.format) { ForEach(["16:9", "9:16", "1:1", "4:5"], id: \.self) { Text($0) } }.pickerStyle(.segmented).labelsHidden() }
                    Row(["9:16", "4:5"].contains(model.format) ? "Wide pictures" : "Upright pictures") { Picker("", selection: $model.brief.upright) { ForEach(Upright.allCases) { Text($0.title).tag($0) } }.labelsHidden() }.help("In different ways: whole on their own blurred light, side by side, or filling the frame if nobody is cut off")
                    Row("Film stock") { Picker("", selection: $model.brief.look) { ForEach(GradeLook.presets) { Text($0.name).tag($0.name) } }.labelsHidden() }
                    Row("Titles in") { Picker("", selection: $model.brief.language) { ForEach(FilmLanguage.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden() }
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Name chapters after places and occasions", isOn: $model.brief.chapterTitles).toggleStyle(.checkbox)
                        Toggle("Let laughter and voices through the music", isOn: $model.brief.originalSound).toggleStyle(.checkbox)
                        Toggle("Close with the time in numbers", isOn: $model.brief.numbers).toggleStyle(.checkbox)
                        Toggle("Quiet sound effects", isOn: Binding(get: { model.brief.effects > 0 }, set: { model.brief.effects = $0 ? 0.5 : 0 })).toggleStyle(.checkbox)
                    }.font(.system(size: 12))
                }.padding(18)
            }
            VStack(spacing: 8) {
                Button { model.make() } label: { Text("Make the film").font(.system(size: 15, weight: .semibold)).foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 42).background(Ink.amber).clipShape(.rect(cornerRadius: 7)) }.buttonStyle(.plain).keyboardShortcut(.return, modifiers: .command)
                Button { model.make(surprise: true) } label: { Text("Surprise me").font(.system(size: 13)).frame(maxWidth: .infinity).frame(height: 32).overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(Ink.line) }.contentShape(.rect) }.buttonStyle(.plain).disabled(model.suggestions.isEmpty)
            }.padding(18)
        }
    }
}

struct EndingPicker: View {
    @Binding var brief: Brief
    var body: some View {
        Picker("Ending", selection: Binding(get: { brief.wall ? brief.ending : .simple }, set: { brief.ending = $0; brief.wall = $0 != .simple })) { ForEach(Ending.allCases) { Text($0.title).tag($0) } }
    }
}

struct Row<C: View>: View {
    let title: String; let content: C
    init(_ t: String, @ViewBuilder _ c: () -> C) { title = t; content = c() }
    var body: some View { VStack(alignment: .leading, spacing: 6) { Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Ink.dim); content.font(.system(size: 12.5)) } }
}
