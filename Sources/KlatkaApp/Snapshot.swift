import AppKit
import KlatkaCore

/// Developer aid: `Klatka --snapshot out.png --after 8 [--open film.klatka] [--select 12] [--time 20]` photographs its own window and quits.
@MainActor enum Snapshot {
    static func value(_ n: String) -> String? { let a = CommandLine.arguments; guard let i = a.firstIndex(of: n), i + 1 < a.count else { return nil }; return a[i + 1] }
    static func arm(_ m: Model) {
        guard let out = value("--snapshot") else { return }
        m.player.muted = true
        let after = Double(value("--after") ?? "6") ?? 6
        DispatchQueue.main.asyncAfter(deadline: .now() + after * 0.6) {
            if let t = value("--time").flatMap(Double.init) { m.player.seek(t) }
            if let s = value("--select").flatMap(Int.init) { m.selected = s }
            if let q = value("--search") { m.query = q }
            if let x = value("--mode") { m.mode = x == "board" ? .board : x == "material" ? .material : .film }
            if let k = value("--title").flatMap(Int.init), let p = m.project, p.titles.indices.contains(k) { m.titleID = p.titles[k].id; m.player.seek(p.titles[k].start + 1.6) }
            if let k = value("--trim").flatMap(Int.init), let p = m.project { m.trim = .init(slip: false, shot: k, was: p.shots[k].start - 0.47, now: p.shots[k].start, beat: true) }
            if let z = value("--zoom").flatMap(Double.init) { m.zoom = z }
            if let k = value("--many").flatMap(Int.init), let i = m.selected { m.select(i + k, extend: true) }
            if CommandLine.arguments.contains("--help") { m.help = true }
            if CommandLine.arguments.contains("--replace") { m.replacing = m.selected ?? 5 }
            if let o = value("--only").flatMap(Model.Only.init) { m.only = o }
            if let x = value("--explore").flatMap(Model.Page.init) { m.exploring = x }
            if let h = value("--export").flatMap(Int.init) { m.exportHeight = h; m.choosingExport = true }
            if value("--music") != nil { m.browse = m.mode == .material ? .next : .film; m.listener.muted = true; DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { if value("--music") == "web" { if let t = m.tracks.dropFirst(2).first, let u = URL(string: t.url) { m.listener.play(u, from: 50, length: t.seconds) } } else if m.songs.count > 3 { m.listener.play(m.songs[3], from: 61) } } }
            if CommandLine.arguments.contains("--play") { m.player.play() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + after) {
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil }) else { exit(2) }
            // draws the window's own views, so it also works while the screen is locked
            guard let v = w.contentView?.superview ?? w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(3) }
            v.layoutSubtreeIfNeeded()
            v.cacheDisplay(in: v.bounds, to: rep)
            if m.trim == nil, !m.help, !m.choosingExport, m.replacing == nil, m.mode != .material, let f = m.player.view, let img = f.still() {
                // Metal content isn't part of the cached picture: put the current frame where the viewer is
                let r = f.convert(f.bounds, to: v), a = CGFloat(img.width) / CGFloat(img.height), k = min(r.width / a, r.height)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                NSGraphicsContext.current?.cgContext.draw(img, in: CGRect(x: r.midX - k * a / 2, y: (v.isFlipped ? v.bounds.height - r.midY : r.midY) - k / 2, width: k * a, height: k))
                NSGraphicsContext.restoreGraphicsState()
            }
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
            print("snapshot \(rep.pixelsWide)x\(rep.pixelsHigh) playing=\(m.player.playing) t=\(m.player.now) suggestions=\(m.suggestions.count) shown=\(m.shown.count)"); exit(0)
        }
    }

    // --- version 3.4: memory cards. A script outside plugs in a disk image and changes what is on it (scripts/test-cards.sh)
    static func cards(_ m: Model) async {
        var bad = 0; let signals = value("--signals") ?? "/tmp"
        func until(_ s: Double, _ f: () -> Bool) async { let t = Date(); while !f(), -t.timeIntervalSinceNow < s { try? await Task.sleep(for: .milliseconds(50)) } }
        func say(_ w: String, _ ok: Bool) { print((ok ? "ok   " : "FAIL ") + w); if !ok { bad += 1 } }
        func ask(_ w: String) async { print("DO \(w)"); let f = signals + "/" + w; await until(40) { FileManager.default.fileExists(atPath: f) } }
        let home = m.here!
        await until(20) { !m.everything.isEmpty && m.indexing == nil }; let usual = m.everything.count
        say("starts with the usual folder, no card offered", !home.card && m.offered.isEmpty && usual > 0)
        await ask("insert"); await until(10) { !m.offered.isEmpty }; say("the card is noticed", m.offered.count == 1)
        guard let v = m.offered.first else { print("FAILED"); exit(1) }
        m.use(card: v); await until(40) { !m.everything.isEmpty && m.indexing == nil }
        let old = Set(m.everything.map(\.id)), name = "DSC_0710.JPG", was = m.everything.first { $0.name == name }?.id
        say("“\(m.here?.title ?? "")” is open: \(old.count) files, \(Model.days(m.everything).count) days, \(m.albums.count) folders", m.here?.card == true && old.count == 620 && m.shown.count == 620)
        let d = Model.days(m.everything)[0]; m.only(d.day); say("one day chosen: \(m.shown.count) files", m.shown.count == d.count && d.count < 620); m.everyDay(); say("and all of them again", m.shown.count == 620)
        await ask("refill"); m.lookForNew(); await until(40) { m.indexing == nil && m.everything.count < 620 }
        say("emptied and filled again: \(m.everything.count) files, \(old.intersection(m.everything.map(\.id)).count) old ones", m.everything.count == 16 && old.isDisjoint(with: m.everything.map(\.id)) && m.shown.count == 16)
        let twin = m.everything.first { $0.name == name }; say("a new picture with an old name is a new picture", twin != nil && was != nil && twin!.id != was)
        await until(60) { m.seeingNow == nil && m.everything.allSatisfy { m.analyses[$0.id] != nil } }; say("looked at by themselves", m.everything.allSatisfy { m.analyses[$0.id] != nil })
        m.music = m.songs.first { $0.lastPathComponent.contains("Quiet") }; m.wholeSong = false; m.seconds = 30; m.brief.title = "Card"; m.make(); await until(60) { m.project != nil && m.busy == nil }
        guard let p = m.project else { print("FAIL no film: \(m.error ?? "")"); exit(1) }
        say("the song begins where it can be heard: at \(String(format: "%.1f", p.musicEdits[0].sourceStart)) s", abs(p.musicEdits[0].sourceStart - 7.9) < 0.3)
        let sound = try? Mixer.mix(p, final: false); say("the first second of the film has music", (sound?[0].prefix(48000).map(abs).max() ?? 0) > 0.05)
        await until(60) { m.originals == nil && m.safe != nil }; say("\(m.safe ?? "nothing said")", m.safe?.contains("can come out") == true)
        try? p.save(Catalog.support.appendingPathComponent("Films/Card.klatka")); let own = Set(p.shots.flatMap { $0.cells.map(\.item.id) }); say("its pictures are protected", own.isSubset(of: Cards.kept()))
        Storage.clear(kinds: ["originals"]); say("deleting the originals leaves them alone", own.isSubset(of: Cards.here()))
        await until(30) { m.canEject }; m.eject(v); await until(20) { m.offline }; say("ejected: the film stays, \(m.items.count) pictures are left to choose from", m.project != nil && m.offline && !m.items.isEmpty && Set(m.items.map(\.id)).isSubset(of: Cards.here()))
        let lost = AssetStore.fetchAll(p, progress: { _, _ in }); say("every original is still there without the card", lost.isEmpty)
        await ask("again"); await until(20) { !m.offline && m.indexing == nil }; say("plugged in again: everything is back", !m.offline && m.items.count >= 15)
        await ask("wipe"); m.lookForNew(); await until(20) { m.indexing == nil && m.everything.count == 1 }; let left = m.stock(.film).count
        say("the card is emptied again, the film keeps its \(left - 1) pictures to choose from", m.everything.count == 1 && left == own.count + 1)
        m.another(); await until(60) { m.busy == nil && m.project?.shots.isEmpty == false }; say("and can be cut again from them \(m.error ?? "")", m.error == nil)
        m.close(); await until(30) { m.canEject }; m.eject(v); await until(20) { m.here?.catalogue == home.catalogue && !m.everything.isEmpty }; say("without a film, taking it out leads back to the usual folder\(m.here?.catalogue == home.catalogue ? "" : ": \(m.error ?? "no error"), offline \(m.offline), still there \(m.here?.there ?? false), \(m.status)")", m.here?.catalogue == home.catalogue && m.everything.count == usual && m.offered.isEmpty)
        await ask("empty"); m.lookForNew(); await until(20) { m.indexing == nil && m.missing > 0 }; say("many files missing from a normal folder: \(m.missing), nothing is forgotten", m.missing > 500 && m.everything.count == usual)
        m.missing = 0; m.lookForNew(all: true, trust: true); await until(20) { m.indexing == nil && m.everything.count < usual }; say("someone says they are deleted: \(m.everything.count) left", m.everything.count == 8 && m.missing == 0)
        print(bad == 0 ? "ALL OK" : "\(bad) FAILED"); try? FileManager.default.removeItem(at: Model.filmFolder); exit(bad == 0 ? 0 : 1)
    }

    /// `Klatka --exercise`: runs every edit on the open film and checks that it stays whole.
    static func exercise(_ m: Model) {
        guard CommandLine.arguments.contains("--exercise") else { return }
        m.player.muted = true
        setvbuf(stdout, nil, _IOLBF, 0)
        var bad = 0
        func check(_ what: String, _ ok: Bool = true) {
            guard let p = m.project else { print("FAIL \(what): no film"); bad += 1; return }
            var whole = abs(p.shots[0].start) < 0.001
            for (a, b) in zip(p.shots, p.shots.dropFirst()) where abs(a.end - b.start) > 0.002 { whole = false }
            for s in p.shots where s.duration < 0.2 || s.cells.isEmpty { whole = false }
            let good = ok && whole
            print((good ? "ok   " : "FAIL ") + what + "  [\(p.shots.count) shots, \(String(format: "%.2f", p.duration)) s\(whole ? "" : ", GAPS")]"); if !good { bad += 1 }
        }
        /// Waits for something that happens in the background, but not forever.
        @MainActor func until(_ s: Double = 8, _ f: () -> Bool) async { let t = Date(); while !f(), -t.timeIntervalSinceNow < s { try? await Task.sleep(for: .milliseconds(50)) } }
        Task { @MainActor in
            if CommandLine.arguments.contains("--cards") { await cards(m); return }
            while m.project == nil || m.items.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            let n = m.project!.shots.count, len = m.project!.duration
            if let other = value("--sound") {
                // a second film with other music replaces the first while it plays: what is heard, moment by moment?
                final class Tape: @unchecked Sendable { let l = NSLock(); var v: [Float] = []; func add(_ x: [Float]) { l.lock(); v += x; l.unlock() } }
                print("     start"); let tape = Tape(), a = m.project!, b = try! Project.load(URL(fileURLWithPath: other))
                let ma = try! await Task.detached { try Mixer.mix(a, final: false)[0] }.value, mb = try! await Task.detached { try Mixer.mix(b, final: false)[0] }.value
                print("     both mixed"); let w0 = Date(); await until(60) { m.player.ready }; print("     player ready after \(-w0.timeIntervalSinceNow) s")
                m.player.record { tape.add($0) }
                m.player.seek(40); m.player.play(); await until(5) { m.player.playing }; try? await Task.sleep(for: .seconds(2))
                m.open(URL(fileURLWithPath: other)); m.player.seek(20); m.player.play(); try? await Task.sleep(for: .seconds(8)); m.player.pause()
                // compared outside: raw samples of what was heard and of both soundtracks
                let dir = URL(fileURLWithPath: value("--tape") ?? NSTemporaryDirectory())
                func put(_ v: [Float], _ n: String) { v.withUnsafeBytes { try? Data($0).write(to: dir.appendingPathComponent(n)) } }
                put(tape.v, "heard.f32"); put(ma, "old.f32"); put(mb, "new.f32"); check("recorded \(tape.v.count / 48000) s", tape.v.count > 48000 * 5)
                print(bad == 0 ? "ALL OK" : "\(bad) FAILED"); try? FileManager.default.removeItem(at: Model.filmFolder); exit(bad == 0 ? 0 : 1)
            }
            if CommandLine.arguments.contains("--mouse") {
                // the same gestures a hand makes, sent through the window like real ones
                NSApp.activate(ignoringOtherApps: true); m.mode = .film
                @MainActor func strip(_ v: NSView?) -> StripView? { guard let v else { return nil }; if let s = v as? StripView { return s }; for x in v.subviews { if let s = strip(x) { return s } }; return nil }
                await until { NSApp.windows.contains { strip($0.contentView) != nil } }
                guard let w = NSApp.windows.first(where: { strip($0.contentView) != nil }), let v = strip(w.contentView) else { print("FAIL no timeline on screen"); exit(1) }
                w.makeKeyAndOrderFront(nil); m.library = true; m.zoom = 60; m.player.seek(12); try? await Task.sleep(for: .seconds(1.5))
                let ch = v.convert(NSPoint(x: v.visibleRect.midX, y: v.midStrip), to: nil), under = w.contentView?.superview?.hitTest(ch)
                check("nothing covers the timeline", under === v)
                print("     active \(NSApp.isActive), key window \(w.isKeyWindow), visible \(w.occlusionState.contains(.visible))")
                @MainActor func ev(_ t: NSEvent.EventType, _ q: NSPoint, _ f: NSEvent.ModifierFlags = [], _ c: Int = 1) { let e = NSEvent.mouseEvent(with: t, location: v.convert(q, to: nil), modifierFlags: f, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: c, pressure: 1)!; if t == .mouseMoved { v.mouseMoved(with: e) } else { w.sendEvent(e) } }
                @MainActor func rest(_ ms: Int = 40) async { try? await Task.sleep(for: .milliseconds(ms)) }
                @MainActor func drag(_ a: NSPoint, _ b: NSPoint, _ f: NSEvent.ModifierFlags = [], during: (() -> Void)? = nil) async {
                    ev(.leftMouseDown, a, f); await rest()
                    for k in 1...6 { ev(.leftMouseDragged, NSPoint(x: a.x + (b.x - a.x) * Double(k) / 6, y: a.y + (b.y - a.y) * Double(k) / 6), f); await rest(25) }
                    during?(); ev(.leftMouseUp, b, f); await rest(120)
                }
                @MainActor func key(_ c: String, _ k: UInt16, _ f: NSEvent.ModifierFlags = []) async { let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: f, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: k)!; check("key \(k) is used", Keys.handle(e, m) == nil); await rest(120) }
                @MainActor func at(_ t: Double, _ y: Double? = nil) -> NSPoint { NSPoint(x: v.place(of: t), y: y ?? v.midStrip) }
                let full = m.project!.shots.indices.filter { m.project!.shots[$0].layout == .full && m.project!.shots[$0].start > 11 && m.project!.shots[$0].end < 24 && m.project!.shots[$0].duration > 1.2 }
                let i = full[0]; var p = m.project!; let sh = p.shots[i]; @MainActor func low(_ s: Shot, _ u: Double) -> NSPoint { at(s.start + s.duration * u, v.midStrip + 24) }
                ev(.leftMouseDown, low(sh, 0.5)); await rest(); ev(.leftMouseUp, low(sh, 0.5)); await rest(150)
                check("click chooses a shot and moves the playhead", m.selected == i && abs(m.player.now - (sh.start + sh.duration * 0.5)) < 0.1)
                var two = false
                await drag(at(sh.start, v.midStrip + 24), at(sh.start + 0.6, v.midStrip + 24), .shift) { two = m.trim != nil }
                p = m.project!; let onBeat = p.music!.beats.map { abs($0 - p.shots[i].start) }.min()!
                check("⇧ drag a cut: two-up shown, lands on a beat (\(String(format: "%.2f → %.2f", sh.start, p.shots[i].start)))", two && m.trim == nil && abs(p.shots[i].start - sh.start) > 0.2 && onBeat < 0.03); m.undoLast()
                await drag(at(sh.start, v.midStrip + 24), at(sh.start + 0.33, v.midStrip + 24), .option)
                check("drag a cut freely with ⌥ (\(String(format: "%.2f → %.2f", sh.start, m.project!.shots[i].start)))", abs(m.project!.shots[i].start - sh.start - 0.33) < 0.06); m.undoLast()
                p = m.project!; m.filling = true; await drag(at(sh.start, v.midStrip + 24), at(sh.start + 0.75, v.midStrip + 24)); var q = m.project!
                check("a shot made shorter at its beginning makes room for a new picture", q.shots.count == p.shots.count + 1 && abs(q.shots[i - 1].duration - p.shots[i - 1].duration) < 0.001 && !p.shots.contains { $0.item.id == q.shots[i].item.id } && q.shots[i + 1].item.id == p.shots[i].item.id); m.undoLast()
                await drag(NSPoint(x: v.place(of: sh.end) - 2, y: v.midStrip + 24), at(sh.end - 0.75, v.midStrip + 24)); q = m.project!
                check("and at its end", q.shots.count == p.shots.count + 1 && q.shots[i].item.id == p.shots[i].item.id && q.shots[i].duration < sh.duration - 0.3 && abs(q.shots[i + 2].duration - p.shots[i + 1].duration) < 0.001); m.undoLast()
                check("one undo per drag", abs(m.project!.shots[i].start - sh.start) < 0.001)
                p = m.project!; let id = p.shots[i].item.id
                if let g = full.first(where: { $0 > i + 1 }) {
                    await drag(low(p.shots[i], 0.5), low(p.shots[g], 0.5)); check("drag a shot elsewhere", m.project!.shots[g].item.id == id); m.undoLast()
                } else { print("skip  no second full shot in view to drag to") }
                if let f = full.first(where: { let s = m.project!.shots[$0]; return s.item.kind == .video && s.item.duration > s.duration * 2 + 3 && s.cells[0].sourceIn > 1.2 }) {
                    let s0 = m.project!.shots[f]; await drag(low(s0, 0.3), NSPoint(x: low(s0, 0.3).x + 40, y: low(s0, 0.3).y), .option)
                    check("⌥ drag shows another part of the video", m.project!.shots[f].cells[0].sourceIn < s0.cells[0].sourceIn - 0.1 && m.project!.shots[f].start == s0.start); m.undoLast()
                } else { print("skip  no suitable video in view for ⌥ drag") }
                m.selected = nil; ev(.leftMouseDown, low(m.project!.shots[i], 0.5)); await rest(); ev(.leftMouseUp, low(m.project!.shots[i], 0.5)); await rest(400)
                ev(.leftMouseDown, low(m.project!.shots[i + 3], 0.5), .shift); await rest(); ev(.leftMouseUp, low(m.project!.shots[i + 3], 0.5), .shift); await rest(150)
                check("⇧ click chooses four", m.chosen == Set(i...i + 3))
                let ti = m.project!.titles.first { $0.start > 9 }!; let ty = v.midTitle
                await drag(at(ti.start + ti.duration / 2, ty), at(ti.start + ti.duration / 2 + 0.7, ty), .option)
                check("drag a title", abs(m.project!.titles.first { $0.id == ti.id }!.start - ti.start - 0.7) < 0.06 && m.titleID == ti.id); m.undoLast()
                m.titleID = nil; m.selected = nil; m.skimming = true; m.player.seek(12); await rest(200)
                ev(.mouseMoved, at(15.2)); await rest(150); let sk = m.player.skim; check("skimming follows the mouse", sk.map { abs($0 - 15.2) < 0.05 } == true && abs(m.player.now - 12) < 0.05); m.player.skim = nil
                // keys
                w.makeFirstResponder(nil); await key(" ", 49); await until { m.player.playing }; check("space plays", m.player.playing); await key(" ", 49); check("space stops", !m.player.playing)
                m.player.seek(12); let t0 = m.player.now; await key("\u{F703}", 124); check("→ one frame", abs(m.player.now - t0 - 1 / m.project!.fps) < 0.005)
                await key("\u{F701}", 125); let sel = m.selected; check("↓ next cut", sel != nil && abs(m.player.now - m.project!.shots[sel!].start) < 0.02)
                let was = m.project!.shots[sel!].item.id; await key("r", 15); check("R next picture", m.project!.shots[sel!].item.id != was); await key("R", 15, .shift); check("⇧R picture before", m.project!.shots[sel!].item.id == was)
                let c0 = m.project!.shots.count; await key("\u{7F}", 51); check("⌫ removes", m.project!.shots.count == c0 - 1); m.undoLast()
                await key("?", 44, .shift); let hp = m.help; await key("\u{1B}", 53); check("? opens the help, esc closes it", hp && !m.help)
                m.choosingExport = true; await key("\u{1B}", 53); check("esc closes the export panel", !m.choosingExport)
                let own = m.project!
                for r in Exporter.rates {
                    let q = own.sized(720, fps: r), pairs = zip(q.shots, q.shots.dropFirst())
                    let whole = pairs.allSatisfy { abs($0.end - $1.start) < 1e-6 && $0.duration > 0 } && abs(q.duration - own.duration) < 1e-6 && q.shots.count == own.shots.count
                    let near = zip(q.shots, own.shots).allSatisfy { abs($0.start - $1.start) <= 0.5 / r + 1e-6 }, on = r == own.fps || q.shots.dropFirst().allSatisfy { abs(($0.start * r).rounded() - $0.start * r) < 1e-6 }
                    check("export at \(Int(r)) fps: no gaps, cuts on whole frames", whole && near && on && min(q.width, q.height) == 720 && q.width % 2 == 0)
                }
                m.mode = .board; await rest(500); m.player.seek(60); await key(" ", 49); await until { m.player.playing }; check("space in the storyboard plays the film there", m.mode == .board && m.player.playing); m.player.pause(); await until(15) { m.player.view?.ready(at: m.player.now) == true }; check("with a picture", m.player.view?.window != nil && m.player.view?.ready(at: m.player.now) == true)
                m.select(6); await key("e", 14); let ex = m.replacing == 6; await rest(300); await key("\u{1B}", 53); check("E shows all material, esc closes it", ex && m.replacing == nil && m.selected == 6)
                m.mode = .film; await rest(500)
                await until(8) { m.player.view?.ready(at: m.player.now) == true }; check("the picture is there after coming back", m.player.view?.window != nil && m.player.view?.ready(at: m.player.now) == true)
                await key("f", 3); let th = m.theatre; await key("\u{1B}", 53); check("F shows only the picture, esc brings the editor back", th && !m.theatre)
                print(bad == 0 ? "ALL OK" : "\(bad) FAILED"); try? FileManager.default.removeItem(at: Model.filmFolder); exit(bad == 0 ? 0 : 1)
            }
            check("open")
            let i = m.project!.shots.indices.first { m.project!.shots[$0].layout == .full && m.project!.bench.indices.contains(m.project!.shots[$0].chapter) && !m.project!.bench[m.project!.shots[$0].chapter].isEmpty && $0 > 5 }!
            let other = m.project!.bench[m.project!.shots[i].chapter][0]
            let tenth = m.project!.shots[10].item.id
            m.swap(i, other); check("swap", m.project!.shots[i].item.id == other.id && m.project!.duration == len)
            let a = m.project!.shots[10].item.id, b = m.project!.shots[14].item.id
            m.exchange(10, 14); check("reorder", m.project!.shots[10].item.id == b && m.project!.shots[14].item.id == a)
            let s = m.project!.shots[7]; m.mark(); m.moveCut(7, to: s.start + 0.8)
            let x = m.project!.shots[7].start, near = m.project!.music!.beats.map { abs($0 - x) }.min()!
            check("move a cut (\(String(format: "%.2f → %.2f", s.start, x)))", x != s.start && near < 0.02)
            let big = m.project!.shots.indices.filter { m.project!.shots[$0].layout == .full }.max { m.project!.shots[$0].duration < m.project!.shots[$1].duration }!
            m.split(at: m.project!.shots[big].start + m.project!.shots[big].duration / 2); check("split", m.project!.shots.count == n + 1)
            m.remove(20); check("remove", m.project!.shots.count == n && abs(m.project!.duration - len) < 0.01)
            for _ in 0..<5 { m.undoLast() }; check("undo ×5", m.project!.shots.count == n && m.project!.shots[10].item.id == tenth)
            m.redoLast(); check("redo", m.project!.shots[i].item.id == other.id)
            // --- version 2.0
            if CommandLine.arguments.contains("--tricks") {
                m.listener.muted = true; m.saveNow()
                let plain = m.project!.shots.indices.filter { let s = m.project!.shots[$0]; return $0 > 8 && $0 < n - 8 && s.layout == .full && s.duration > 1.5 }
                for l in [ShotLayout.quad, .prints, .gallery] {
                    let was = m.project!
                    if let k = plain.first(where: { m.error = nil; m.reshape($0, l); return m.project!.shots.indices.contains($0) && m.project!.shots[$0].layout == l }) {
                        let s = m.project!.shots[k], main = s.cells[s.hero].item.id
                        check("one shot becomes “\(l.title)” (\(max(s.cells.count, s.tiles.count + 1)) pictures, \(String(format: "%.1f", s.duration)) s)", abs(m.project!.duration - len) < 0.01 && main == was.shots[k].item.id && Renderer.mark(s) < s.duration)
                        m.next(k); check("another main picture, the piece stays", m.project!.shots[k].layout == l && m.project!.shots[k].cells[m.project!.shots[k].hero].item.id != main); m.undoLast()
                        m.player.seek(m.project!.shots[k].start + 1); await until(20) { m.player.view?.ready(at: m.player.now) == true }; check("it can be seen", m.player.view?.ready(at: m.player.now) == true)
                        m.reshape(k, .full); check("and is one picture again", m.project!.shots[k].layout == .full && m.project!.shots[k].item.id == main)
                    } else { check("one shot becomes “\(l.title)”", false) }
                    while m.project!.shots.map(\.id) != was.shots.map(\.id) || m.project!.shots.map(\.layout) != was.shots.map(\.layout) { m.undoLast() }
                }
                m.error = nil
                let v = plain.first { let s = m.project!.shots[$0]; return s.item.kind == .video && s.item.duration > s.duration + 2 }!
                for k in Play.allCases.reversed() {
                    m.play(v, k); let c = m.project!.shots[v].cells[0], d = m.project!.shots[v].duration, a = c.sourceTime(0, d), z = c.sourceTime(d, d), h = c.sourceTime(d / 2, d)
                    let right = switch k { case .forward: z > a; case .backward: z < a; case .boomerang: abs(z - a) < 0.1 && h > a + 0.2; case .stutter: abs(c.sourceTime(c.loop * 1.2, d) - c.sourceTime(c.loop * 0.2, d)) < 0.01 }
                    check("time runs “\(k.title)” (\(String(format: "%.1f → %.1f → %.1f", a, h, z)) of \(Int(c.item.duration)) s)", c.play == k && right && min(a, z, h) >= 0 && max(a, z, h) <= c.item.duration)
                }
                m.play(v, .backward); let c = m.project!.shots[v], end = c.cells[0].sourceTime(c.duration, c.duration), begin = c.cells[0].sourceTime(0, c.duration)
                m.split(at: c.start + c.duration / 2); let p1 = m.project!.shots[v], p2 = m.project!.shots[v + 1]
                check("splitting a clip that runs backwards", abs(p1.cells[0].sourceTime(0, p1.duration) - begin) < 0.02 && abs(p2.cells[0].sourceTime(p2.duration, p2.duration) - end) < 0.02 && abs(p1.cells[0].sourceTime(p1.duration, p1.duration) - p2.cells[0].sourceTime(0, p2.duration)) < 0.02); m.undoLast()
                let ph = plain.first { m.project!.shots[$0].item.kind == .photo } ?? m.project!.shots.indices.first { let s = m.project!.shots[$0]; return $0 > 0 && s.item.kind == .photo && s.layout == .full && s.duration > 1 }!
                m.pop(ph, true); check("stepping out of the photograph, on the beat", m.project!.shots[ph].pop.map { x in m.project!.music!.beats.contains { abs($0 - m.project!.shots[ph].start - x) < 0.03 } } ?? false); m.pop(ph, false)
                if let t = m.project!.titles.first(where: { $0.style == .hero }) { for k in TitleMotion.allCases { m.motion(t.id, k) }; m.motion(t.id, .beat); check("a title letter by letter", m.project!.titles.first { $0.id == t.id }!.steps.count == t.text.filter { !$0.isWhitespace }.count) }
                m.transition(v, .glass); check("a new transition", m.project!.shots[v].transition.kind == .glass && m.project!.shots[v].transition.duration > 0.2)
                // --- music
                m.player.pause(); m.loadTracks(); check("\(m.songs.count) songs here, \(m.tracks.count) on the web", m.songs.count > 5 && m.tracks.count > 300)
                m.player.play(); await until { m.player.playing }; m.listener.play(m.songs[0], from: 20); await until { m.listener.time > 20.5 }
                check("listening to a song stops the film (at \(String(format: "%.1f", m.listener.time)) s)", m.listener.playing && !m.player.playing && m.listener.time > 20.5)
                m.player.play(); await until { m.player.playing }; check("the film stops the song", m.player.playing && !m.listener.playing); m.player.pause()
                for a in ["Scott Buckley", "Kevin MacLeod", "Broke For Free"] { if let t = m.tracks.first(where: { $0.artist == a }) {
                    let w = Date(); m.listener.play(URL(string: t.url)!, from: 40); await until(15) { m.listener.time > 40.4 && !m.listener.loading }
                    check("listening from the web: \(a), after \(String(format: "%.1f", -w.timeIntervalSinceNow)) s", m.listener.time > 40.4) } }
                if let t = m.tracks.first(where: { t in t.artist == "Dan-O" && !m.songs.contains { $0.lastPathComponent == t.file } }) {
                    let u = URL(string: t.url)!; m.listener.play(u, from: 40); await m.hear(u)
                    check("the bars of a song from the web (\(Set(m.heard[t.id] ?? []).count) heights)", m.heard[t.id]?.count == 160 && Set(m.heard[t.id]!).count > 10) }
                m.listener.stop()
                if let mat = m.project!.material ?? Optional(KlatkaCore.Material(from: 1735084800, to: 1765670400)) {
                    m.nudge { $0.material = mat }; let file = m.filmURL, other = m.songs.first { $0.path != m.project!.musicPath && (m.infos[$0.lastPathComponent]?.seconds ?? 999) < 200 }!
                    m.browse = .film; let w = Date(); m.choose(other); await until(90) { m.busy == nil && m.project!.musicPath == other.path }
                    check("the film on another song, in \(String(format: "%.0f", -w.timeIntervalSinceNow)) s\(m.busy.map { ", still busy: \($0.0)" } ?? "")\(m.error.map { ", error: \($0)" } ?? "")", m.filmURL == file && m.project!.musicPath == other.path && m.browse == nil)
                    m.undoLast(); check("and back", m.project!.musicPath != other.path)
                }
                if let e = m.error { print(e); bad += 1 }
                print(bad == 0 ? "ALL OK" : "\(bad) FAILED"); try? FileManager.default.removeItem(at: Model.filmFolder); exit(bad == 0 ? 0 : 1)
            }
            // --- version 3.3: changing a finished film in more ways
            if CommandLine.arguments.contains("--remake") {
                m.filling = true; let was = m.project!
                @MainActor func back() { while m.canUndo, m.project!.shots != was.shots || m.project!.titles != was.titles { m.undoLast() } }
                func ids(_ r: Range<Int>, _ p: Project) -> [String] { p.shots[r].map(\.item.id) }
                // what is dragged has to arrive
                check("a dragged picture and a dragged shot are recognised", Carry.item(in: Carry.item(m.items[0])) == m.items[0].id && Carry.shot(in: Carry.shot(12)) == 12)
                // beginnings and endings
                for w in Opening.allCases where w != .auto {
                    m.error = nil; let t = Date(); m.begin(w); await until(60) { m.trying == nil }; m.player.pause(); let p = m.project!
                    if let e = m.error { print("     “\(w.title)” isn't possible here: \(e)"); check("the film stays as it was", p.shots == m.project!.shots && [.letters, .behind].contains(w)) }
                    else { check("beginning “\(w.title)” in \(String(format: "%.1f", -t.timeIntervalSinceNow)) s", Director.opening(of: p) == w && abs(p.duration - len) < 0.01 && ids(p.shots.count - 12..<p.shots.count, p) == ids(was.shots.count - 12..<was.shots.count, was) && p.titles.filter { $0.style == .hero }.count == 1) }
                }
                m.error = nil; back()
                for w in Ending.allCases where w != .auto {
                    m.error = nil; m.finish(w); await until(60) { m.trying == nil }; m.player.pause(); let p = m.project!
                    check("ending “\(w.title)”\(m.error.map { ": \($0)" } ?? "")", Director.ending(of: p) == w && abs(p.duration - len) < 0.01 && ids(0..<8, p) == ids(0..<8, was))
                }
                m.error = nil; back(); check("everything back", m.project!.shots == was.shots)
                // length
                let mid = was.shots.indices.filter { let s = was.shots[$0]; return $0 > 5 && $0 < n - 5 && s.single && s.cells.count == 1 && s.duration > 1.6 && !s.locked }, k = mid[0], d = was.shots[k].duration
                m.setLength(k, d - 0.8); var p = m.project!; check("shorter: a new picture fills the time", p.shots.count == n + 1 && abs(p.shots[k].duration - d + 0.8) < 0.04 && !was.shots.contains { $0.item.id == p.shots[k + 1].item.id } && ids(k + 2..<n + 1, p) == ids(k + 1..<n, was))
                m.setLength(k, d - 1.0); check("still shorter: that picture takes the time", m.project!.shots.count == n + 1); back()
                m.filling = false; m.setLength(k, d - 0.8); p = m.project!; check("shorter: the next one gets longer", p.shots.count == n && abs(p.shots[k + 1].duration - was.shots[k + 1].duration - 0.8) < 0.04); back(); m.filling = true
                m.longer(k, beats: 1); check("one beat longer", m.project!.shots[k].duration > d + 0.1); back()
                m.setLength(n - 1, was.shots[n - 1].duration - 1); check("the last one shorter", abs(m.project!.duration - len) < 0.01 && m.project!.shots.last!.item.id == was.shots.last!.item.id); back()
                m.add(after: k); check("a picture added after it", m.project!.shots.count == n + 1); back()
                // jump cuts
                let jumpy = was.shots.indices.filter { let s = was.shots[$0]; return $0 > 1 && $0 < n - 1 && s.film && s.single && s.item.duration > 9 && s.run == nil }.max { was.shots[$0].duration < was.shots[$1].duration }
                if let j = jumpy { m.error = nil; m.setLength(j, 4); let k0 = m.project!.shots.count; m.leap(j, 4); p = m.project!; let r = Director.pieces(p, of: m.selected ?? j), t = p.shots[r].map { $0.cells[0].sourceIn }, beats = p.music!.beats
                    check("a clip in \(r.count) pieces, from \(t.map { String(format: "%.1f", $0) }.joined(separator: ", ")) s\(m.error.map { ": \($0)" } ?? "")", r.count == 4 && zip(t, t.dropFirst()).allSatisfy { $1 > $0 + 0.8 } && r.dropFirst().allSatisfy { i in beats.contains { b in abs(b - p.shots[i].start) < 0.03 } })
                    m.leap(r.lowerBound, 1); check("and one shot again", m.project!.shots.count == k0 && m.project!.shots.allSatisfy { y in y.run == nil || was.shots.contains { $0.run == y.run } }); back() } else { print("skip  no long video for jump cuts") }
                // other pictures
                for kind in [MediaKind?.none, .photo, .video] { let t = Date(), f = await m.fits(k, .film, kind); let all = m.stock(.film).filter { (kind == nil || $0.kind == kind) && $0.id != was.shots[k].item.id }.count
                    check("\(f.count) \(kind?.rawValue ?? "picture")s to choose from, in \(String(format: "%.1f", -t.timeIntervalSinceNow)) s", f.count == all && Set(f.map(\.id)).count == all && f.prefix(5).allSatisfy { $0.score != nil }) }
                if let v = await m.fits(k, .film, .video).first(where: { $0.item.duration > was.shots[k].duration + 6 }) { m.swap(k, v.item, at: 4); let c = m.project!.shots[k].cells[0]; check("a video from the second that was clicked", c.item.id == v.item.id && c.sourceIn <= 4 && c.sourceTime(d, d) >= 4); back() }
                m.only = .photos; m.chooseShown(); let ph = m.chosen; check("only photos: \(ph.count)", ph == Set(was.shots.indices.filter { !was.shots[$0].film })); m.only = .all
                let v0 = was.videoCount; m.renew(Array(5..<n - 1), .video); check("more videos: \(v0) → \(m.project!.videoCount)\(m.error.map { ". \($0)" } ?? "")", m.project!.videoCount > v0 || m.error != nil); m.error = nil; back()
                m.renew(Array(5..<n - 1), .photo); check("more photos: \(m.project!.videoCount) videos left", m.project!.videoCount < v0 || m.error != nil); m.error = nil; back()
                m.edit { $0.shots[k].locked = true }; m.renew([k, k + 1], nil); check("locked ones stay", m.project!.shots[k].item.id == was.shots[k].item.id); m.error = nil; back()
                // chapters
                let b = Director.blocks(was); if b.count > 1 { m.move(chapter: b[0].chapter, by: 1); p = m.project!; check("a chapter moves behind the next one", Director.blocks(p).map(\.chapter).prefix(2) == [b[1].chapter, b[0].chapter] && abs(p.duration - len) < 0.01 && Set(p.shots.map(\.id)) == Set(was.shots.map(\.id))); m.move(chapter: b[0].chapter, by: -1); check("and back", Director.blocks(m.project!).map(\.chapter) == b.map(\.chapter)); back() }
                // the choices in “Cut it again” used to be thrown away
                if m.project!.material != nil, m.music != nil { let e: Ending = Director.ending(of: was) == .prints ? .wall : .prints; m.brief.ending = e; m.brief.wall = true; m.apply(); await until(90) { m.busy == nil }; print("     \(m.items.count) files in “\(m.here?.title ?? "")”, \(m.busy.map { "still busy: \($0.0) \($0.1)" } ?? "cut"), ends with \(Director.ending(of: m.project!)), wanted \(e)"); check("“Apply” uses the ending that was picked\(m.error.map { ": \($0)" } ?? "")", Director.ending(of: m.project!) == e && m.project!.material?.brief.ending == e) } else { print("skip  no material for “Apply”") }
                print(bad == 0 ? "ALL OK" : "\(bad) FAILED"); try? FileManager.default.removeItem(at: Model.filmFolder); exit(bad == 0 ? 0 : 1)
            }
            // --- version 3.2: upright pictures in a wide film
            if CommandLine.arguments.contains("--upright") {
                let up = m.project!.shots.indices.filter { let s = m.project!.shots[$0]; return $0 > 1 && $0 < n - 1 && s.single && s.duration > 1 && Director.upright(s.item, m.project!.aspect) }
                print("     \(up.count) upright shots"); guard let k = up.first(where: { m.project!.shots[$0].item.kind == .video }) ?? up.first else { print("FAIL no upright shot"); exit(1) }
                let id = m.project!.shots[k].item.id
                @MainActor func seen(_ w: String) async { let s = m.project!.shots[k]; m.player.seek(s.start + s.duration * 0.6); await until(20) { m.player.view?.ready(at: m.player.now) == true }; check("  it can be seen: \(w)", m.player.view?.ready(at: m.player.now) == true) }
                m.reshape(k, .full); check("fills the frame", m.project!.shots[k].layout == .full && m.project!.shots[k].item.id == id); await seen("full")
                m.reshape(k, .whole); check("is shown whole", m.project!.shots[k].layout == .whole && m.project!.shots[k].stand != nil && m.project!.shots[k].item.id == id); await seen("whole")
                for v in Stand.Move.allCases {
                    m.stand(k, .whole, Stand(side: 1, move: v)); let s = m.project!.shots[k], A = m.project!.aspect, a = Renderer.window(s, at: 0.01, aspect: A), z = Renderer.window(s, at: s.duration - 0.01, aspect: A), narrow = s.item.aspect / A
                    let right = switch v { case .still: abs(a.w - narrow) < 0.01 && abs(z.w - narrow) < 0.01; case .back: a.w > 0.97 && abs(z.w - narrow) < 0.03; case .into: abs(a.w - narrow) < 0.03 && z.w > 0.97 }
                    check("“\(v.title)”: \(String(format: "%.2f → %.2f", a.w, z.w)) of the width", right && a.x > -0.001 && a.x + a.w < 1.001 && z.x > -0.001 && z.x + z.w < 1.001); await seen(v.rawValue)
                }
                for l in [ShotLayout.duo, .trio] { m.error = nil; m.reshape(k, l); let s = m.project!.shots[k]; check("becomes “\(l.title)”\(m.error.map { ": \($0)" } ?? "")", s.layout == l && s.cells.count == (l == .duo ? 2 : 3) && s.cells.contains { $0.item.id == id } && s.cells.allSatisfy { $0.delay < s.duration - 0.2 }); await seen(l.rawValue) }
                m.reshape(k, .whole); check("and is one picture again", m.project!.shots[k].single && m.project!.shots[k].cells.count == 1)
                for (i, s) in m.project!.shots.enumerated() where s.cells.contains(where: { $0.path != nil }) { let c = s.cells[0]; print("     shot \(i + 1) follows: \(c.path!.count) points, \(String(format: "%.2f to %.2f", c.path!.map(\.y).min()!, c.path!.map(\.y).max()!))") }
                print(bad == 0 ? "ALL OK" : "\(bad) FAILED"); try? FileManager.default.removeItem(at: Model.filmFolder); exit(bad == 0 ? 0 : 1)
            }
            // --- version 3.2: how long the library pages take with everything in them
            if CommandLine.arguments.contains("--shelf") {
                final class Beat { var last = Date(), worst = 0.0 }; let beat = Beat()
                let timer = Timer(timeInterval: 0.01, repeats: true) { _ in let d = -beat.last.timeIntervalSinceNow; beat.worst = max(beat.worst, d); beat.last = Date() }; RunLoop.main.add(timer, forMode: .common)
                func lap(_ w: String, _ t: Date) { print("     \(w): \(String(format: "%.2f s, window stood still for at most %.2f s", -t.timeIntervalSinceNow, beat.worst))"); beat.worst = 0 }
                @MainActor func table(_ v: NSView?) -> NSTableView? { guard let v else { return nil }; if let t = v as? NSTableView { return t }; for x in v.subviews { if let t = table(x) { return t } }; return nil }
                @MainActor func now() -> NSTableView? { NSApp.windows.lazy.compactMap { table($0.contentView) }.first }
                try? await Task.sleep(for: .seconds(4)); beat.worst = 0
                for p in m.places.reversed() + m.places.reversed() where p.catalogue != m.here?.catalogue {
                    var t = Date(); m.exploring = nil; m.go(to: p); await until(60) { !m.everything.isEmpty }; lap("“\(p.title)” is open, \(m.everything.count.formatted()) files", t)
                    try? await Task.sleep(for: .seconds(2)); lap("settling", t)
                    t = Date(); m.exploring = .files; await until(60) { (now()?.numberOfRows ?? 0) == m.everything.count }; lap("file list with \(now()?.numberOfRows ?? 0) rows", t); try? await Task.sleep(for: .seconds(2)); lap("counting", t)
                    if let v = now() {
                        t = Date(); v.sortDescriptors = [NSSortDescriptor(key: "Name", ascending: true)]; try? await Task.sleep(for: .seconds(1.5)); lap("sorted by name", t)
                        t = Date(); for k in 0..<40 { v.scrollRowToVisible(v.numberOfRows * k / 40); try? await Task.sleep(for: .milliseconds(25)) }; lap("scrolled through all of it", t)
                        t = Date(); v.selectRowIndexes([5], byExtendingSelection: false); try? await Task.sleep(for: .seconds(1)); lap("one file chosen", t)
                        t = Date(); v.selectAll(nil); try? await Task.sleep(for: .seconds(1)); lap("all files chosen", t)
                    }
                    for g in [Model.Page.films, .storage, .folders] { t = Date(); m.exploring = g; try? await Task.sleep(for: .seconds(0.8)); lap(g.rawValue, t) }
                }
                exit(0)
            }
            // --- version 3.2: folders. Files come and go from outside while this runs; nothing in here writes to a folder with photos
            if CommandLine.arguments.contains("--folders") {
                func say(_ w: String, _ ok: Bool) { print((ok ? "ok   " : "FAIL ") + w); if !ok { bad += 1 } }
                guard m.places.count > 1, let a = m.here, let b = m.places.first(where: { $0.catalogue != a.catalogue }) else { print("FAIL two folders are needed"); exit(1) }
                let na = m.everything.count, w0 = Date(); m.go(to: b); say("the film is put away, nothing of the old folder is left", m.project == nil && m.everything.isEmpty && m.shown.isEmpty)
                await until(30) { !m.everything.isEmpty }; let nb = m.everything.count
                say("“\(m.here?.title ?? "")” is open in \(String(format: "%.2f", -w0.timeIntervalSinceNow)) s: \(nb) files", m.here?.catalogue == b.catalogue && nb > 0 && nb != na)
                m.go(to: a); m.go(to: b); m.go(to: a); try? await Task.sleep(for: .seconds(3)); say("there, back and there again: only the last one counts", m.here?.catalogue == a.catalogue && m.everything.count == na)
                await until(30) { !m.films.isEmpty || m.indexing == nil }
                let x = m.items.first { $0.kind == .photo }!, k = m.items.count; m.keepOut([x], true); say("kept out of films", m.items.count == k - 1 && !m.shown.contains(x) && m.catalog!.out().contains(x.id))
                m.go(to: b); await until(30) { !m.everything.isEmpty }; m.go(to: a); await until(30) { !m.everything.isEmpty }; say("still kept out after changing folders", !m.items.contains(x) && m.everything.contains(x))
                m.keepOut([x], false); say("let in again", m.items.contains(x) && m.catalog!.out().isEmpty)
                m.lookAgain([x]); say("forgotten for the moment", m.analyses[x.id] == nil); await until(40) { m.seeingNow == nil }; say("looked at again", m.analyses[x.id] != nil)
                let before = m.everything.count, was = Set(m.everything.map(\.id)); print("ADD"); await until(20) { false || FileManager.default.fileExists(atPath: a.root + "/DCIM/later/new.jpg") }; try? await Task.sleep(for: .seconds(1))
                let w = Date(); m.lookForNew(); await until(30) { m.indexing == nil && m.everything.count > before }; say("a new file is found in \(String(format: "%.2f", -w.timeIntervalSinceNow)) s: \(m.status)", m.everything.count == before + 1)
                let new = m.everything.first { !was.contains($0.id) }; await until(40) { m.seeingNow == nil && new.map { m.analyses[$0.id] != nil } ?? true }; say("and looked at by itself", new.map { m.analyses[$0.id] != nil } ?? false)
                print("MOVE"); await until(20) { FileManager.default.fileExists(atPath: a.root + "/DCIM/moved/new.jpg") }; try? await Task.sleep(for: .seconds(1))
                m.lookForNew(); await until(30) { m.indexing == nil && m.everything.contains { $0.path.contains("moved/") } }; let there = m.everything.first { $0.path.contains("moved/") }
                say("moved, and still known: \(m.status)", m.everything.count == before + 1 && there.map { m.analyses[$0.id] != nil } ?? false)
                print("GONE"); await until(20) { !FileManager.default.fileExists(atPath: a.root + "/DCIM/moved/new.jpg") }; try? await Task.sleep(for: .seconds(1))
                m.lookForNew(); await until(30) { m.indexing == nil && m.everything.count == before }; say("gone from the list: \(m.status)", m.everything.count == before)
                m.rename(b, "Second one"); say("a name of its own", m.places.contains { $0.title == "Second one" }); m.rename(b, "")
                let c = Storage.copies(x.id).count, all = Storage.scan(); Storage.clear(only: [x.id]); let left = Storage.scan(); say("copies of one picture deleted (\(c) files), all others are there", Storage.copies(x.id).isEmpty && c > 0 && left.items.count == all.items.count - 1)
                print(bad == 0 ? "ALL OK" : "\(bad) FAILED"); try? FileManager.default.removeItem(at: Model.filmFolder); exit(bad == 0 ? 0 : 1)
            }
            // --- version 1.0
            if CommandLine.arguments.contains("--again") {
                // the same film cut again: locked shots stay, the old version is one step back
                m.adopt(m.project!.material ?? { var x = KlatkaCore.Material(from: 1735084800, to: 1765670400); x.brief.title = "2025"; return x }()); m.music = URL(fileURLWithPath: m.project!.musicPath!)
                let file = m.filmURL; m.make(again: true); await until(60) { m.busy == nil && m.project?.material != nil }
                let a = m.project!, k = min(30, a.shots.count - 4); m.select(k); m.each { $0.locked = true }; let id = m.project!.shots[k].item.id
                m.recut { $0.opening = .behind; $0.wall = false }; await until(60) { m.busy == nil }
                check("cut again with another opening", m.filmURL == file && m.project!.shots.last!.layout != .wall && m.project!.titles.contains { $0.behind } && m.project!.shots.contains { $0.locked && $0.item.id == id })
                m.undoLast(); check("the version before is one step back", m.project!.shots.map(\.id) == a.shots.map(\.id) || m.project!.shots.last!.layout == .wall)
                print(bad == 0 ? "ALL OK" : "\(bad) FAILED"); try? FileManager.default.removeItem(at: Model.filmFolder); exit(bad == 0 ? 0 : 1)
            }
            let base = m.project!, ids = base.shots.map { $0.item.id }
            m.moveShot(12, to: 16)
            check("move a shot, the rhythm stays", m.project!.shots.map(\.start) == base.shots.map(\.start) && m.project!.shots[16].item.id == ids[12] && m.project!.shots[12].item.id == ids[13]); m.undoLast()
            let put = m.items.first { x in x.kind == .photo && !ids.contains(x.id) }!, j = m.project!.shots.indices.first { $0 > 6 && m.project!.shots[$0].duration > 1.5 && m.project!.shots[$0].layout == .full }!
            m.insert(put, at: j, after: true); check("insert a picture", m.project!.shots[j + 1].item.id == put.id && m.project!.shots.count == n + 1 && abs(m.project!.duration - len) < 0.01); m.undoLast()
            let v = m.project!.shots.indices.first { let s = m.project!.shots[$0]; return $0 > 3 && s.item.kind == .video && s.single && s.item.duration > s.duration + 3.5 }!
            let s0 = m.project!.shots[v].cells[0].sourceIn; m.mark(); m.slip(v, to: s0 > 2 ? s0 - 1.5 : s0 + 1.5); check("slip a video", abs(abs(m.project!.shots[v].cells[0].sourceIn - s0) - 1.5) < 0.01); m.undoLast()
            m.select(8); m.select(11, extend: true); check("choose four", m.chosen == [8, 9, 10, 11])
            m.transition(9, .slide); check("transition for all chosen", (8...11).allSatisfy { m.project!.shots[$0].transition.kind == .slide }); m.undoLast()
            m.select(8); m.select(11, extend: true); m.removeChosen(); check("remove four", m.project!.shots.count == n - 4 && abs(m.project!.duration - len) < 0.01); m.undoLast()
            let first = m.project!.shots[i].item.id; m.select(i); m.next(i); let second = m.project!.shots[i].item.id; m.next(i); let third = m.project!.shots[i].item.id; m.next(i, back: true)
            check("next picture and back", first != second && second != third && m.project!.shots[i].item.id == second)
            let tn = m.project!.titles.count; m.addTitle(at: 30); m.title(m.titleID!) { $0.text = "Test"; $0.duration = 2 }; check("add a title", m.project!.titles.count == tn + 1 && m.project!.titles.contains { $0.text == "Test" && $0.duration == 2 }); m.removeTitle(m.titleID!); check("remove a title", m.project!.titles.count == tn)
            m.rename(chapter: 1, "Umbenannt"); check("rename a chapter with its title", m.project!.titles.contains { $0.text == "Umbenannt" })
            m.nudge { $0.shots[6].transition = Transition(.dissolve, 0.4); $0.effects = 0.3 }
            m.saveNow(); check("saved by itself", (try? Project.load(m.filmURL!))?.chapters[1].title == "Umbenannt")
            m.listFilms(); await until { !m.films.isEmpty }; guard let f = m.films.first else { print("FAIL no films listed"); exit(1) }; m.duplicate(f); await until { m.films.count == 2 }; check("copy a film", m.films.count == 2)
            if let g = m.films.first(where: { $0.name == m.filmURL!.deletingPathExtension().lastPathComponent }) { m.rename(g, "Neuer Name") }; check("rename a film", m.filmURL!.lastPathComponent == "Neuer Name.klatka" && FileManager.default.fileExists(atPath: m.filmURL!.path))
            m.selected = 20; try? await Task.sleep(for: .seconds(3)); m.toggleLoop(); m.player.seek(m.project!.shots[20].start); m.player.play(); try? await Task.sleep(for: .seconds(m.project!.shots[20].duration + 0.7))
            check("repeat a shot", (m.project!.shots[20].start - 0.05...m.project!.shots[20].end + 0.05).contains(m.player.now)); m.player.pause(); m.toggleLoop()
            m.player.seek(60); m.player.run(1); m.player.run(1); try? await Task.sleep(for: .seconds(1)); let fast = m.player.now - 60; m.player.run(-1); let turn = m.player.now; try? await Task.sleep(for: .seconds(1)); check("faster (\(String(format: "%.1f", fast)) s) and backwards", fast > 1.8 && fast < 2.3 && m.player.now < turn - 0.8); m.player.pause()
            let tr = m.project!.shots.indices.first { $0 > 25 && ![.cut, .into, .flash].contains(m.project!.shots[$0].transition.kind) }!
            m.player.seek(m.project!.shots[tr].start + m.project!.shots[tr].transition.duration * 0.25); var seen = false; await until(6) { m.player.view?.ready(at: m.player.now) == true }; seen = m.player.view?.ready(at: m.player.now) == true; check("jump into the middle of a transition", seen)
            var two: [CGImage?] = []; for _ in 0..<12 { two = await m.player.view?.stills([m.project!.shots[20].start - 0.05, m.project!.shots[20].start], width: 640) ?? []; if two.allSatisfy({ $0 != nil }) { break } }; check("two-up pictures", two.count == 2 && two.allSatisfy { $0 != nil })
            m.query = "a child on a sled in the snow"; try? await Task.sleep(for: .seconds(3))
            let win = Double(m.shown.prefix(20).filter { [12, 1, 2].contains(Calendar.current.component(.month, from: Date(timeIntervalSince1970: $0.date))) }.count)
            check("search “sled in the snow”: \(m.shown.count) hits, \(Int(win)) of first 20 in winter", m.shown.count >= 10 && win >= 0.8 * Double(min(20, m.shown.count)))
            m.query = ""
            // play and at once pause, or backwards, while the soundtrack is still being made: it must not start by itself later
            var own = false
            for back in [false, true] {
                let film = m.player.project; m.player.project = nil; m.player.project = film; m.player.seek(20); m.player.play(); let waited = m.player.waiting
                if back { m.player.run(-1) }; m.player.pause(); await until(40) { m.player.ready }; try? await Task.sleep(for: .milliseconds(400)); own = own || !waited || !m.player.ready || m.player.playing
            }
            check("play taken back before the sound is ready", !own)
            m.player.seek(12); try? await Task.sleep(for: .seconds(4)); await until(40) { m.player.ready }; m.player.play(); let t0 = Date(); try? await Task.sleep(for: .seconds(4))
            let went = m.player.now - 12, real = -t0.timeIntervalSinceNow; m.player.pause()
            check("play: \(String(format: "%.2f s of film in %.2f s", went, real))", abs(went - real) < 0.3)
            while m.suggestions.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            let g = m.suggestions.first { $0.count > 60 } ?? m.suggestions[0]
            let kept = m.project!.shots[4]; let old = m.filmURL; m.selected = 4; m.each { $0.locked = true }; m.saveNow(); m.use(g); m.wholeSong = false; m.seconds = 40; m.format = "9:16"; let t1 = Date(); m.make()
            while m.busy != nil { try? await Task.sleep(for: .milliseconds(100)) }
            check("make “\(g.title)”, 40 s, upright, in \(String(format: "%.1f", -t1.timeIntervalSinceNow)) s", m.error == nil && m.project!.height == 3840 && abs(m.project!.duration - 40) < 9)
            check("a new film gets its own file", m.filmURL != old && FileManager.default.fileExists(atPath: old!.path) && (try? Project.load(old!))?.shots[4].locked == true)
            m.open(old!); check("back to the old one", m.project!.shots[4].id == kept.id)
            if let e = m.error { print(e) }
            m.player.pause(); try? FileManager.default.removeItem(at: Model.filmFolder)
            print(bad == 0 ? "ALL OK" : "\(bad) FAILED"); exit(bad == 0 ? 0 : 1)
        }
    }
}
