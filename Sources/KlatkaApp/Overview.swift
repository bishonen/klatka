import KlatkaCore
import SwiftUI

/// The film on one line: what is a photo, what is a video, and how the song goes.
struct Overview: View {
    @ObservedObject var model: Model
    let p: Project; let jump: (Int) -> Void
    var body: some View {
        GeometryReader { g in
            let k = g.size.width / max(0.1, p.duration)
            Canvas { c, size in
                let h = size.height, foot = 22.0, top = 18.0, mid = h - foot - 8
                if let m = p.music, !m.waveform.isEmpty {
                    let n = Int(size.width / 3), peak = max(0.05, Double(m.waveform.max() ?? 1))
                    for i in 0..<n { let a = min(m.waveform.count - 1, Int(Double(i) * 3 / k * 20)), z = min(m.waveform.count, max(a + 1, Int(Double(i + 1) * 3 / k * 20))), v = Double(m.waveform[a..<z].max() ?? 0) / peak, y = max(1, pow(v, 1.7) * (mid - top)); c.fill(Path(CGRect(x: Double(i) * 3, y: mid - y, width: 2, height: y)), with: .color(Color(white: 0.34))) }
                }
                for (i, s) in p.shots.enumerated() {
                    let on = model.chosen.contains(i), r = CGRect(x: s.start * k + 0.5, y: h - foot, width: max(1, s.duration * k - 1), height: foot - 4), a = model.shows(s) ? 1.0 : 0.22
                    c.fill(Path(roundedRect: r, cornerRadius: 2), with: .color((s.film ? Ink.amber : Color(white: 0.62)).opacity(a * (on ? 1 : 0.75))))
                    if on { c.stroke(Path(roundedRect: r.insetBy(dx: -0.5, dy: -1.5), cornerRadius: 2), with: .color(.white), lineWidth: 1.5) }
                }
                for ch in p.chapters where ch.to > ch.from {
                    let x = ch.from * k; c.fill(Path(CGRect(x: x, y: 0, width: 1, height: h - foot)), with: .color(Ink.line))
                    var t = c; t.clip(to: Path(CGRect(x: x, y: 0, width: (ch.to - ch.from) * k - 6, height: 16))); t.draw(Text(ch.title).font(Ink.serif(12)).foregroundStyle(Ink.text), at: CGPoint(x: x + 6, y: 0), anchor: .topLeading)
                }
            }
            .overlay(alignment: .topLeading) { Needle(player: model.player, k: k) }
            .contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in model.player.seek(min(p.duration - 0.03, max(0, v.location.x / k))) }.onEnded { v in if let i = p.shotIndex(at: min(p.duration - 0.03, max(0, v.location.x / k))) { model.select(i); jump(i) } })
        }
    }
    private struct Needle: View {
        @ObservedObject var player: Player; let k: Double
        var body: some View { Rectangle().fill(.white).frame(width: 1.5).offset(x: player.time * k - 0.75).allowsHitTesting(false) }
    }
}

extension Shot {
    /// Whether its main picture is a video.
    var film: Bool { cells[hero].item.kind == .video }
}
extension Project {
    var videoCount: Int { shots.filter(\.film).count }
    /// For instance “17 photos, 12 videos”.
    var mix: String { Self.mix(shots.count - videoCount, videoCount) }
    static func mix(_ f: Int, _ v: Int) -> String { "\(f) \(f == 1 ? "photo" : "photos"), \(v) \(v == 1 ? "video" : "videos")" }
}

/// Play, stop and the time, below the small picture of the storyboard.
struct MiniTransport: View {
    @ObservedObject var model: Model
    @ObservedObject var player: Player
    var body: some View {
        HStack(spacing: 4) {
            Button { player.toggle() } label: { Group { if player.waiting { ProgressView().controlSize(.small) } else { Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.system(size: 15)) } }.frame(width: 32, height: 26).contentShape(.rect) }.buttonStyle(.plain).help("Play (Space)").accessibilityLabel("Play")
            Text("\(clock(player.time)) of \(clock(model.project?.duration ?? 0))").font(Ink.edge(11)).foregroundStyle(Ink.dim)
            Spacer()
            Tool("repeat", "Repeat this shot (/)", on: player.loop != nil, size: 12) { model.toggleLoop() }
            Tool("arrow.up.left.and.arrow.down.right", "Open in the film editor (⌘3)", size: 12) { model.mode = .film }
        }
    }
}
