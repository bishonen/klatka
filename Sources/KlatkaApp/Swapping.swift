import KlatkaCore
import SwiftUI

extension Opening {
    var icon: String { switch self { case .auto: "wand.and.stars"; case .behind: "person.and.background.dotted"; case .letters: "character"; case .simple: "photo"; case .split: "rectangle.split.1x2.fill"; case .trace: "scribble.variable"; case .beat: "metronome.fill"; case .rewind: "clock.arrow.circlepath" } }
}
extension Ending {
    var icon: String { switch self { case .auto: "wand.and.stars"; case .wall: "square.grid.3x3.fill"; case .prints: "photo.stack"; case .rewind: "clock.arrow.circlepath"; case .simple: "photo" } }
}

/// All beginnings, or all endings. A click changes the film at once and plays that part.
struct Ways: View {
    @ObservedObject var model: Model
    let p: Project, ending: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                if ending { let now = Director.ending(of: p); ForEach(Ending.allCases.filter { $0 != .auto }) { e in way(e.title, e.icon, now == e) { model.finish(e) } } }
                else { let now = Director.opening(of: p); ForEach(Opening.allCases.filter { $0 != .auto }) { o in way(o.title, o.icon, now == o) { model.begin(o) } } }
            }.disabled(model.trying != nil).opacity(model.trying == nil ? 1 : 0.5)
            if let t = model.trying { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text(t).fixedSize(horizontal: false, vertical: true) }.font(.system(size: 11)).foregroundStyle(Ink.dim) }
        }
    }
    private func way(_ t: String, _ icon: String, _ on: Bool, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            HStack(spacing: 7) { Image(systemName: icon).font(.system(size: 13, weight: .medium)).frame(width: 18); Text(t).font(.system(size: 11)).lineLimit(2).multilineTextAlignment(.leading); Spacer(minLength: 0) }
                .foregroundStyle(on ? .black : Ink.text).padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: 36).background(on ? Ink.amber : Ink.well).clipShape(.rect(cornerRadius: 6)).contentShape(.rect)
        }.buttonStyle(.plain).accessibilityLabel(t)
    }
}

/// All, photos or videos.
struct KindPicker: View {
    @Binding var kind: MediaKind?
    var body: some View { Picker("", selection: $kind) { Text("All").tag(MediaKind?.none); Text("Photos").tag(MediaKind?.some(.photo)); Text("Videos").tag(MediaKind?.some(.video)) }.pickerStyle(.segmented).labelsHidden().controlSize(.small) }
}

/// A picture to choose, with its length if it is a video and a sign if the film already has it.
struct Offer: View {
    let item: MediaItem; var at: Double? = nil; var used = false; let pick: (Double?) -> Void
    var body: some View {
        SkimThumb(item: item, start: at, pick: pick).aspectRatio(1.4, contentMode: .fit)
            .overlay(alignment: .bottomTrailing) { if item.kind == .video { Label(clock(item.duration), systemImage: "video.fill").labelStyle(.titleAndIcon).font(Ink.edge(9)).padding(.horizontal, 4).padding(.vertical, 2).background(.black.opacity(0.6)).clipShape(.rect(cornerRadius: 3)).padding(3).allowsHitTesting(false) } }
            .overlay(alignment: .topTrailing) { if used { Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.black).padding(4).background(Ink.amber).clipShape(.circle).padding(3).allowsHitTesting(false) } }
            .clipShape(.rect(cornerRadius: 4))
            .help(item.name + ", " + stamp(item.date) + (used ? ", already in the film" : "") + (item.kind == .video ? ". Move the mouse over it and click at the moment you want." : ""))
    }
}

/// What else could be in this shot, the best first.
struct Replacing: View {
    @ObservedObject var model: Model
    let i: Int, s: Shot
    @State private var kind: MediaKind?
    @State private var fits: [Fit] = []
    @State private var asked = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            KindPicker(kind: $kind)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) { ForEach(fits.prefix(12)) { f in Offer(item: f.item, at: f.at, used: f.used) { model.swap(i, f.item, at: $0) } } }
            if fits.isEmpty { Text(!asked ? "Looking for what fits here" : kind == .video ? "There are no other videos from this time." : "There is nothing else from this time.").font(.system(size: 11)).foregroundStyle(Ink.dim) }
            Button { model.replacing = i } label: { Label("All material…", systemImage: "square.grid.3x3").font(.system(size: 12)).frame(maxWidth: .infinity).frame(height: 28).background(Ink.well).clipShape(.rect(cornerRadius: 6)).contentShape(.rect) }.buttonStyle(.plain).help("Everything you have, sorted by how well it fits here (E)")
        }
        .task(id: "\(s.id) \(s.item.id) \(s.start) \(String(describing: kind)) \(model.items.count)") {
            var f = await model.fits(i, .chapter, kind); if Task.isCancelled { return }
            if f.filter({ $0.score != nil }).count < 8 { let have = Set(f.map(\.id)); f += await model.fits(i, .film, kind).filter { !have.contains($0.id) }; if Task.isCancelled { return } }
            fits = f; asked = true
        }
    }
}

/// The whole material for one shot.
struct AllMaterial: View {
    @ObservedObject var model: Model
    let i: Int
    @State private var scope = Model.Scope.film
    @State private var kind: MediaKind?
    @State private var byDate = false
    @State private var fresh = false
    @State private var words = ""
    @State private var hits: [String: Double]?
    @State private var fits: [Fit] = []
    @State private var busy = true
    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture { model.replacing = nil }
            if let p = model.project, p.shots.indices.contains(i) {
                let s = p.shots[i], c = s.cells[s.hero], l = list
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack { Text("Shot \(i + 1)").font(Ink.serif(22)); Spacer(); Tool("chevron.left", "The shot before") { go(-1, p) }; Tool("chevron.right", "The next shot") { go(1, p) } }
                        Thumb(item: c.item, at: c.item.kind == .video ? c.sourceTime(s.duration * 0.4, s.duration) : nil, focus: CGPoint(x: c.fx, y: c.fy)).aspectRatio(p.aspect, contentMode: .fit).clipShape(.rect(cornerRadius: 5))
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(c.item.kind == .video ? "Video" : "Photo"), on screen for \(String(format: "%.1f", s.duration)) s")
                            Text("\(c.item.name), \(stamp(c.item.date))").foregroundStyle(Ink.dim)
                            if p.chapters.indices.contains(s.chapter) { Text(p.chapters[s.chapter].title).foregroundStyle(Ink.dim) }
                        }.font(.system(size: 12))
                        Text("Click a picture to use it. On a video, move the mouse to the moment you want and click there.").font(.system(size: 11.5)).foregroundStyle(Ink.dim).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                    }.padding(18).frame(width: 270)
                    Rule()
                    VStack(spacing: 0) {
                        HStack(spacing: 12) {
                            Picker("", selection: $scope) { ForEach(Model.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize().help("From this chapter, from the time the film is about, or from the whole folder")
                            KindPicker(kind: $kind).fixedSize()
                            HStack(spacing: 6) { Image(systemName: "magnifyingglass").foregroundStyle(Ink.dim); TextField("Find", text: $words).textFieldStyle(.plain) }.font(.system(size: 12)).padding(.horizontal, 9).frame(height: 26).background(Ink.well).clipShape(.rect(cornerRadius: 6)).frame(minWidth: 110)
                            Picker("", selection: $byDate) { Text("Best first").tag(false); Text("By date").tag(true) }.pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                            Toggle("Only unused", isOn: $fresh).toggleStyle(.checkbox).font(.system(size: 12)).fixedSize()
                            Tool("xmark", "Close (Esc)") { model.replacing = nil }
                        }.padding(.horizontal, 14).frame(height: 48)
                        Rectangle().fill(Ink.line).frame(height: 1)
                        ScrollView {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 138, maximum: 210), spacing: 5)], spacing: 5) { ForEach(l) { f in Offer(item: f.item, at: f.at, used: f.used) { model.swap(i, f.item, at: $0); model.replacing = nil } } }.padding(12)
                            if l.isEmpty { Text(busy ? "Sorting" : "Nothing like that here").foregroundStyle(Ink.dim).padding(.top, 60) }
                        }
                        HStack { Text("\(l.count.formatted()) \(kind == .video ? "videos" : kind == .photo ? "photos" : "photos and videos")"); if busy { ProgressView().controlSize(.mini) }; Spacer(); Image(systemName: "checkmark").foregroundStyle(Ink.amber); Text("already in the film") }.font(.system(size: 11)).foregroundStyle(Ink.dim).padding(.horizontal, 14).frame(height: 28)
                    }
                }.background(Ink.panel).clipShape(.rect(cornerRadius: 12)).padding(36)
            }
        }
        .task(id: "\(i) \(scope) \(model.items.count) \(model.analyses.count)") { busy = true; let f = await model.fits(i, scope, nil); if Task.isCancelled { return }; fits = f; busy = false }
        .task(id: words) {
            let q = words.trimmingCharacters(in: .whitespaces); guard q.count > 1 else { hits = nil; return }
            try? await Task.sleep(for: .milliseconds(250)); if Task.isCancelled { return }
            let h = await Model.find(q, model.analyses); if !Task.isCancelled { hits = h }
        }
    }
    private var list: [Fit] {
        var l = fits.filter { (kind == nil || $0.item.kind == kind) && (!fresh || !$0.used) }
        if let h = hits { l = l.filter { h[$0.id] != nil }; if !byDate { l.sort { h[$0.id]! > h[$1.id]! } } }
        if byDate { l.sort { $0.item.date < $1.item.date } }
        return l
    }
    private func go(_ n: Int, _ p: Project) { let k = i + n; if p.shots.indices.contains(k) { model.selected = k; model.replacing = k } }
}

/// How long a shot lasts, and what happens to the time that becomes free.
struct Lasting: View {
    @ObservedObject var model: Model
    let i: Int, s: Shot, p: Project
    var body: some View {
        let n = p.music?.beats.filter { $0 > s.start - 0.05 && $0 < s.end - 0.05 }.count ?? 0
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                step("minus", "One beat shorter ([)", -1)
                Text(String(format: "%.2f s", s.duration) + (n > 0 ? ", \(n) \(n == 1 ? "beat" : "beats")" : "")).font(.system(size: 12.5, weight: .medium)).monospacedDigit().frame(maxWidth: .infinity)
                step("plus", "One beat longer (])", 1)
            }.padding(3).background(Ink.well).clipShape(.rect(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 5) {
                Text("When it gets shorter").font(.system(size: 11)).foregroundStyle(Ink.dim)
                Picker("", selection: $model.filling) { Text("Add a new picture").tag(true); Text("Stretch the next one").tag(false) }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
            }
            if i < p.shots.count - 1 { Button("Add a picture after it") { model.add(after: i) }.controlSize(.small).help("The one that fits best gets half of this shot's time") }
        }
    }
    private func step(_ icon: String, _ t: String, _ n: Int) -> some View { Tool(icon, t) { model.longer(i, beats: n) }.disabled(model.length(i, beats: n) == nil) }
}

/// The same clip, cut on the beat, a little further on each time.
struct Jumping: View {
    @ObservedObject var model: Model
    let i: Int, s: Shot, p: Project
    var body: some View {
        let r = Director.pieces(p, of: i), n = s.run == nil ? 1 : r.count
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) { ForEach([1, 2, 3, 4, 5, 6], id: \.self) { k in
                Button { model.leap(i, k) } label: { Text(k == 1 ? "Off" : "\(k)").font(.system(size: 12, weight: .medium)).foregroundStyle(n == k ? .black : Ink.text).frame(maxWidth: .infinity).frame(height: 28).background(n == k ? Ink.amber : Ink.well).clipShape(.rect(cornerRadius: 5)).contentShape(.rect) }
                    .buttonStyle(.plain).help(k == 1 ? "One continuous shot" : "\(k) pieces, cut on the beat").accessibilityLabel(k == 1 ? "No jump cuts" : "\(k) pieces")
            } }
            HStack {
                Text("Jumps ahead").font(.system(size: 12)).foregroundStyle(Ink.dim)
                Picker("", selection: Binding(get: { model.ahead ?? 0 }, set: { model.ahead = $0 == 0 ? nil : $0; if n > 1 { model.leap(i, n) } })) { Text("Auto").tag(0.0); Text("1 s").tag(1.0); Text("2 s").tag(2.0); Text("3 s").tag(3.0); Text("5 s").tag(5.0) }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
            }
            if n > 1 { Text("Piece \(i - r.lowerBound + 1) of \(n)").font(.system(size: 11)).foregroundStyle(Ink.dim) }
        }
    }
}
