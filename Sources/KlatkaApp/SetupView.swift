import KlatkaCore
import SwiftUI

/// The first start: where the photos are, and everything Klatka needs to work with them.
@MainActor final class Settling: ObservableObject {
    @Published var config: NASConfig { didSet { if config.host != oldValue.host || config.port != oldValue.port || config.user != oldValue.user { findings = []; folders = []; connected = false } } }
    @Published var remote: Bool
    @Published var port: String
    @Published var language: FilmLanguage
    @Published var findings: [Setup.Finding] = []
    @Published var checking = false
    @Published var folders: [Setup.Folder] = []
    @Published var looking = false
    /// Second half: things are being fetched.
    @Published var getting = false
    struct Job: Equatable { var value = 0.0, text = "", done = false, error: String? }
    @Published var models = Job()
    @Published var songs = Job()
    @Published var library = Job()
    @Published var found = 0
    let first = NASConfig.saved() == nil
    private var stop = Flag()
    final class Flag: @unchecked Sendable { var on = false }

    init() {
        let c = NASConfig.saved() ?? NASConfig()
        config = c; remote = c.remote || c.root.isEmpty; port = String(c.port); language = c.language ?? FilmLanguage.standard
        if let h = Snapshot.value("--setup-host") { config.host = h; port = Snapshot.value("--setup-port") ?? "22"; config.user = Snapshot.value("--setup-user") ?? ""; config.root = ""; check() }
        if let f = Snapshot.value("--setup-folder") { remote = false; config = NASConfig(); config.root = f; check() }
    }

    /// What is on screen, as it would be saved.
    var wanted: NASConfig {
        var c = config; c.language = language
        if remote { c.host = c.host.trimmingCharacters(in: .whitespaces); c.user = c.user.trimmingCharacters(in: .whitespaces); c.port = Int(port) ?? 22 } else { c.host = ""; c.user = ""; c.port = 22 }
        // the protection covers what was chosen; an older, wider one stays
        if !c.guardPath.isEmpty, !(c.root + "/").hasPrefix(c.guardPath + "/") { c.guardPath = "" }
        return c
    }
    /// The NAS lets us in and has what it takes; only the folder is still open.
    @Published var connected = false
    var fine: Bool { !checking && !wanted.root.isEmpty && !findings.isEmpty && findings.allSatisfy(\.ok) && findings.last?.what.contains("cannot change") == true }

    func check() {
        guard !checking else { return }
        let c = wanted; checking = true; findings = remote && connected ? Array(findings.prefix(5)) : []
        Task {
            let r = await Task.detached { Setup.check(c) { f in Task { @MainActor in withAnimation(.easeOut(duration: 0.2)) { if self.checking, !self.findings.contains(where: { $0.id == f.id }) { self.findings.append(f) } } } } }.value
            findings = r; checking = false; connected = c.remote && r.count >= 5 && r.prefix(5).allSatisfy(\.ok)
            if fine, CommandLine.arguments.contains("--setup-go") { go() }
            if remote, connected, folders.isEmpty { look(c) }
        }
    }
    private func look(_ c: NASConfig) {
        looking = true
        Task { let l = await Task.detached { Setup.folders(c) }.value; folders = l; looking = false; if config.root.isEmpty, let f = l.first { config.root = f.path; check() } }
    }

    // MARK: Fetching

    func go() {
        var c = wanted
        do { try c.save() } catch { findings = [.init(ok: false, what: "Saving the settings", help: "\(error.localizedDescription)")]; return }
        config = c; NASPool.shared.forget(); withAnimation { getting = true }
        getModels(); getSongs(); read()
    }
    func getModels() {
        if Models.ready { models = Job(value: 1, text: "Already here", done: true); return }
        models = Job(text: "Starting")
        Task {
            do { try await Models.fetch { x, s in Task { @MainActor in if !self.models.done, x >= self.models.value { self.models.value = x; self.models.text = s } } }; models = Job(value: 1, text: "Ready", done: true) }
            catch { models.error = "\(error)" }
        }
    }
    func getSongs() {
        if !Catalogue.infos().isEmpty { songs = Job(value: 1, text: "You already have music", done: true); return }
        songs = Job(text: "Starting")
        Task {
            await Catalogue.start { n, t in Task { @MainActor in self.songs.value = Double(n) / Double(max(1, t)); self.songs.text = "\(n) of \(t)" } }
            let n = Catalogue.infos().count
            songs = n > 0 ? Job(value: 1, text: "\(n) songs, more in the app", done: true) : Job(error: "No song could be loaded. You can add your own later.")
        }
    }
    func read() {
        library = Job(text: "Listing the files"); stop = Flag(); let halt = stop
        Task {
            do {
                let r = try await Task.detached { try Indexer.run(try Catalog(), progress: { n, t in Task { @MainActor in if !self.library.done { self.library.value = max(self.library.value, Double(n) / Double(max(1, t))); self.library.text = "\(n.formatted()) of \(t.formatted())"; self.found = max(self.found, n) } } }, cancelled: { halt.on }) }.value
                if !halt.on { library = Job(value: 1, text: "\(r.total.formatted()) photos and videos", done: true); found = r.total }
            } catch { library.error = "\(error)" }
        }
    }
    func leave() { stop.on = true }
    var ready: Bool { models.done && (library.done || found > 1000) }
}

struct SetupView: View {
    @ObservedObject var model: Model
    @StateObject private var s = Settling()
    @State private var copied = false
    var body: some View {
        ZStack {
            Ink.base.ignoresSafeArea()
            ViewThatFits(in: .vertical) { page; ScrollView { page } }
        }
    }
    private var page: some View {
        VStack(alignment: .leading, spacing: 0) {
            if s.getting { getting } else { place }
        }.frame(width: 700, alignment: .leading).padding(.vertical, 44).frame(maxWidth: .infinity)
    }

    // MARK: Where

    private var place: some View {
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 8) {
                Text(s.first ? "Where are your photos?" : "Photos and NAS").font(Ink.serif(32))
                Text("Klatka turns them into films. It only reads: no file in this folder is ever changed, moved or deleted.").font(.system(size: 14)).foregroundStyle(Ink.dim)
            }
            HStack(spacing: 14) {
                choice(true, "externaldrive.connected.to.line.below", "On a NAS", "A UGREEN, or another NAS with SSH. Faster, because the NAS does part of the work.")
                choice(false, "folder", "In a folder", "On this Mac, on a disk, or on a NAS folder connected in the Finder. Easier to set up.")
            }.fixedSize(horizontal: false, vertical: true)
            if s.remote { nas } else { folder }
            if !s.findings.isEmpty || s.checking { list }
            if s.remote, s.connected { folders }
            HStack(spacing: 14) {
                Text("Titles in").foregroundStyle(Ink.dim)
                Picker("", selection: $s.language) { ForEach(FilmLanguage.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if !s.first { Button("Cancel") { model.settling = false }.controlSize(.large).keyboardShortcut(.cancelAction) }
                Button { s.go() } label: { Text(s.first ? "Continue" : "Use these photos").frame(minWidth: 120) }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!s.fine)
            }.font(.system(size: 13)).padding(.top, 4)
        }
    }

    private func choice(_ remote: Bool, _ icon: String, _ name: String, _ about: String) -> some View {
        let on = s.remote == remote
        return Button { if !on { withAnimation(.easeOut(duration: 0.15)) { s.remote = remote; s.findings = []; s.connected = false; s.folders = []; s.config.root = "" } } } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon).font(.system(size: 22)).foregroundStyle(on ? Ink.amber : Ink.dim).frame(width: 30)
                VStack(alignment: .leading, spacing: 5) {
                    Text(name).font(Ink.serif(18)); Text(about).font(.system(size: 12)).foregroundStyle(Ink.dim).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }.padding(16).frame(maxWidth: .infinity, minHeight: 92, maxHeight: .infinity, alignment: .topLeading).background(Ink.panel).clipShape(.rect(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Ink.amber : .clear, lineWidth: 1.5) }.contentShape(.rect)
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private var nas: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 12) {
                field("Address", "192.168.1.20 or mynas.local", $s.config.host).frame(width: 280)
                field("SSH port", "22", $s.port).frame(width: 80)
                field("User", "The name you log in with", $s.config.user)
                Button { s.check() } label: { Text("Check").frame(minWidth: 64) }.controlSize(.large).disabled(s.config.host.isEmpty || s.config.user.isEmpty || s.checking)
            }.onSubmit { s.check() }
            if s.findings.isEmpty, !s.checking { Text("SSH has to be switched on once. On a UGREEN: Control Panel, Terminal, Enable SSH service.").font(.system(size: 12)).foregroundStyle(Ink.dim) }
        }
    }
    private func field(_ name: String, _ hint: String, _ v: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.system(size: 11.5)).foregroundStyle(Ink.dim)
            TextField("", text: v, prompt: Text(hint).foregroundStyle(Ink.faint)).textFieldStyle(.plain).font(.system(size: 13)).autocorrectionDisabled().padding(.horizontal, 10).frame(height: 30).background(Ink.well).clipShape(.rect(cornerRadius: 6)).accessibilityLabel(name)
        }
    }

    private var folder: some View {
        HStack(spacing: 14) {
            Button("Choose the folder…") {
                let o = NSOpenPanel(); o.canChooseDirectories = true; o.canChooseFiles = false; o.prompt = "Use This Folder"; o.message = "The folder that contains all your photos and videos"
                if o.runModal() == .OK, let u = o.url { s.config.root = u.path; s.check() }
            }.controlSize(.large)
            Text(s.config.root.isEmpty ? "For a NAS, first connect it in the Finder with ⌘K, for example smb://192.168.1.20" : s.config.root).font(.system(size: 12.5)).foregroundStyle(s.config.root.isEmpty ? Ink.dim : Ink.text).lineLimit(2).truncationMode(.middle)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(s.findings) { f in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: f.ok ? "checkmark" : "exclamationmark.triangle.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(f.ok ? Ink.dim : Ink.amber).frame(width: 16)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(f.what).font(.system(size: 13, weight: f.ok ? .regular : .semibold)).foregroundStyle(f.ok ? Ink.dim : Ink.text)
                        if !f.ok {
                            Text(f.help).font(.system(size: 12.5)).foregroundStyle(Ink.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            if let c = f.command {
                                HStack(alignment: .top, spacing: 10) {
                                    Text(c).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true); Spacer(minLength: 0)
                                    Button(copied ? "Copied" : "Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c, forType: .string); copied = true; Task { try? await Task.sleep(for: .seconds(2)); copied = false } }
                                    Button("Open Terminal") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")) }
                                }.controlSize(.small).padding(10).background(Ink.well).clipShape(.rect(cornerRadius: 6))
                            }
                        }
                    }
                }
            }
            if s.checking { HStack(spacing: 10) { ProgressView().controlSize(.mini).frame(width: 16); Text("Checking").font(.system(size: 13)).foregroundStyle(Ink.dim) } }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Ink.panel).clipShape(.rect(cornerRadius: 10))
    }

    private var folders: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Which folder?").font(Ink.serif(18))
            if s.looking { HStack(spacing: 10) { ProgressView().controlSize(.mini); Text("Looking for folders with pictures").font(.system(size: 12.5)).foregroundStyle(Ink.dim) } }
            ForEach(s.folders.prefix(7)) { f in
                let on = s.config.root == f.path
                Button { s.config.root = f.path; s.check() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Ink.amber : Ink.faint)
                        Text(f.name).font(.system(size: 13, weight: .medium)); Text(f.path).font(.system(size: 11.5)).foregroundStyle(Ink.dim).lineLimit(1).truncationMode(.middle)
                        Spacer(); Text(f.pictures >= 20000 ? "more than 20,000" : f.pictures.formatted()).font(.system(size: 11.5)).foregroundStyle(Ink.dim)
                    }.padding(.vertical, 4).contentShape(.rect)
                }.buttonStyle(.plain)
            }
            HStack(alignment: .bottom, spacing: 12) { field("Or another one", "/home/name/Photos", $s.config.root).onSubmit { s.check() }; Button("Check") { s.check() }.controlSize(.large).disabled(s.config.root.isEmpty || s.checking) }
        }
    }

    // MARK: Getting ready

    private var getting: some View {
        VStack(alignment: .leading, spacing: 30) {
            VStack(alignment: .leading, spacing: 8) {
                Text(s.ready ? "Ready" : "Getting ready").font(Ink.serif(32))
                Text("This is needed once. Afterwards everything happens on this Mac, and none of your pictures leave it.").font(.system(size: 14)).foregroundStyle(Ink.dim)
            }
            job("What looks at your pictures", "Finds faces, smiles and scenes, and cuts people out", s.models) { s.getModels() }
            job("Your photos and videos", "Reads names, dates and places", s.library) { s.read() }
            job("Songs to begin with", "Free music, by musicians who only ask to be named", s.songs) { s.getSongs() }
            HStack {
                if s.models.done, !s.library.done, s.found > 1000 { Text("You can start now. The rest is read in the background.").font(.system(size: 12.5)).foregroundStyle(Ink.dim) }
                Spacer()
                Button { s.leave(); model.settled() } label: { Text("Open Klatka").frame(minWidth: 120) }.buttonStyle(.borderedProminent).controlSize(.large).disabled(!s.ready)
            }
        }
    }
    private func job(_ name: String, _ about: String, _ j: Settling.Job, again: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) { Text(name).font(Ink.serif(18)); Text(about).font(.system(size: 12.5)).foregroundStyle(Ink.dim) }
                Spacer(); if j.done { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Ink.amber) }
                Text(j.text).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Ink.dim)
            }
            GeometryReader { g in ZStack(alignment: .leading) { Rectangle().fill(Ink.line); Rectangle().fill(Ink.amber).frame(width: g.size.width * min(1, j.value)) } }.frame(height: 3)
            if let e = j.error { HStack(alignment: .top) { Text(e).font(.system(size: 12.5)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true); Spacer(); Button("Try again", action: again) } }
        }
    }
}
