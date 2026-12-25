import Foundation

/// Nearest town, offline (GeoNames).
public final class Places: @unchecked Sendable {
    public static let shared = Places()
    private var grid: [Int: [(Double, Double, String, Int)]] = [:]
    private init() {
        // byte by byte: Swift's strings need seconds for 240,000 lines, and this runs at every start
        guard let d = try? Data(contentsOf: Models.dir.appendingPathComponent("cities500.txt"), options: .mappedIfSafe) else { return }
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            let p = b.bindMemory(to: UInt8.self); var tab = [Int](repeating: 0, count: 19), n = 1, i = 0
            func text(_ k: Int) -> String { String(decoding: UnsafeBufferPointer(rebasing: p[tab[k]..<tab[k + 1] - 1]), as: UTF8.self) }
            while i <= p.count {
                if i == p.count || p[i] == 10 {
                    if n > 15, let la = Double(text(4)), let lo = Double(text(5)), let pop = Int(text(14)) { grid[Self.key(la, lo), default: []].append((la, lo, text(1), pop)) }
                    tab[0] = i + 1; n = 1
                } else if p[i] == 9, n < 19 { tab[n] = i + 1; n += 1 }
                i += 1
            }
        }
    }
    /// Plain spelling → best known spelling, biggest town first.
    private lazy var spellings: [String: (String, Int, Double, Double)] = {
        var r: [String: (String, Int, Double, Double)] = [:]
        for v in grid.values { for c in v { let k = Self.plain(c.2); if c.3 > r[k]?.1 ?? 0 { r[k] = (c.2, c.3, c.0, c.1) } } }
        return r
    }()
    private let lock = NSLock()
    private static func plain(_ x: String) -> String { x.replacingOccurrences(of: "ł", with: "l").replacingOccurrences(of: "Ł", with: "L").folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
    /// "Wroclaw" → "Wrocław": folder names are often typed without accents.
    public func spelling(_ s: String) -> String {
        lock.lock(); defer { lock.unlock() }
        if let c = spellings[Self.plain(s)], c.0.count == s.count { return c.0 }
        return s
    }
    /// Where a town of that name is, the biggest one if there are several.
    public func find(_ s: String) -> (Double, Double)? {
        lock.lock(); defer { lock.unlock() }
        return spellings[Self.plain(s)].flatMap { $0.1 > 5000 ? ($0.2, $0.3) : nil }
    }
    static let local: [String: [String: String]] = [
        "pl": ["Warsaw": "Warszawa", "Munich": "Monachium", "Prague": "Praga", "Vienna": "Wiedeń", "Rome": "Rzym", "Dresden": "Drezno", "Leipzig": "Lipsk", "Köln": "Kolonia", "Cologne": "Kolonia", "Paris": "Paryż", "London": "Londyn", "Venice": "Wenecja", "Milan": "Mediolan", "Athens": "Ateny", "Lisbon": "Lizbona", "Copenhagen": "Kopenhaga", "Stockholm": "Sztokholm", "Florence": "Florencja", "Naples": "Neapol"],
        "de": ["Warsaw": "Warschau", "Munich": "München", "Prague": "Prag", "Vienna": "Wien", "Rome": "Rom", "Cologne": "Köln", "Kraków": "Krakau", "Wrocław": "Breslau", "Szczecin": "Stettin", "Venice": "Venedig", "Milan": "Mailand", "Athens": "Athen", "Lisbon": "Lissabon", "Copenhagen": "Kopenhagen", "Florence": "Florenz", "Naples": "Neapel"],
    ]
    static func key(_ la: Double, _ lo: Double) -> Int { Int((la + 90) * 2) * 1000 + Int((lo + 180) * 2) }
    public static func km(_ a: (Double, Double), _ b: (Double, Double)) -> Double {
        let dx = (a.1 - b.1) * cos(a.0 * .pi / 180) * 111.3, dy = (a.0 - b.0) * 111.3
        return sqrt(dx * dx + dy * dy)
    }
    /// The biggest towns in a part of the world, largest first.
    func towns(_ la: ClosedRange<Double>, _ lo: ClosedRange<Double>, most n: Int) -> [(Double, Double, String)] {
        var r: [(Double, Double, String, Int)] = []
        for v in grid.values { guard let f = v.first, f.0 > la.lowerBound - 1, f.0 < la.upperBound + 1, f.1 > lo.lowerBound - 1, f.1 < lo.upperBound + 1 else { continue }; for c in v where c.3 > 20_000 && la.contains(c.0) && lo.contains(c.1) { r.append(c) } }
        return r.sorted { $0.3 > $1.3 }.prefix(n).map { ($0.0, $0.1, $0.2) }
    }
    public func name(_ la: Double, _ lo: Double) -> String? {
        var best: (Double, String)?
        for i in -1...1 { for j in -1...1 {
            for c in grid[Self.key(la + Double(i) * 0.5, lo + Double(j) * 0.5)] ?? [] {
                // a big city claims its surroundings
                let d = Self.km((la, lo), (c.0, c.1)) - min(26, sqrt(Double(c.3)) / 60)
                if d < best?.0 ?? 30 { best = (d, c.2) }
            }
        }}
        return best?.1
    }
}
