import KlatkaCore
import SwiftUI

/// Folders with photos: every one that was ever open stays on the list, together with everything seen in it.
extension Model {
    func loadPlaces() { let c = NASConfig.load(); places = c.places; here = c.root.isEmpty ? nil : c.here; place = c.place }

    /// Opens another folder. Nothing is scanned again: its catalogue is as it was, and only what is new since then is read.
    func go(to p: Place, keeping film: Bool = false) {
        guard p.catalogue != here?.catalogue else { return }
        guard busy == nil, exporting == nil else { error = "Klatka is still working on a film. Change the folder when that is done."; return }
        stopWork()
        if !film { close() }
        var c = NASConfig.load().at(p)
        do { try c.save() } catch { self.error = "\(error.localizedDescription)"; return }
        NASPool.forget()
        clearLibrary(); start()
    }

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
    func lookForNew(quiet: Bool = false, all: Bool = false) {
        guard let cat = catalog, indexing == nil else { return }
        if !quiet { indexing = all ? "Listing every folder \(place)…" : "Looking for new files \(place)…" }
        let t = turn, stop = TokenBox(); looking = stop; asked = Date()
        Task.detached(priority: .utility) { [weak self] in
            do {
                let r = try Indexer.run(cat, all: all, progress: { n, k in Task { @MainActor in if self?.turn == t { self?.indexing = "Reading \(n.formatted()) of \(k.formatted()) new files" } } }, cancelled: { stop.stop })
                if stop.stop { return }
                let files = r.changed ? Importer.dedupe(cat.items()) : [], moved = r.moved > 0 ? cat.moved() : [:]
                // files that only moved bring along what was seen in them
                let known = r.moved > 0 ? cat.analyses(Set(r.fresh)) : [:]
                await MainActor.run {
                    guard let self, self.turn == t else { return }
                    self.indexing = nil; self.loadPlaces()
                    self.analyses.merge(known) { $1 }; if r.changed { self.reloaded(files) }
                    if !moved.isEmpty, var p = self.project { let by = Dictionary(files.map { ($0.id, $0) }) { a, _ in a }; if p.follow(moved, { by[$0] }) > 0 { self.replace(p) } }
                    self.status = Self.say(r, self.place)
                    // a holiday's worth is looked at right away, a whole library only when someone asks or a film needs it
                    let new = Set(r.fresh), few = self.everything.filter { new.contains($0.id) && self.analyses[$0.id] == nil }
                    if !few.isEmpty, few.count <= 600 { self.see(few) }
                }
            } catch { await MainActor.run {
                guard let self, self.turn == t else { return }
                self.indexing = nil
                if quiet { self.status = "\(self.here?.title ?? "The folder") can't be reached right now. Everything read so far is here." } else { self.error = "\(error)" }
            } }
        }
    }
    private static func say(_ r: Indexer.Result, _ place: String) -> String {
        if r.missing > 0 { return "\(r.missing.formatted()) files are missing \(place). Is a disk not connected? Klatka keeps them on its list." }
        var l: [String] = []
        if r.added > 0 { l.append("\(r.added.formatted()) new") }; if r.moved > 0 { l.append("\(r.moved.formatted()) moved") }; if r.gone > 0 { l.append("\(r.gone.formatted()) gone") }
        return l.isEmpty ? "Nothing new \(place), \(r.total.formatted()) files" : l.joined(separator: ", ") + " \(place), \(r.total.formatted()) files"
    }
    /// Someone comes back to Klatka: maybe there are new pictures.
    func cameBack() { if !settling, busy == nil, exporting == nil, catalog != nil, -asked.timeIntervalSinceNow > 600 { lookForNew(quiet: true) } }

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
                if !stop.stop { self.status = "\(new.count.formatted()) new pictures looked at" }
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
            ForEach(model.places) { p in
                Button { model.go(to: p) } label: { if p.catalogue == model.here?.catalogue { Label(p.title, systemImage: "checkmark") } else { Text(p.title) }; Text(p.whereabouts) }
            }
            Divider()
            Button("Add a Folder…") { model.player.pause(); model.settling = true }
            Button("Look for New Files") { model.lookForNew() }.disabled(model.indexing != nil)
            Button("Manage Folders…") { model.exploring = .folders }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: model.here?.host.isEmpty ?? true ? "folder.fill" : "externaldrive.fill.badge.wifi").font(.system(size: 14)).foregroundStyle(Ink.amber).frame(width: 20)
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
