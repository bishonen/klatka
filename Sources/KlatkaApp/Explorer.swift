import KlatkaCore
import SwiftUI

/// What is in the library, what uses what, and what it takes up on this Mac.
@MainActor final class Shelf: ObservableObject {
    @Published var report: Storage.Report?
    @Published var uses: [Usage] = []
    /// Films a picture is in, with the first moment it appears.
    @Published var by: [String: [(Usage, Double)]] = [:]
    @Published var rows: [MediaItem] = []
    @Published var version = 0
    @Published var tree: [Branch] = []
    @Published var numbers: [String: (media: Int, analysed: Int)] = [:]
    struct Branch: Identifiable, Sendable { let id: String, name: String, depth: Int, count: Int, more: Bool }

    enum Only: String, CaseIterable, Sendable { case all = "All", photos = "Photos", videos = "Videos", films = "In films", copies = "Copies on this Mac", unseen = "Not looked at yet", out = "Kept out of films", papers = "Documents and screenshots", chats = "WhatsApp" }

    func load(_ places: [Place]) {
        Task {
            let (r, u, n) = await Task.detached(priority: .userInitiated) { () -> (Storage.Report, [Usage], [String: (media: Int, analysed: Int)]) in
                let l = ((try? FileManager.default.contentsOfDirectory(at: Model.filmFolder, includingPropertiesForKeys: nil)) ?? []).filter { ["klatka", "kadr"].contains($0.pathExtension) }
                var n: [String: (media: Int, analysed: Int)] = [:]
                for p in places where FileManager.default.fileExists(atPath: p.file.path) { n[p.catalogue] = (try? Catalog(p.file))?.count() }
                return (Storage.scan(), l.compactMap { Usage($0, places: places) }.sorted { $0.changed > $1.changed }, n)
            }.value
            report = r; uses = u; numbers = n; version += 1
            var b: [String: [(Usage, Double)]] = [:]; for f in u { for (i, t) in f.pictures { b[i, default: []].append((f, t)) } }; by = b
        }
    }
    func grow(_ all: [MediaItem]) {
        Task { tree = await Task.detached(priority: .userInitiated) {
            var n: [String: Int] = [:]
            for m in all { var f = m.folder; while !f.isEmpty, f != "/" { n[f, default: 0] += 1; f = (f as NSString).deletingLastPathComponent } }
            let parents = Set(n.keys.map { ($0 as NSString).deletingLastPathComponent })
            return n.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map { Branch(id: $0.key, name: ($0.key as NSString).lastPathComponent, depth: $0.key.split(separator: "/").count - 1, count: $0.value, more: parents.contains($0.key)) }
        }.value }
    }

    private var sorting: Task<Void, Never>?
    struct Ask: Sendable { var words = "", folder: String?, only = Only.all, order = FileTable.Order(), film: Set<String>? }
    func find(_ a: Ask, in all: [MediaItem], seen: Set<String>, out: Set<String>, papers: Set<String>, chats: Set<String>) {
        sorting?.cancel()
        let used = by.mapValues(\.count), r = report
        sorting = Task {
            let l = await Task.detached(priority: .userInitiated) { () -> [MediaItem] in
                let w = a.words.trimmingCharacters(in: .whitespaces)
                var l = all.filter { m in
                    if let f = a.folder, m.folder != f, !m.folder.hasPrefix(f + "/") { return false }
                    if let s = a.film, !s.contains(m.id) { return false }
                    switch a.only {
                    case .all: break
                    case .photos: if m.kind != .photo { return false }
                    case .videos: if m.kind != .video { return false }
                    case .films: if used[m.id] == nil { return false }
                    case .copies: if (r?.bytes(m.id) ?? 0) == 0 { return false }
                    case .unseen: if seen.contains(m.id) { return false }
                    case .out: if !out.contains(m.id) { return false }
                    case .papers: if !papers.contains(m.id) { return false }
                    case .chats: if !chats.contains(m.id) { return false }
                    }
                    return w.isEmpty || m.path.localizedCaseInsensitiveContains(w)
                }
                func sort<T: Comparable>(_ k: (MediaItem) -> T) { let v = l.map { ($0, k($0)) }; l = v.sorted { a.order.up ? ($0.1, $0.0.date) < ($1.1, $1.0.date) : ($0.1, $0.0.date) > ($1.1, $1.0.date) }.map(\.0) }
                switch a.order.by {
                case .name: sort { $0.name.lowercased() }
                case .date: sort { $0.date }
                case .kind: sort { $0.kind == .photo ? -1 : $0.duration }
                case .size: sort { $0.width * $0.height }
                case .seen: sort { seen.contains($0.id) ? 1 : 0 }
                case .films: sort { used[$0.id] ?? 0 }
                case .space: sort { r?.bytes($0.id) ?? 0 }
                }
                return l
            }.value
            if !Task.isCancelled { rows = l; version += 1 }
        }
    }
}

func size(_ n: Int) -> String { n == 0 ? "–" : n.formatted(.byteCount(style: .file)) }
private let utc = TimeZone(identifier: "UTC")!
private func when(_ t: Double) -> String { Date(timeIntervalSince1970: t).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: utc)) }

struct Explorer: View {
    @ObservedObject var model: Model
    @StateObject private var shelf = Shelf()
    @State private var ask = Shelf.Ask()
    @State private var chosen: Set<String> = []
    @State private var film: Usage?
    @State private var sure: Sure?
    /// Something that is deleted only after a second click.
    struct Sure: Identifiable { let id = UUID(); let title: String, text: String, button: String; let act: () -> Void }

    var body: some View {
        library
            .onAppear { shelf.load(model.places); shelf.grow(model.everything); find() }
            .onChange(of: model.everything.count) { shelf.grow(model.everything); find() }
            .onChange(of: model.places) { shelf.load(model.places) }
            .onChange(of: model.here?.catalogue) { ask = .init(); film = nil; chosen = [] }
            .onChange(of: marks) { find() }
            .onChange(of: shelf.version) { if chosen.isEmpty, let k = Snapshot.value("--pick").flatMap(Int.init), shelf.rows.indices.contains(k) { chosen = [shelf.rows[k].id] } }
    }
    /// Whatever the list depends on.
    private var marks: [AnyHashable] { [model.out, shelf.uses.count, shelf.report != nil, model.seeingNow == nil, ask.words, ask.folder, ask.only, ask.order.by, ask.order.up, ask.film] }
    private var header: some View {
                HStack(spacing: 14) {
                    Text("Library").font(Ink.serif(22)); Spacer()
                    Picker("", selection: Binding(get: { model.exploring ?? .files }, set: { model.exploring = $0 })) { ForEach(Model.Page.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().frame(width: 420)
                    Tool("xmark", "Close (Esc)") { model.exploring = nil }.keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 14)
    }
    private var footer: some View {
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill").font(.system(size: 10)); Text("Klatka only reads your photo folders. What you delete here are its own files on this Mac.")
                    Spacer(); if shelf.report == nil { ProgressView().controlSize(.mini); Text("Counting") }
                }.font(.system(size: 11.5)).foregroundStyle(Ink.dim).padding(.horizontal, 22).frame(height: 36)
    }
    private var library: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture { model.exploring = nil }
            VStack(spacing: 0) {
                header
                Rectangle().fill(Ink.line).frame(height: 1)
                switch model.exploring ?? .files {
                case .folders: FolderPage(model: model, shelf: shelf, sure: $sure)
                case .files: files
                case .films: FilmPage(model: model, shelf: shelf, sure: $sure) { u in film = u; ask = .init(film: Set(u.pictures.keys)); chosen = []; model.exploring = .files }
                case .storage: StoragePage(model: model, shelf: shelf, sure: $sure)
                }
                Rectangle().fill(Ink.line).frame(height: 1)
                footer
            }
            .frame(maxWidth: 1320, maxHeight: 900).background(Ink.panel).clipShape(.rect(cornerRadius: 12)).padding(28)
        }
        .alert(sure?.title ?? "", isPresented: Binding(get: { sure != nil }, set: { if !$0 { sure = nil } }), presenting: sure) { s in
            Button(s.button, role: .destructive) { s.act(); shelf.load(model.places) }; Button("Cancel", role: .cancel) {}
        } message: { Text($0.text) }
    }
    private func find() {
        let papers = Set(model.analyses.lazy.filter { $0.value.0.look.utility }.map(\.key))
        shelf.find(ask, in: model.everything, seen: Set(model.analyses.keys), out: model.out, papers: papers, chats: model.chats)
    }

    // MARK: Files

    private var files: some View {
        HStack(spacing: 0) {
            Tree(model: model, shelf: shelf, folder: $ask.folder).frame(width: 236)
            Rectangle().fill(Ink.line).frame(width: 1)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    HStack(spacing: 7) { Image(systemName: "magnifyingglass").foregroundStyle(Ink.dim); TextField("Name or folder", text: $ask.words).textFieldStyle(.plain) }
                        .font(.system(size: 13)).padding(.horizontal, 10).frame(width: 200, height: 28).background(Ink.well).clipShape(.rect(cornerRadius: 6))
                    Picker("", selection: $ask.only) { ForEach(Shelf.Only.allCases, id: \.self) { if $0 != .chats || !model.chats.isEmpty { Text($0.rawValue).tag($0) } } }.labelsHidden().fixedSize()
                    if let f = film { Button { film = nil; ask.film = nil } label: { HStack(spacing: 6) { Text("Film: \(f.name)").lineLimit(1); Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }.font(.system(size: 12)).foregroundStyle(.black).padding(.horizontal, 10).frame(height: 24).background(Ink.amber).clipShape(.rect(cornerRadius: 6)) }.buttonStyle(.plain).help("Show all files again") }
                    Spacer(minLength: 0)
                    Text("\(shelf.rows.count.formatted()) files").font(.system(size: 12)).monospacedDigit().foregroundStyle(Ink.dim)
                }.padding(.horizontal, 14).frame(height: 46)
                Rectangle().fill(Ink.line).frame(height: 1)
                ColumnTitles(order: $ask.order)
                Rectangle().fill(Ink.line).frame(height: 1)
                FileTable(rows: shelf.rows, version: shelf.version, text: text, faint: { model.out.contains($0.id) || model.analyses[$0.id]?.0.look.utility ?? false }, selection: $chosen, order: $ask.order)
                    .overlay { if shelf.rows.isEmpty, shelf.version > 0 { Text(film != nil ? "The pictures of this film are in another folder." : "No files match.").font(.system(size: 13)).foregroundStyle(Ink.dim) } }
            }
            Rectangle().fill(Ink.line).frame(width: 1)
            Detail(model: model, shelf: shelf, chosen: chosen, sure: $sure).frame(width: 292)
        }
    }
    private func text(_ m: MediaItem, _ c: FileTable.Column) -> String {
        switch c {
        case .name: m.name
        case .date: when(m.date)
        case .kind: m.kind == .photo ? "Photo" : clock(m.duration)
        case .size: "\(m.width) × \(m.height)"
        case .seen: model.analyses[m.id] != nil ? "Yes" : "–"
        case .films: shelf.by[m.id].map { "\($0.count)" } ?? "–"
        case .space: size(shelf.report?.bytes(m.id) ?? 0)
        }
    }
}

/// Folders inside the open folder.
private struct Tree: View {
    @ObservedObject var model: Model
    @ObservedObject var shelf: Shelf
    @Binding var folder: String?
    @State private var open: Set<String> = []
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PlaceMenu(model: model).padding(12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    line(nil, "Everything", model.everything.count, 0, false)
                    ForEach(shelf.tree.filter { b in b.depth == 0 || parents(b.id).allSatisfy(open.contains) }) { b in line(b.id, b.name, b.count, b.depth, b.more) }
                }.padding(.horizontal, 8).padding(.bottom, 12)
            }
        }
    }
    private func parents(_ p: String) -> [String] { var r: [String] = [], f = (p as NSString).deletingLastPathComponent; while !f.isEmpty, f != "/" { r.append(f); f = (f as NSString).deletingLastPathComponent }; return r }
    private func line(_ id: String?, _ name: String, _ n: Int, _ depth: Int, _ more: Bool) -> some View {
        let on = folder == id
        return HStack(spacing: 5) {
            Button { if let id { if open.contains(id) { open.remove(id) } else { open.insert(id) } } } label: { Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(id.map(open.contains) ?? false ? 90 : 0)).foregroundStyle(Ink.dim).frame(width: 14, height: 24).contentShape(.rect) }.buttonStyle(.plain).opacity(more ? 1 : 0).disabled(!more).accessibilityLabel("Show folders in \(name)")
            Button { folder = id } label: { HStack { Text(name).lineLimit(1).truncationMode(.middle).foregroundStyle(on ? Ink.amber : Ink.text); Spacer(minLength: 6); Text(n.formatted()).monospacedDigit().foregroundStyle(Ink.dim) }.contentShape(.rect) }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
        }.font(.system(size: 12)).padding(.leading, CGFloat(depth) * 12).padding(.trailing, 6).frame(height: 24).background(on ? Ink.well : .clear).clipShape(.rect(cornerRadius: 5)).help(id ?? "")
    }
}

/// Everything about the chosen files.
private struct Detail: View {
    @ObservedObject var model: Model
    @ObservedObject var shelf: Shelf
    let chosen: Set<String>
    @Binding var sure: Explorer.Sure?
    @State private var verdict: Verdict?
    var body: some View {
        let l = shelf.rows.filter { chosen.contains($0.id) }
        ScrollView {
            if l.isEmpty {
                Text("Choose a file to see what Klatka knows about it and which films it is in. With ⇧ or ⌘ you can choose several.").font(.system(size: 12.5)).foregroundStyle(Ink.dim).padding(18).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    if l.count == 1 { one(l[0]) } else {
                        Text("\(l.count.formatted()) files").font(Ink.serif(18))
                        Text("\(l.count { model.analyses[$0.id] != nil }.formatted()) looked at, \(l.count { shelf.by[$0.id] != nil }.formatted()) in films, \(size(l.reduce(0) { $0 + (shelf.report?.bytes($1.id) ?? 0) })) on this Mac").font(.system(size: 12)).foregroundStyle(Ink.dim)
                    }
                    actions(l)
                }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: chosen) {
            verdict = nil; guard chosen.count == 1, let m = shelf.rows.first(where: { chosen.contains($0.id) }), let a = model.analyses[m.id] else { return }
            let v = await Task.detached { Verdict(m, a.0, a.1) }.value; if !Task.isCancelled { verdict = v }
        }
    }
    @ViewBuilder private func one(_ m: MediaItem) -> some View {
        SkimThumb(item: m).aspectRatio(min(1.6, max(0.8, m.aspect)), contentMode: .fit).clipShape(.rect(cornerRadius: 5))
        VStack(alignment: .leading, spacing: 4) {
            Text(m.name).font(.system(size: 13, weight: .semibold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(m.folder).font(.system(size: 11.5)).foregroundStyle(Ink.dim).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(when(m.date) + (m.camera.isEmpty ? "" : ", " + m.camera)).font(.system(size: 11.5)).foregroundStyle(Ink.dim)
            Text(verbatim: "\(m.width) × \(m.height)" + (m.kind == .video ? ", \(clock(m.duration)), \(Int(m.fps.rounded())) fps" : "")).font(.system(size: 11.5)).foregroundStyle(Ink.dim)
        }
        Row("What Klatka sees") {
            if let v = verdict {
                VStack(alignment: .leading, spacing: 5) {
                    if model.out.contains(m.id) { Text("You keep it out of films.").foregroundStyle(Ink.amber) } else if let k = v.kept { Text(k).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true) }
                    ForEach(v.words, id: \.0) { w in HStack(spacing: 8) { Text(w.0).font(.system(size: 12)).frame(width: 84, alignment: .leading); GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(Ink.well); Capsule().fill(Ink.dim).frame(width: g.size.width * min(1, max(0.02, w.1))) } }.frame(height: 4) }.accessibilityElement().accessibilityLabel("\(w.0) \(Int(w.1 * 100)) percent") }
                    if let a = model.analyses[m.id]?.0, !a.look.faces.isEmpty { Text(a.look.faces.count == 1 ? "One face" : "\(a.look.faces.count) faces").font(.system(size: 12)).foregroundStyle(Ink.dim) }
                }
            } else { Text(model.analyses[m.id] == nil ? "Not looked at yet. That happens when a film needs it." : "…").font(.system(size: 12)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
        }
        Row("In films") {
            let l = shelf.by[m.id] ?? []
            if l.isEmpty { Text("In none so far").font(.system(size: 12)).foregroundStyle(Ink.dim) }
            VStack(alignment: .leading, spacing: 6) { ForEach(l, id: \.0.url) { u, t in
                Button { model.exploring = nil; if model.filmURL != u.url { model.open(u.url) }; model.mode = .film; model.player.seek(t + 0.05) } label: { HStack { Text(u.name).lineLimit(1); Spacer(); Text(clock(t)).monospacedDigit().foregroundStyle(Ink.dim) }.font(.system(size: 12.5)).foregroundStyle(Ink.amber).contentShape(.rect) }.buttonStyle(.plain).help("Open the film at this moment")
            } }
        }
        Row("On this Mac") {
            let b = shelf.report?.items[m.id] ?? [:]
            if b.isEmpty { Text("No copies").font(.system(size: 12)).foregroundStyle(Ink.dim) }
            ForEach(Storage.kinds.filter { b[$0.id] != nil }) { k in HStack { Text(k.title); Spacer(); Text(size(b[k.id]!)).monospacedDigit().foregroundStyle(Ink.dim) }.font(.system(size: 12)) }
        }
    }
    @ViewBuilder private func actions(_ l: [MediaItem]) -> some View {
        let ids = Set(l.map(\.id)), allOut = ids.isSubset(of: model.out), n = l.reduce(0) { $0 + (shelf.report?.bytes($1.id) ?? 0) }
        VStack(alignment: .leading, spacing: 8) {
            Button(allOut ? "Allow in films again" : "Keep out of films") { model.keepOut(l, !allOut) }.help("Films that are already made stay as they are")
            Button(l.allSatisfy { model.analyses[$0.id] == nil } ? "Look at \(l.count == 1 ? "it" : "them") now" : "Look again") { model.lookAgain(l) }.disabled(model.seeingNow != nil)
            Button("Delete the copies on this Mac") {
                sure = .init(title: "Delete \(size(n)) of copies?", text: "The \(l.count == 1 ? "photo or video itself stays" : "photos and videos themselves stay") where \(l.count == 1 ? "it is" : "they are"). Klatka fetches the copies again when a film needs them.", button: "Delete Copies") { Task { await Task.detached { Storage.clear(only: ids) }.value; model.refetch() } }
            }.disabled(n == 0)
            if l.count == 1, let u = original(l[0]) { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
            if let s = model.seeingNow { Text("Looking at \(s.0.formatted()) of \(s.1.formatted())").font(.system(size: 12)).monospacedDigit().foregroundStyle(Ink.dim) }
        }.controlSize(.regular)
    }
    private func original(_ m: MediaItem) -> URL? { m.isLocal ? URL(fileURLWithPath: m.path) : model.here.flatMap { $0.host.isEmpty ? URL(fileURLWithPath: $0.root).appendingPathComponent(m.path) : nil } }
}

// MARK: - Folders

private struct FolderPage: View {
    @ObservedObject var model: Model
    @ObservedObject var shelf: Shelf
    @Binding var sure: Explorer.Sure?
    @State private var naming = ""
    @State private var name = ""
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(model.places) { card($0) }
                Button("Add a Folder…") { model.exploring = nil; model.settling = true }.controlSize(.large)
            }.padding(22).frame(maxWidth: 860, alignment: .leading).frame(maxWidth: .infinity)
        }.frame(maxHeight: .infinity)
    }
    private func card(_ p: Place) -> some View {
        let on = p.catalogue == model.here?.catalogue, n = shelf.numbers[p.catalogue], total = on ? model.everything.count : n?.media ?? 0, seen = on ? model.analyses.count : n?.analysed ?? 0
        let films = shelf.uses.count { $0.place == p.catalogue }
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if naming == p.id { TextField("Name", text: $name).textFieldStyle(.plain).font(Ink.serif(20)).frame(maxWidth: 260).onSubmit { model.rename(p, name); naming = "" }.onExitCommand { naming = "" } } else { Text(p.title).font(Ink.serif(20)) }
                if on { Text("Open").font(.system(size: 11, weight: .semibold)).foregroundStyle(.black).padding(.horizontal, 7).padding(.vertical, 2).background(Ink.amber).clipShape(.rect(cornerRadius: 4)) }
                Text(p.whereabouts).font(.system(size: 12)).foregroundStyle(Ink.dim).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                if !on { Button("Open") { model.go(to: p) }.buttonStyle(.borderedProminent) }
                Menu { Button("Rename…") { name = p.title; naming = p.id }; if !on { Button("Remove from the List…") { sure = .init(title: "Remove “\(p.title)” from the list?", text: "The photos and videos stay where they are. What Klatka has seen in them goes to the Trash with its catalogue, and \(films == 0 ? "no film uses this folder" : films == 1 ? "one film can't fetch its pictures any more" : "\(films) films can't fetch their pictures any more").", button: "Remove") { model.remove(p) } } } } label: { Image(systemName: "ellipsis") }.menuStyle(.button).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(p.title)")
            }
            HStack(alignment: .top, spacing: 34) {
                fact(total.formatted(), "photos and videos"); fact(seen.formatted(), "looked at"); fact("\(films)", films == 1 ? "film" : "films"); fact(size(shelf.report?.catalogues[p.catalogue] ?? 0), "catalogue")
                fact(p.checked == 0 ? "–" : Date(timeIntervalSince1970: p.checked).formatted(.relative(presentation: .named)), "last checked")
            }
            if total > 0 { GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(Ink.line); Capsule().fill(Ink.dim).frame(width: g.size.width * min(1, Double(seen) / Double(total))) } }.frame(height: 4).accessibilityLabel("\(Int(Double(seen) / Double(total) * 100)) percent looked at") }
            if on {
                HStack(spacing: 10) {
                    Button("Look for New Files") { model.lookForNew() }.disabled(model.indexing != nil)
                    Button("Read Every Folder Again") { model.lookForNew(all: true) }.disabled(model.indexing != nil).help("Lists all folders, even those that look unchanged. Nothing that is known is lost.")
                    if let s = model.seeingNow { Button("Stop Looking") { model.stopSeeing() }; Text("\(s.0.formatted()) of \(s.1.formatted())").font(.system(size: 12)).monospacedDigit().foregroundStyle(Ink.dim) }
                    else if seen < total { Button("Look at the Other \((total - seen).formatted())") { model.see(model.everything.filter { model.analyses[$0.id] == nil }.reversed()) }.help("Runs in the background, newest first. Films that need them won't have to wait.") }
                    if let i = model.indexing { ProgressView().controlSize(.mini); Text(i).font(.system(size: 12)).foregroundStyle(Ink.dim) } else if model.seeingNow == nil { Text(model.status).font(.system(size: 12)).foregroundStyle(Ink.dim).lineLimit(1) }
                }
            }
        }.padding(18).background(Ink.base).clipShape(.rect(cornerRadius: 10)).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Ink.amber.opacity(0.6) : .clear) }
    }
    private func fact(_ v: String, _ w: String) -> some View { VStack(alignment: .leading, spacing: 2) { Text(v).font(.system(size: 15, weight: .semibold)).monospacedDigit(); Text(w).font(.system(size: 11.5)).foregroundStyle(Ink.dim) } }
}

// MARK: - Films and music

private struct FilmPage: View {
    @ObservedObject var model: Model
    @ObservedObject var shelf: Shelf
    @Binding var sure: Explorer.Sure?
    let show: (Usage) -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                section("Films", "\(shelf.uses.count)") {
                    ForEach(shelf.uses) { u in
                        HStack(spacing: 14) {
                            ZStack { if let c = u.cover { Thumb(item: c) } else { Rectangle().fill(Ink.well) } }.frame(width: 96, height: 54).clipShape(.rect(cornerRadius: 4))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(u.name).font(Ink.serif(16)).lineLimit(1)
                                Text("\(clock(u.seconds)), \(u.shots) shots, \(u.pictures.count) pictures" + (u.place.flatMap { c in model.places.first { $0.catalogue == c } }.map { ", from " + $0.title } ?? "")).font(.system(size: 12)).foregroundStyle(Ink.dim)
                                if let s = u.song { Text("Music: " + model.songTitle(s)).font(.system(size: 12)).foregroundStyle(Ink.dim).lineLimit(1) }
                            }
                            Spacer()
                            Text(size(u.pictures.keys.reduce(0) { $0 + (shelf.report?.items[$1]?["originals"] ?? 0) })).font(.system(size: 12)).monospacedDigit().foregroundStyle(Ink.dim).help("Originals of its pictures on this Mac")
                            Button("Its Pictures") { if let p = u.place.flatMap({ c in model.places.first { $0.catalogue == c } }), p.catalogue != model.here?.catalogue { model.go(to: p) }; show(u) }
                            Button("Open") { model.exploring = nil; model.open(u.url) }
                            Menu { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([u.url]) }; Button("Move to Trash") { if let f = model.films.first(where: { $0.url.lastPathComponent == u.url.lastPathComponent }) { model.discard(f); shelf.load(model.places) } } } label: { Image(systemName: "ellipsis") }.menuStyle(.button).menuIndicator(.hidden).fixedSize().accessibilityLabel("More for \(u.name)")
                        }.padding(.vertical, 9)
                    }
                    if shelf.uses.isEmpty, shelf.report != nil { Text("No films yet").font(.system(size: 13)).foregroundStyle(Ink.dim) }
                }
                section("Music", "\(model.songs.count)") {
                    ForEach(model.songs, id: \.self) { s in
                        let l = shelf.uses.filter { $0.song.map { ($0 as NSString).lastPathComponent } == s.lastPathComponent }
                        HStack(spacing: 14) {
                            Image(systemName: "music.note").foregroundStyle(Ink.dim).frame(width: 18)
                            Text(model.songTitle(s.path)).font(.system(size: 13)).lineLimit(1)
                            Spacer()
                            Text(l.isEmpty ? "In no film" : "In " + l.map(\.name).joined(separator: ", ")).font(.system(size: 12)).foregroundStyle(l.isEmpty ? Ink.dim : Ink.amber).lineLimit(1).truncationMode(.tail).frame(maxWidth: 340, alignment: .trailing)
                            Tool("trash", l.isEmpty ? "Move to Trash" : "A film needs this song") { sure = .init(title: "Move “\(model.songTitle(s.path))” to the Trash?", text: "No film uses it.", button: "Move to Trash") { try? FileManager.default.trashItem(at: s, resultingItemURL: nil); model.forgetSong(s) } }.disabled(!l.isEmpty).opacity(l.isEmpty ? 1 : 0.35)
                        }.frame(height: 32)
                    }
                }
            }.padding(22).frame(maxWidth: 980).frame(maxWidth: .infinity)
        }.frame(maxHeight: .infinity)
    }
    private func section<C: View>(_ t: String, _ n: String, @ViewBuilder _ c: () -> C) -> some View { VStack(alignment: .leading, spacing: 4) { HStack(alignment: .firstTextBaseline, spacing: 8) { Text(t).font(Ink.serif(18)); Text(n).font(.system(size: 12)).foregroundStyle(Ink.dim) }.padding(.bottom, 4); c() } }
}

// MARK: - Storage

private struct StoragePage: View {
    @ObservedObject var model: Model
    @ObservedObject var shelf: Shelf
    @Binding var sure: Explorer.Sure?
    var body: some View {
        ScrollView {
            if let r = shelf.report { page(r).padding(22).frame(maxWidth: 860).frame(maxWidth: .infinity) }
        }.frame(maxHeight: .infinity)
    }
    private func page(_ r: Storage.Report) -> some View {
        let used = Set(shelf.by.keys), spare = r.items.filter { !used.contains($0.key) }.values.reduce(0) { $0 + ($1["originals"] ?? 0) + ($1["made"] ?? 0) }
        return VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) { Text(size(r.total)).font(Ink.serif(32)); Text("used by Klatka on this Mac").font(.system(size: 13)).foregroundStyle(Ink.dim) }
            VStack(spacing: 0) {
                ForEach(Storage.kinds) { k in line(k.title, k.about, r.kinds[k.id] ?? 0, r.total) { sure = .init(title: "Delete \(size(r.kinds[k.id] ?? 0))?", text: k.after + " Your photos and films stay as they are.", button: "Delete") { clear([k.id]) } } }
                line("What looks at your pictures", "The models that find faces, scenes and outlines. Klatka needs them.", r.models, r.total, nil)
                if r.oldModels > 0 { line("Models of version 2", "Only the old app, Kadr, still uses them.", r.oldModels, r.total) { sure = .init(title: "Move the models of version 2 to the Trash?", text: "Klatka doesn't need them. If you still open Kadr, keep them.", button: "Move to Trash") { Storage.clearOldModels() } } }
                line("Catalogues", "What Klatka knows about your files. One for each folder; remove them under Folders.", r.catalogues.values.reduce(0, +), r.total, nil)
                line("Music and films", "Songs, and the films as recipes. Exported films aren't counted.", r.music + r.films, r.total, nil)
            }
            if spare > 0 {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) { Text("Left over from earlier versions of films").font(.system(size: 13.5, weight: .semibold)); Text("Originals, depth and thumbnails of pictures that none of your films use now.").font(.system(size: 12.5)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
                    Spacer(); Text(size(spare)).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    Button("Delete…") { sure = .init(title: "Delete \(size(spare)) that no film uses?", text: "If one of these pictures comes into a film later, it is fetched again.", button: "Delete") { clear(["originals", "made"], except: used) } }
                }.padding(16).background(Ink.base).clipShape(.rect(cornerRadius: 10))
            }
            Text("Klatka also tidies up by itself: when the copies take more than 40 GB, the ones not used for longest go.").font(.system(size: 12)).foregroundStyle(Ink.dim)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func clear(_ k: Set<String>, except: Set<String> = []) { model.player.pause(); Task { await Task.detached { Storage.clear(kinds: k, except: except) }.value; model.refetch(); shelf.load(model.places) } }
    private func line(_ t: String, _ about: String, _ n: Int, _ all: Int, _ del: (() -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) { Text(t).font(.system(size: 13.5, weight: .semibold)); Text(about).font(.system(size: 12.5)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true) }
                Spacer(); Text(size(n)).font(.system(size: 13)).monospacedDigit()
                Button("Delete…") { del?() }.disabled(n == 0).opacity(del == nil ? 0 : 1).disabled(del == nil).accessibilityHidden(del == nil)
            }
            GeometryReader { g in ZStack(alignment: .leading) { Capsule().fill(Ink.line); Capsule().fill(Ink.amber).frame(width: g.size.width * (all > 0 ? Double(n) / Double(all) : 0)) } }.frame(height: 4)
        }.padding(.vertical, 12)
    }
}
