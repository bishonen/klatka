import KlatkaCore
import SwiftUI

/// Folders with photos: every one that was ever open stays on the list, together with everything seen in it.
extension Model {
    func loadPlaces() { let c = NASConfig.load(); places = c.places; here = c.root.isEmpty ? nil : c.here; place = c.place }

    /// Opens another folder. Nothing is scanned again: its catalogue is as it was, and only what is new since then is read.
    func go(to p: Place, keeping film: Bool = false) {
        guard p.catalogue.isEmpty || p.catalogue != here?.catalogue else { return }
        guard busy == nil, exporting == nil else { error = "Klatka is still working on a film. Change the folder when that is done."; return }
        stopWork()
        if !film { close() }
        var c = NASConfig.load().at(p)
        do { try c.save() } catch { self.error = "\(error.localizedDescription)"; return }
        if p.once { NASConfig.note(NASConfig.load().here.catalogue) { $0.once = true } }
        NASPool.forget()
        clearLibrary(); start()
    }

    // MARK: Cards

    /// Something was plugged in or taken out.
    func watchCards() {
        cards = Cards.mounted()
        for n in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.cardsChanged() } }
        }
    }
    func cardsChanged() {
        cards = Cards.mounted()
        guard !settling, let h = here, h.card, catalog != nil else { return }
        if h.there { if offline { offline = false; status = "“\(h.title)” is back"; settle(); lookForNew(quiet: true) }; return }
        guard !offline else { return }
        // the card is out: a film made from it stays, with what is on this Mac; otherwise back to the usual photos
        looking.stop = true; indexing = nil; stopSeeing(); offline = true; onMac = Cards.here(); settle()
        if project == nil, busy == nil, let q = places.first(where: { !$0.card }) { go(to: q) } else { status = "“\(h.title)” is out. You see what is still on this Mac." }
    }
    /// Cards that are plugged in but not open.
    var offered: [URL] { cards.filter { $0.path != here?.volume?.path } }
    func use(card v: URL) { go(to: Cards.place(v, in: places)) }
    /// Any folder, for one film: it shows what is in it now, and leaves the menu when it is gone.
    func useOnce(_ u: URL) {
        var d: ObjCBool = false; guard FileManager.default.fileExists(atPath: u.path, isDirectory: &d), d.boolValue else { return }
        if let p = places.first(where: { $0.host.isEmpty && $0.root == u.path }) { go(to: p); return }
        var p = Place(); p.root = u.path; p.once = true; go(to: p)
    }
    func pickOnce() {
        let o = NSOpenPanel(); o.canChooseDirectories = true; o.canChooseFiles = false; o.prompt = "Use"; o.message = "Klatka shows what is in this folder now and doesn't keep it on the list."
        if o.runModal() == .OK, let u = o.url { useOnce(u) }
    }
    /// Nothing is being read from it any more.
    var canEject: Bool { indexing == nil && originals == nil && busy == nil && exporting == nil && seeingNow == nil }
    func eject(_ v: URL) {
        stopWork()
        let path = v.path
        Task.detached { [weak self] in
            // a new URL each time: an old one still means the card that was in before. ffmpeg and exiftool may still hold a file for a moment
            var last: Error?
            for k in 0..<4 { do { try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: path)); last = nil; break } catch { last = error; if k < 3 { try? await Task.sleep(for: .milliseconds(700)) } } }
            if let last { await MainActor.run { self?.error = "“\(Cards.name(v))” could not be ejected. \(last.localizedDescription)" } }
        }
    }
    /// The days there are pictures from, newest first.
    static func days(_ l: [MediaItem]) -> [(day: Double, count: Int)] {
        Dictionary(grouping: l) { ($0.date / day).rounded(.down) * day }.map { ($0.key, $0.value.count) }.sorted { $0.day > $1.day }
    }
    func only(_ day: Double) { from = Date(timeIntervalSince1970: day); to = from }
    func everyDay() { guard let a = everything.first, let b = everything.last else { return }; from = Date(timeIntervalSince1970: a.date); to = Date(timeIntervalSince1970: b.date) }
    func isOnly(_ day: Double) -> Bool { let d = { (x: Date) in (x.timeIntervalSince1970 / Self.day).rounded(.down) * Self.day }; return d(from) == day && d(to) == day }

    /// A film is on screen whose pictures are in another folder: that one is opened behind it.
    func followFilm(_ p: Project) {
        guard !Self.testing || CommandLine.arguments.contains("--follow"), let q = Place.of(p), q.catalogue != here?.catalogue, busy == nil, exporting == nil else { return }
        go(to: q, keeping: true)
    }

    func rename(_ p: Place, _ name: String) { NASConfig.note(p.catalogue) { $0.name = name.trimmingCharacters(in: .whitespaces) }; loadPlaces() }
    /// Klatka forgets the folder. The photos stay where they are, the catalogue goes to the Trash.
    func remove(_ p: Place) { do { try NASConfig.remove(p); NASPool.forget(); loadPlaces() } catch { self.error = "\(error)" } }

    /// Copies were deleted: what the film on screen needs comes back.
    func refetch() { player.upgraded(); fetchOriginals() }
    func forgetSong(_ u: URL) { if music == u { music = nil }; loadSongs() }
    func songTitle(_ path: String) -> String { let n = SongName(URL(fileURLWithPath: path)); return n.artist.isEmpty ? n.title : "\(n.title), \(n.artist)" }

    // MARK: New files

    /// Asks the folder what changed. Folders that look the same as last time are not even listed, so this takes about as long as connecting.
    func lookForNew(quiet: Bool = false, all: Bool = false, trust: Bool = false) {
        guard let cat = catalog, indexing == nil else { return }
        if !quiet { indexing = all ? "Listing every folder \(place)…" : "Looking for new files \(place)…" }
        let t = turn, stop = TokenBox(), card = here?.card == true; looking = stop; asked = Date()
        Task.detached(priority: .utility) { [weak self] in
            do {
                let r = try Indexer.run(cat, all: all, trust: trust, progress: { n, k in Task { @MainActor in if self?.turn == t { self?.indexing = "Reading \(n.formatted()) of \(k.formatted()) new files" } } }, cancelled: { stop.stop })
                if stop.stop { return }
                let files = r.changed ? Importer.dedupe(cat.items()) : [], moved = r.moved > 0 ? cat.moved() : [:]
                // files that only moved bring along what was seen in them
                let known = r.moved > 0 ? cat.analyses(Set(r.fresh)) : [:]
                await MainActor.run {
                    guard let self, self.turn == t else { return }
                    self.indexing = nil; self.loadPlaces()
                    self.missing = r.missing; self.analyses.merge(known) { $1 }; if r.changed { self.reloaded(files); if card { self.everyDay() } }
                    if !moved.isEmpty, var p = self.project { let by = Dictionary(files.map { ($0.id, $0) }) { a, _ in a }; if p.follow(moved, { by[$0] }) > 0 { self.replace(p) } }
                    self.status = Self.say(r, self.place)
                    // a holiday's worth is looked at right away, a whole library only when someone asks or a film needs it
                    let new = Set(r.fresh), few = self.everything.filter { new.contains($0.id) && self.analyses[$0.id] == nil }
                    if !few.isEmpty, few.count <= 600 { self.see(few) }
                }
            } catch { await MainActor.run {
                guard let self, self.turn == t else { return }
                self.indexing = nil
                if quiet, !card { self.status = "\(self.here?.title ?? "The folder") can't be reached right now. Everything read so far is here." } else { self.error = "\(error)" }
            } }
        }
    }
    private static func say(_ r: Indexer.Result, _ place: String) -> String {
        if r.missing > 0 { return "\(r.missing.formatted()) files are missing \(place). Is a disk not connected?" }
        var l: [String] = []
        if r.added > 0 { l.append("\(r.added.formatted()) new") }; if r.moved > 0 { l.append("\(r.moved.formatted()) moved") }; if r.gone > 0 { l.append("\(r.gone.formatted()) gone") }
        return l.isEmpty ? "Nothing new \(place), \(r.total.formatted()) files" : l.joined(separator: ", ") + " \(place), \(r.total.formatted()) files"
    }
    /// Someone comes back to Klatka: maybe there are new pictures.
    func cameBack() { if !settling, busy == nil, exporting == nil, catalog != nil, -asked.timeIntervalSinceNow > (here?.card == true ? 5 : 600), here?.there == true { lookForNew(quiet: true) } }

    // MARK: Looking at pictures

    /// Looks at pictures in the background, a few at a time. What is done stays, whenever it ends.
    func see(_ l: [MediaItem]) {
        guard let cat = catalog, !l.isEmpty, seeingNow == nil else { return }
        let t = turn, stop = TokenBox(); sights = stop; seeingNow = (0, l.count)
        Task.detached(priority: .utility) { [weak self] in
            Analyzer.run(l, catalog: cat, workers: 3) { n, k, _ in Task { @MainActor in if self?.turn == t, self?.sights === stop { self?.seeingNow = (n, k) } } } cancelled: { stop.stop }
            let new = cat.analyses(Set(l.map(\.id)))
            await MainActor.run {
                guard let self, self.turn == t else { return }
                self.analyses.merge(new) { $1 }; if self.sights === stop { self.seeingNow = nil }; self.settle()
                if !stop.stop { self.status = "\(new.count.formatted()) new pictures looked at"; self.suggest() }
            }
        }
    }
    func stopSeeing() { sights.stop = true; seeingNow = nil }
    func lookAgain(_ l: [MediaItem]) { catalog?.unsee(l.map(\.id)); for m in l { analyses[m.id] = nil }; settle(); stopSeeing(); see(l) }

    /// Kept out of every film from now on, or let in again.
    func keepOut(_ l: [MediaItem], _ on: Bool) { catalog?.setOut(l.map(\.id), on); if on { out.formUnion(l.map(\.id)) } else { out.subtract(l.map(\.id)) }; settle() }
}

/// The folder that is open, and all the others one click away.
struct PlaceMenu: View {
    @ObservedObject var model: Model
    var body: some View {
        Menu {
            ForEach(model.places.filter { !$0.card || $0.there || $0.catalogue == model.here?.catalogue }) { p in
                Button { model.go(to: p) } label: { if p.catalogue == model.here?.catalogue { Label(p.title, systemImage: "checkmark") } else { Text(p.title) }; Text(p.whereabouts) }
            }
            ForEach(model.offered.filter { v in !model.places.contains { $0.volume?.path == v.path } }, id: \.self) { v in Button { model.use(card: v) } label: { Label(Cards.name(v), systemImage: "sdcard"); Text("Memory card") } }
            Divider()
            Button("Use a Folder Once…") { model.player.pause(); model.pickOnce() }
            Button("Add a Folder…") { model.player.pause(); model.settling = true }
            Button("Look for New Files") { model.lookForNew() }.disabled(model.indexing != nil)
            Button("Manage Folders…") { model.exploring = .folders }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: model.here?.volume != nil && model.here?.card == true ? "sdcard.fill" : model.here?.host.isEmpty ?? true ? "folder.fill" : "externaldrive.fill.badge.wifi").font(.system(size: 14)).foregroundStyle(Ink.amber).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.here?.title ?? "No folder").font(Ink.serif(15)).foregroundStyle(Ink.text).lineLimit(1)
                    Text(model.everything.isEmpty ? "Opening…" : "\(model.everything.count.formatted()) pictures and videos").font(.system(size: 11)).foregroundStyle(Ink.dim).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.dim)
            }.padding(.horizontal, 11).frame(height: 46).background(Ink.well).clipShape(.rect(cornerRadius: 7)).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).help(model.here?.whereabouts ?? "").accessibilityLabel("Folder with photos: \(model.here?.title ?? "none")")
    }
}

/// A card is in the reader, or the one that is open can come out; and what to do when many files are missing.
struct CardNotes: View {
    @ObservedObject var model: Model
    var body: some View {
        ForEach(model.offered, id: \.self) { v in
            note("sdcard", "“\(Cards.name(v))” is connected", "Make a film from what is on it now. Your other photos stay as they are.") { Button("Use This Card") { model.use(card: v) }.disabled(model.busy != nil || model.exporting != nil) }
        }
        if let h = model.here, h.card {
            if model.offline { note("sdcard", "“\(h.title)” is out", "You see the pictures that are still on this Mac, because films use them.") { if let q = model.places.first(where: { !$0.card }) { Button("Back to “\(q.title)”") { model.go(to: q) } } } }
            else if let v = h.volume, model.cards.contains(where: { $0.path == v.path }) {
                note("sdcard.fill", "Only what is on the card", "Pictures you delete from it disappear here too. Films keep their own copies.") { Button("Eject") { model.eject(v) }.disabled(!model.canEject).help(model.canEject ? "Take the card out safely" : "Klatka is still reading from it") }
            }
        }
        if model.missing > 0 {
            note("questionmark.folder", "\(model.missing.formatted()) files are missing", "If a disk isn't connected, they come back with it. If you deleted them, take them off the list.") { Button("They Are Deleted") { model.missing = 0; model.lookForNew(all: true, trust: true) }.disabled(model.indexing != nil) }
        }
    }
    private func note<B: View>(_ icon: String, _ title: String, _ text: String, @ViewBuilder _ b: () -> B) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.system(size: 13)).foregroundStyle(Ink.amber).frame(width: 20)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 12.5, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Text(text).font(.system(size: 11.5)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                b().controlSize(.small).padding(.top, 2)
            }
            Spacer(minLength: 0)
        }.padding(11).background(Ink.well.opacity(0.6)).clipShape(.rect(cornerRadius: 7))
    }
}

/// Days as buttons, when there are only a few of them.
struct DayPicker: View {
    @ObservedObject var model: Model
    var body: some View {
        let l = Model.days(model.everything)
        if l.count > 1, l.count <= 12 {
            VStack(alignment: .leading, spacing: 2) {
                row("All days", model.everything.count, !l.contains { model.isOnly($0.day) }) { model.everyDay() }
                ForEach(l, id: \.day) { d in row(Date(timeIntervalSince1970: d.day).formatted(Date.FormatStyle(timeZone: TimeZone(identifier: "UTC")!).weekday(.abbreviated).day().month(.wide)), d.count, model.isOnly(d.day)) { model.only(d.day) } }
            }
        }
    }
    private func row(_ t: String, _ n: Int, _ on: Bool, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { HStack { Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Ink.amber : Ink.faint); Text(t); Spacer(); Text(n.formatted()).foregroundStyle(Ink.faint) }.font(.system(size: 12)).frame(height: 20).contentShape(.rect) }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}
