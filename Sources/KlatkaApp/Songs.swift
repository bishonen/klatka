import AVFoundation
import KlatkaCore
import SwiftUI
import UniformTypeIdentifiers

/// Plays a song so one can decide about it, from the Mac or straight from the web.
/// The film and a song never sound at the same time.
@MainActor final class Listener: ObservableObject {
    @Published private(set) var url: URL?
    @Published private(set) var playing = false
    /// Asked for, but nothing has arrived yet.
    @Published private(set) var loading = false
    @Published private(set) var time = 0.0
    @Published private(set) var length = 0.0
    @Published private(set) var failed: URL?
    var onPlay: (() -> Void)?
    var muted: Bool { get { player.isMuted } set { player.isMuted = newValue } }

    private let player = AVPlayer()
    private var clock: Any?, stream: NSKeyValueObservation?, ending: NSKeyValueObservation?, fade: Task<Void, Never>?

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 12), queue: .main) { [weak self] t in MainActor.assumeIsolated {
            guard let self, self.playing, t.seconds.isFinite else { return }
            self.time = t.seconds
            if self.length > 1, t.seconds >= self.length - 0.1 { self.stop() }
        } }
        stream = player.observe(\.timeControlStatus) { [weak self] _, _ in DispatchQueue.main.async { MainActor.assumeIsolated {
            guard let self else { return }; self.loading = self.playing && self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        } } }
    }

    /// Starts a song, or stops it if it is the one that is playing.
    func toggle(_ u: URL, from: Double = 0, length l: Double = 0) { if playing, url == u { pause() } else if url == u, time > 0 { go() } else { play(u, from: from, length: l) } }

    func play(_ u: URL, from: Double = 0, length l: Double = 0) {
        if url != u {
            let item = AVPlayerItem(url: u); url = u; length = l; time = from; failed = nil
            ending = item.observe(\.status) { [weak self] i, _ in
                let bad = i.status == .failed, d = i.duration.seconds
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self, self.url == u else { return }
                    if bad { self.stop(); self.failed = u } else if d.isFinite, d > 1 { self.length = d }
                } }
            }
            player.replaceCurrentItem(with: item)
        }
        time = from
        player.seek(to: CMTime(seconds: from, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: CMTime(value: 1, timescale: 5))
        go()
    }
    private func go() {
        onPlay?(); playing = true; player.volume = 0; player.play()
        fade?.cancel(); fade = Task { for k in 1...10 { try? await Task.sleep(for: .milliseconds(30)); if Task.isCancelled { return }; player.volume = Float(k) / 10 } }
    }
    func pause() { player.pause(); playing = false; loading = false }
    func stop() { guard url != nil else { return }; pause(); player.replaceCurrentItem(with: nil); url = nil; time = 0; length = 0 }
}

/// "Artist - Title.mp3", tidied up.
struct SongName {
    var title: String, artist: String
    init(_ u: URL) {
        var n = u.deletingPathExtension().lastPathComponent
        for x in ["\\s*\\[[A-Za-z0-9_-]{8,}\\]$", "\\s*\\((Official|Lyric|Audio|Visual)[^)]*\\)"] { n = n.replacingOccurrences(of: x, with: "", options: .regularExpression) }
        for d in [" - ", " – "] { if let r = n.range(of: d) { artist = String(n[..<r.lowerBound]); title = String(n[r.upperBound...]); return } }
        title = n; artist = ""
    }
}

extension Mood {
    var icon: String {
        switch self {
        case .happy: "sun.max"; case .playful: "balloon"; case .warm: "flame"; case .calm: "leaf"
        case .dreamy: "moon.stars"; case .epic: "mountain.2"; case .groovy: "headphones"; case .reflective: "cloud.rain"
        }
    }
}

/// The song as a row of bars. Click or drag to listen from there.
struct Wave: View {
    let bars: [Float], at: Double?
    let seek: (Double) -> Void
    var body: some View {
        GeometryReader { g in
            Canvas { c, s in
                let n = bars.isEmpty ? 60 : min(bars.count, max(20, Int(s.width / 3.2))), w = s.width / Double(n)
                for k in 0..<n {
                    let v = bars.isEmpty ? 0.08 : Double(bars[k * bars.count / n]), h = max(1.5, pow(v, 1.4) * s.height), done = at.map { Double(k) / Double(n) < $0 } ?? false
                    c.fill(Path(roundedRect: CGRect(x: Double(k) * w, y: (s.height - h) / 2, width: max(1, w - 1.2), height: h), cornerRadius: 0.8), with: .color(done ? Ink.amber : at == nil ? Ink.faint : Ink.dim))
                }
            }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onEnded { v in seek(min(0.98, max(0, v.location.x / g.size.width))) })
        }.accessibilityLabel("Position in the song")
    }
}

/// The round button in front of every song.
struct Hear: View {
    let on: Bool, loading: Bool, failed: Bool; var size = 30.0; let tap: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: tap) {
            ZStack {
                Circle().fill(on ? Ink.amber : over ? Ink.line : Ink.well)
                if loading { ProgressView().controlSize(.mini).tint(.black).colorScheme(.light) }
                else { Image(systemName: failed ? "wifi.slash" : on ? "pause.fill" : "play.fill").font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(on ? .black : failed ? Ink.faint : Ink.text).offset(x: on || failed ? 0 : size * 0.03) }
            }.frame(width: size, height: size).contentShape(.circle)
        }.buttonStyle(.plain).onHover { over = $0 }.help(failed ? "This song can't be reached right now" : on ? "Pause" : "Listen").accessibilityLabel(on ? "Pause" : "Listen")
    }
}

func says(_ i: SongInfo) -> String {
    let beat = i.steady > 0.5 ? "clear beat" : i.steady > 0.3 ? "soft beat" : "free-flowing"
    return "\(Int(i.bpm.rounded())) BPM, \(beat)"
}

/// The chosen song in the panel next to the pictures.
struct SongCard: View {
    @ObservedObject var model: Model
    @ObservedObject var listener: Listener
    @State private var over = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let u = model.music {
                let n = SongName(u), i = model.infos[u.lastPathComponent], mine = listener.url == u
                HStack(spacing: 11) {
                    Hear(on: mine && listener.playing, loading: mine && listener.loading, failed: false, size: 36) { listener.toggle(u, from: i?.best ?? 0) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(n.title).font(Ink.serif(15)).lineLimit(1)
                        Text(n.artist.isEmpty ? "Your song" : n.artist).font(.system(size: 11.5)).foregroundStyle(Ink.dim).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                Wave(bars: i?.bars ?? [], at: mine && listener.length > 0 ? listener.time / listener.length : nil) { x in listener.play(u, from: x * (i?.seconds ?? 180)) }.frame(height: 30)
                HStack { if let i, i.seconds > 0 { Text(says(i)); Spacer(); Text(clock(mine && listener.playing ? listener.time : i.seconds)).font(Ink.edge(10.5)) } else { Text("Listening to it for the first time…"); Spacer() } }.font(.system(size: 11)).foregroundStyle(Ink.dim)
            } else { Text("No song yet").font(Ink.serif(15)).foregroundStyle(Ink.dim) }
            HStack(spacing: 8) {
                Button { model.browse = .next } label: { Text("Choose music").font(.system(size: 12.5, weight: .medium)).frame(maxWidth: .infinity).frame(height: 30).background(Ink.line).clipShape(.rect(cornerRadius: 6)).contentShape(.rect) }.buttonStyle(.plain)
                Button { model.anySong() } label: { Image(systemName: "dice").frame(width: 34, height: 30).background(Ink.line).clipShape(.rect(cornerRadius: 6)).contentShape(.rect) }.buttonStyle(.plain).help("Another song, just like that").accessibilityLabel("Another song")
            }
        }
        .padding(12).background(Ink.well.opacity(over ? 1 : 0.55)).clipShape(.rect(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(over ? Ink.amber : .clear, lineWidth: 1.5) }
        .dropDestination(for: URL.self) { u, _ in u.forEach { model.addSong($0) }; return true } isTargeted: { over = $0 }
    }
}

/// All music: what is on this Mac and what free musicians let everybody use.
struct MusicBrowser: View {
    @ObservedObject var model: Model
    @ObservedObject var listener: Listener
    @State private var web = false
    @State private var words = ""
    @State private var mood: Mood?
    @State private var sung = true
    @State private var order = "Name"
    @FocusState private var typing: Bool
    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture { model.browse = nil }
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Text(model.browse == .film ? "Another song for this film" : "Music").font(Ink.serif(22))
                    Spacer()
                    Picker("", selection: $web) { Text("On this Mac  \(model.songs.count)").tag(false); Text("Free music  \(model.tracks.count.formatted())").tag(true) }.pickerStyle(.segmented).labelsHidden().frame(width: 290)
                    Tool("xmark", "Close (Esc)") { model.browse = nil }.keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 12)
                HStack(spacing: 7) {
                    HStack(spacing: 7) { Image(systemName: "magnifyingglass").foregroundStyle(Ink.dim); TextField(web ? "Ukulele, piano, a name…" : "Find a song", text: $words).textFieldStyle(.plain).focused($typing) }
                        .font(.system(size: 13)).padding(.horizontal, 10).frame(width: 190, height: 28).background(Ink.well).clipShape(.rect(cornerRadius: 6))
                    ForEach(Mood.allCases) { m in chip(m) }
                    Spacer(minLength: 0)
                }.padding(.horizontal, 22).padding(.bottom, 12)
                Rectangle().fill(Ink.line).frame(height: 1)
                if web { Free(model: model, listener: listener, list: found, words: words) } else { mine }
                Rectangle().fill(Ink.line).frame(height: 1)
                HStack(spacing: 14) {
                    if web {
                        Text("Free to use, by musicians who only ask to be named. Klatka remembers the credit line of every song.").foregroundStyle(Ink.dim)
                        Spacer()
                        Toggle("With singing", isOn: $sung).toggleStyle(.checkbox)
                        if model.listing { ProgressView().controlSize(.mini) } else { Button("Look for new songs") { model.loadTracks(again: true) }.buttonStyle(.plain).foregroundStyle(Ink.amber) }
                    } else {
                        Button("Add a song of your own…") { let o = NSOpenPanel(); o.allowedContentTypes = [.audio]; o.allowsMultipleSelection = true; if o.runModal() == .OK { o.urls.forEach { model.addSong($0) } } }.buttonStyle(.plain).foregroundStyle(Ink.amber)
                        Text("or drop it here").foregroundStyle(Ink.faint)
                        Spacer()
                        Picker("Sorted by", selection: $order) { ForEach(["Name", "Tempo", "Liveliness", "Length"], id: \.self) { Text($0) } }.fixedSize()
                    }
                }.font(.system(size: 11.5)).padding(.horizontal, 22).frame(height: 44)
            }
            .frame(width: 940).frame(maxHeight: 720).background(Ink.panel).clipShape(.rect(cornerRadius: 12)).padding(.vertical, 28)
            .dropDestination(for: URL.self) { u, _ in u.forEach { model.addSong($0) }; web = false; return true }
        }
        .onAppear { model.loadTracks(); if Snapshot.value("--music") == "web" { web = true } }
        .onDisappear { listener.stop() }
    }

    private func chip(_ m: Mood) -> some View {
        let on = mood == m
        return Button { mood = on ? nil : m } label: {
            HStack(spacing: 5) { Image(systemName: m.icon).font(.system(size: 10.5)); Text(m.title).lineLimit(1).fixedSize() }.font(.system(size: 11.5, weight: on ? .semibold : .regular))
                .foregroundStyle(on ? .black : Ink.text).padding(.horizontal, 9).frame(height: 28).background(on ? Ink.amber : Ink.well).clipShape(.capsule).contentShape(.capsule)
        }.buttonStyle(.plain)
    }

    private var found: [Track] {
        let q = words.trimmingCharacters(in: .whitespaces)
        return model.tracks.filter { t in (mood.map { t.moods.contains($0) } ?? true) && (sung || !t.voices) && (q.isEmpty || (t.title + " " + t.artist + " " + t.about).localizedStandardContains(q)) }
    }

    private var mine: some View {
        let q = words.trimmingCharacters(in: .whitespaces)
        var l = model.songs.filter { u in (mood.map { model.infos[u.lastPathComponent]?.moods.contains($0) ?? false } ?? true) && (q.isEmpty || u.lastPathComponent.localizedStandardContains(q)) }
        func i(_ u: URL) -> SongInfo { model.infos[u.lastPathComponent] ?? SongInfo() }
        switch order { case "Tempo": l.sort { i($0).bpm < i($1).bpm }; case "Liveliness": l.sort { i($0).energy > i($1).energy }; case "Length": l.sort { i($0).seconds < i($1).seconds }; default: break }
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(l, id: \.self) { u in Mine(model: model, listener: listener, u: u, i: model.infos[u.lastPathComponent]) }
                if l.isEmpty { Text(q.isEmpty ? "No song of yours sounds like that. Have a look at the free music." : "Nothing called “\(q)” here").font(.system(size: 13)).foregroundStyle(Ink.faint).padding(.top, 60) }
            }.padding(.vertical, 6)
        }
    }
}

private struct Mine: View {
    @ObservedObject var model: Model
    @ObservedObject var listener: Listener
    let u: URL, i: SongInfo?
    @State private var over = false
    var body: some View {
        let n = SongName(u), on = listener.url == u, used = model.browse == .film ? model.project?.musicPath == u.path : model.music == u
        HStack(spacing: 14) {
            Hear(on: on && listener.playing, loading: on && listener.loading, failed: false) { listener.toggle(u, from: i?.best ?? 0) }
            VStack(alignment: .leading, spacing: 2) {
                Text(n.title).font(Ink.serif(14.5)).foregroundStyle(used ? Ink.amber : Ink.text).lineLimit(1)
                Text(n.artist.isEmpty ? "Your song" : n.artist).font(.system(size: 11.5)).foregroundStyle(Ink.dim).lineLimit(1)
            }.frame(width: 216, alignment: .leading)
            Wave(bars: i?.bars ?? [], at: on && listener.length > 0 ? listener.time / listener.length : nil) { x in listener.play(u, from: x * (i?.seconds ?? 180)) }.frame(height: 32)
            VStack(alignment: .trailing, spacing: 2) {
                Text(i.map { $0.seconds > 0 ? clock(on && listener.playing ? listener.time : $0.seconds) : "–" } ?? "–").font(Ink.edge(11))
                Text(i.map { $0.bpm > 0 ? says($0) : "" } ?? "").font(.system(size: 11)).foregroundStyle(Ink.dim).lineLimit(1)
            }.frame(width: 136, alignment: .trailing)
            Button { model.choose(u) } label: { Text(used ? "In use" : "Use").font(.system(size: 12, weight: .semibold)).foregroundStyle(used ? Ink.dim : .black).frame(width: 62, height: 28).background(used ? Ink.well : Ink.amber).clipShape(.rect(cornerRadius: 6)).contentShape(.rect) }
                .buttonStyle(.plain).disabled(used)
        }
        .padding(.horizontal, 22).frame(height: 54).background(over || on ? Ink.well.opacity(0.5) : .clear).contentShape(.rect).onHover { over = $0 }
        .onTapGesture(count: 2) { if !used { model.choose(u) } }
        .contextMenu {
            if let c = i?.credit { Button("Copy Credit Line") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c, forType: .string) } }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        }
    }
}

private struct Free: View {
    @ObservedObject var model: Model
    @ObservedObject var listener: Listener
    let list: [Track], words: String
    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(list) { t in row(t) }
                if list.isEmpty { Text(model.listing ? "Loading the list…" : model.tracks.isEmpty ? "The list could not be loaded. Is this Mac online?" : "Nothing like that here").font(.system(size: 13)).foregroundStyle(Ink.faint).padding(.top, 60) }
            }.padding(.vertical, 6)
        }.task(id: listener.url) { await model.hear(listener.url) }
    }
    private func row(_ t: Track) -> some View {
        let local = Catalogue.songs.appendingPathComponent(t.file), have = model.songs.contains { $0.lastPathComponent == t.file }
        let u = have ? local : URL(string: t.url), on = u != nil && listener.url == u, busy = model.fetching.contains(t.id), used = have && (model.browse == .film ? model.project?.musicPath == local.path : model.music?.lastPathComponent == t.file)
        // the first seconds of a song rarely say what it is like
        let from: Double = have ? model.infos[t.file]?.best ?? 0 : t.seconds > 80 ? t.seconds * 0.22 : 0
        let length: String = on && listener.playing ? clock(listener.time) : t.seconds > 0 ? clock(t.seconds) : on && listener.length > 0 ? clock(listener.length) : ""
        // level until the song has arrived
        let known = have ? model.infos[t.file]?.bars ?? [] : [], bars = known.isEmpty ? model.heard[t.id] ?? Array(repeating: 0.32, count: 160) : known
        return HStack(spacing: 14) {
            Hear(on: on && listener.playing, loading: on && listener.loading, failed: u != nil && listener.failed == u) { if let u { listener.toggle(u, from: from, length: t.seconds) } }
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).font(Ink.serif(14.5)).foregroundStyle(used ? Ink.amber : Ink.text).lineLimit(1)
                Text(t.artist).font(.system(size: 11.5)).foregroundStyle(Ink.dim).lineLimit(1)
            }.frame(width: 216, alignment: .leading)
            Group {
                if on, listener.length > 0 { Wave(bars: bars, at: listener.time / listener.length) { x in if let u { listener.play(u, from: x * listener.length, length: listener.length) } }.frame(height: 30) }
                else { Text(t.about.isEmpty ? t.moods.map(\.title).joined(separator: ", ") : t.about).font(.system(size: 11.5)).foregroundStyle(Ink.dim).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading) }
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text(length).font(Ink.edge(11))
                Text([t.bpm.map { "\(Int($0)) BPM" }, t.licence].compactMap { $0 }.joined(separator: ", ")).font(.system(size: 10.5)).foregroundStyle(Ink.faint).lineLimit(1)
            }.frame(width: 118, alignment: .trailing)
            if !have { Button { model.fetch(t, use: false) } label: { Image(systemName: "arrow.down.to.line").font(.system(size: 12, weight: .medium)).frame(width: 30, height: 28).background(Ink.well).clipShape(.rect(cornerRadius: 6)).contentShape(.rect) }.buttonStyle(.plain).disabled(busy).help("Keep this song on the Mac").accessibilityLabel("Keep") }
            else { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.amber).frame(width: 30).help("On this Mac") }
            Button { if have { model.choose(local) } else { model.fetch(t, use: true) } } label: {
                Group { if busy { ProgressView().controlSize(.mini) } else { Text(used ? "In use" : "Use") } }.font(.system(size: 12, weight: .semibold)).foregroundStyle(used ? Ink.dim : .black).frame(width: 62, height: 28).background(used || busy ? Ink.well : Ink.amber).clipShape(.rect(cornerRadius: 6)).contentShape(.rect)
            }.buttonStyle(.plain).disabled(used || busy)
        }
        .padding(.horizontal, 22).frame(height: 54).background(on ? Ink.well.opacity(0.5) : .clear).contentShape(.rect)
        .contextMenu {
            Button("Copy Credit Line") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t.credit, forType: .string) }
            if let p = URL(string: t.page) { Button("Open the Musician's Page") { NSWorkspace.shared.open(p) } }
        }
    }
}

/// The song of the film on screen.
struct FilmSong: View {
    @ObservedObject var model: Model
    @ObservedObject var listener: Listener
    let p: Project
    var body: some View {
        if let s = p.musicPath {
            let u = URL(fileURLWithPath: s), n = SongName(u), i = model.infos[u.lastPathComponent]
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 10) {
                    Image(systemName: "music.note").font(.system(size: 14)).foregroundStyle(Ink.amber).frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) { Text(n.title).font(Ink.serif(14.5)).lineLimit(1); if !n.artist.isEmpty { Text(n.artist).font(.system(size: 11.5)).foregroundStyle(Ink.dim).lineLimit(1) } }
                }
                HStack(spacing: 8) {
                    if p.material != nil { Button("Try another song…") { model.browse = .film }.help("Listen to others and cut this film again to one of them") }
                    if let c = i?.credit { Button("Copy credit") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c, forType: .string) }.help("If you publish the film, put this line below it:\n" + c) }
                }.controlSize(.small)
            }
        }
    }
}
