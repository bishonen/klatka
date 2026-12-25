import AppKit
import KlatkaCore
import SwiftUI

/// The titles of the columns. A click sorts, another one turns the order around.
struct ColumnTitles: View {
    @Binding var order: FileTable.Order
    var body: some View {
        HStack(spacing: 12) {
            ForEach(FileTable.Column.allCases, id: \.self) { c in
                let on = order.by == c, left = [.name, .date, .kind].contains(c)
                Button { order = on ? .init(by: c, up: !order.up) : .init(by: c, up: c == .name) } label: {
                    HStack(spacing: 4) {
                        if !left { Spacer(minLength: 0) }
                        Text(c.rawValue).lineLimit(1)
                        if on { Image(systemName: order.up ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold)) }
                        if left { Spacer(minLength: 0) }
                    }.foregroundStyle(on ? Ink.amber : Ink.dim).frame(height: 26).contentShape(.rect)
                }.buttonStyle(.plain).frame(width: c == .name ? nil : c.width).frame(maxWidth: c == .name ? .infinity : nil)
                    .accessibilityLabel("Sort by \(c.rawValue)").accessibilityAddTraits(on ? .isSelected : [])
            }
        }.font(.system(size: 11.5, weight: .medium)).padding(.leading, 14).padding(.trailing, 12)
    }
}

/// A list of files that stays quick with a hundred thousand rows.
struct FileTable: NSViewRepresentable {
    enum Column: String, CaseIterable {
        case name = "Name", date = "Taken", kind = "Kind", size = "Size", seen = "Looked at", films = "In films", space = "On this Mac"
        var width: CGFloat { switch self { case .name: 270; case .date: 146; case .kind: 56; case .size: 88; case .seen: 68; case .films: 56; case .space: 80 } }
    }
    struct Order: Equatable { var by = Column.date, up = false }
    let rows: [MediaItem], version: Int
    let text: (MediaItem, Column) -> String
    /// Rows that are drawn fainter, because they never go into films.
    let faint: (MediaItem) -> Bool
    @Binding var selection: Set<String>
    @Binding var order: Order

    func makeCoordinator() -> Keeper { Keeper(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let t = NSTableView(), s = Frame()
        for c in Column.allCases {
            let k = NSTableColumn(identifier: .init(c.rawValue)); k.title = c.rawValue; k.width = c.width; k.minWidth = c == .name ? 160 : 56
            k.sortDescriptorPrototype = NSSortDescriptor(key: c.rawValue, ascending: c == .name); 
            t.addTableColumn(k)
        }
        t.rowHeight = 38; t.intercellSpacing = NSSize(width: 12, height: 0); t.backgroundColor = .clear; t.style = .fullWidth; t.allowsMultipleSelection = true; t.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        t.headerView = nil      // the titles are drawn above the list, see ColumnTitles
        t.sortDescriptors = [NSSortDescriptor(key: order.by.rawValue, ascending: order.up)]
        t.dataSource = context.coordinator; t.delegate = context.coordinator; t.setAccessibilityLabel("Files")
        s.documentView = t; s.hasVerticalScroller = true; s.drawsBackground = false; s.automaticallyAdjustsContentInsets = false
        return s
    }
    func updateNSView(_ s: NSScrollView, context: Context) {
        let k = context.coordinator, t = s.documentView as! NSTableView, fresh = k.shown != version; k.me = self
        if fresh { k.shown = version; k.quiet = true; t.reloadData(); k.quiet = false }
        let now = Set(t.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
        if fresh || now != selection {
            k.quiet = true; let x = selection.isEmpty ? IndexSet() : IndexSet(rows.indices.filter { selection.contains(rows[$0].id) }); t.selectRowIndexes(x, byExtendingSelection: false); k.quiet = false
            if now != selection, let f = x.first { t.scrollRowToVisible(f) }
        }
    }

    /// The names get whatever width the other columns leave.
    final class Frame: NSScrollView {
        override func tile() {
            super.tile()
            guard let t = documentView as? NSTableView, let n = t.tableColumns.first, contentSize.width > 100 else { return }
            let w = max(n.minWidth, contentSize.width - t.tableColumns.dropFirst().reduce(0) { $0 + $1.width } - CGFloat(t.tableColumns.count) * t.intercellSpacing.width - 6)
            if abs(n.width - w) > 1 { n.width = w }
        }
    }
    /// A small picture, cropped to fill its place.
    final class Little: NSView {
        var picture: CGImage? { didSet { needsDisplay = true } }
        override func draw(_ r: NSRect) {
            let p = NSBezierPath(roundedRect: bounds, xRadius: 2, yRadius: 2); p.addClip(); NSColor(Ink.well).setFill(); bounds.fill()
            guard let i = picture, let c = NSGraphicsContext.current?.cgContext else { return }
            let k = max(bounds.width / CGFloat(i.width), bounds.height / CGFloat(i.height)), w = CGFloat(i.width) * k, h = CGFloat(i.height) * k
            c.interpolationQuality = .medium; c.draw(i, in: CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h))
        }
    }

    final class Line: NSTableRowView {
        override func drawSelection(in r: NSRect) { NSColor(Ink.well).setFill(); bounds.fill(); NSColor(Ink.amber).setFill(); NSRect(x: 0, y: 0, width: 3, height: bounds.height).fill() }
        override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    }
    final class Picture: NSTableCellView {
        let image = Little(), label = NSTextField(labelWithString: ""), under = NSTextField(labelWithString: ""); var id = ""
        init() {
            super.init(frame: .zero)
            label.font = .systemFont(ofSize: 12); under.font = .systemFont(ofSize: 10.5); under.textColor = NSColor(Ink.dim)
            for l in [label, under] { l.lineBreakMode = .byTruncatingMiddle; l.maximumNumberOfLines = 1 }
            [image, label, under].forEach(addSubview)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout(); image.frame = NSRect(x: 8, y: 3, width: 46, height: bounds.height - 6)
            let x: CGFloat = 64, w = max(10, bounds.width - x); label.frame = NSRect(x: x, y: bounds.height / 2 - 1, width: w, height: 16); under.frame = NSRect(x: x, y: bounds.height / 2 - 16, width: w, height: 15)
        }
    }

    @MainActor final class Keeper: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var me: FileTable, shown = -1, quiet = false
        init(_ m: FileTable) { me = m }
        func numberOfRows(in t: NSTableView) -> Int { me.rows.count }
        func tableView(_ t: NSTableView, rowViewForRow r: Int) -> NSTableRowView? { Line() }
        func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
            guard let c, let k = Column(rawValue: c.identifier.rawValue), me.rows.indices.contains(r) else { return nil }
            let m = me.rows[r], pale = me.faint(m)
            if k == .name {
                let v = t.makeView(withIdentifier: c.identifier, owner: nil) as? Picture ?? { let v = Picture(); v.identifier = c.identifier; return v }()
                v.label.stringValue = m.name; v.under.stringValue = m.folder; v.label.textColor = NSColor(pale ? Ink.dim : Ink.text); v.image.alphaValue = pale ? 0.45 : 1; v.id = m.id; v.toolTip = m.path
                v.image.picture = Thumbs.shared.cached(m, at: nil)
                if v.image.picture == nil { Thumbs.shared.load(m, at: nil) { [weak v] i in if v?.id == m.id { v?.image.picture = i } } }
                return v
            }
            let v = t.makeView(withIdentifier: c.identifier, owner: nil) as? NSTableCellView ?? {
                let v = NSTableCellView(), l = NSTextField(labelWithString: ""); l.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular); l.lineBreakMode = .byTruncatingTail; l.translatesAutoresizingMaskIntoConstraints = false
                l.alignment = [.date, .kind].contains(k) ? .left : .right; v.addSubview(l); v.textField = l; v.identifier = c.identifier
                NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: v.leadingAnchor), l.trailingAnchor.constraint(equalTo: v.trailingAnchor), l.centerYAnchor.constraint(equalTo: v.centerYAnchor)]); return v
            }()
            v.textField?.stringValue = me.text(m, k); v.textField?.textColor = NSColor(k == .films && !pale ? Ink.amber : Ink.dim)
            return v
        }
        func tableViewSelectionDidChange(_ n: Notification) {
            guard !quiet, let t = n.object as? NSTableView else { return }
            me.selection = Set(t.selectedRowIndexes.compactMap { me.rows.indices.contains($0) ? me.rows[$0].id : nil })
        }
        func tableView(_ t: NSTableView, sortDescriptorsDidChange o: [NSSortDescriptor]) {
            guard let d = t.sortDescriptors.first, let k = d.key.flatMap(Column.init) else { return }
            me.order = Order(by: k, up: d.ascending)
        }
    }
}
