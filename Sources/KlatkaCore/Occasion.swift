import Foundation

/// Recognises what kind of day it was from the pictures alone, so a chapter can be called "First day of school" instead of "August".
public struct Occasion: Sendable {
    let prompts: [String]
    let pl: String, en: String, de: String
    /// When it can happen at all (northern hemisphere). Pictures alone confuse a kindergarten party with a first school day.
    var months: Set<Int> = Set(1...12)
    /// How much closer a picture must be to this than to `nothing`. Measured on 448 days: the model finds a playground in almost
    /// every picture of a child outdoors, and hardly ever a race.
    var limit = 0.0
    func name(_ l: FilmLanguage) -> String { switch l { case .pl: pl; case .en: en; case .de: de } }

    static let all: [Occasion] = [
        .init(prompts: ["a child holding a school cone on the first day of school", "Einschulung, a child with a Schultüte and a school backpack"], pl: "Pierwszy dzień szkoły", en: "First day of school", de: "Einschulung", months: [8, 9], limit: -0.003),
        .init(prompts: ["a birthday party with a cake and candles", "a child blowing out birthday candles"], pl: "Urodziny", en: "Birthday", de: "Geburtstag", limit: 0.002),
        .init(prompts: ["a decorated Christmas tree with presents", "a family opening Christmas presents"], pl: "Święta", en: "Christmas", de: "Weihnachten", months: [12, 1], limit: -0.002),
        .init(prompts: ["a wedding, bride and groom", "people dancing at a wedding"], pl: "Wesele", en: "Wedding", de: "Hochzeit", limit: 0.002),
        .init(prompts: ["a child playing football in a jersey on a pitch", "a kids soccer match"], pl: "Mecz", en: "Match day", de: "Fußball", limit: 0.004),
        .init(prompts: ["children playing in the snow", "sledding in winter"], pl: "Śnieg", en: "Snow", de: "Schnee", months: [11, 12, 1, 2, 3], limit: -0.006),
        .init(prompts: ["a day at the beach by the sea", "a child playing on a sandy beach"], pl: "Nad morzem", en: "By the sea", de: "Am Meer", limit: 0.021),
        .init(prompts: ["hiking in the mountains", "a mountain landscape with a trail"], pl: "W górach", en: "In the mountains", de: "In den Bergen", limit: 0.015),
        .init(prompts: ["people running a marathon with race numbers"], pl: "Bieg", en: "Race day", de: "Laufwettkampf", limit: -0.015),
        .init(prompts: ["animals in a zoo", "a child looking at an animal in a zoo"], pl: "W zoo", en: "At the zoo", de: "Im Zoo", limit: 0.011),
        .init(prompts: ["an amusement park ride", "a roller coaster"], pl: "W parku rozrywki", en: "At the amusement park", de: "Im Freizeitpark", limit: -0.006),
        .init(prompts: ["a camping tent and a campfire"], pl: "Biwak", en: "Camping", de: "Zelten", limit: -0.02),
        .init(prompts: ["a carnival or Halloween costume party for kids"], pl: "Bal przebierańców", en: "Dress-up day", de: "Kostümfest", months: [1, 2, 3, 10], limit: -0.014),
        .init(prompts: ["Easter eggs in a basket", "an Easter egg hunt"], pl: "Wielkanoc", en: "Easter", de: "Ostern", months: [3, 4], limit: -0.007),
        .init(prompts: ["a concert stage with a crowd"], pl: "Koncert", en: "Concert", de: "Konzert", limit: 0),
        .init(prompts: ["an autumn forest with colourful leaves"], pl: "Jesień", en: "Autumn", de: "Herbst", months: [9, 10, 11], limit: 0.01),
        .init(prompts: ["a child on a playground"], pl: "Plac zabaw", en: "Playground", de: "Spielplatz", limit: 0.017),
        .init(prompts: ["kids having a sleepover at home"], pl: "Nocowanie", en: "Sleepover", de: "Übernachtung", limit: 0.005),
    ]
    static let nothing = ["a photo of a person", "a photo of a child", "a photo of a street", "a photo of a room", "a selfie", "a photo outdoors", "a family photo", "a photo of food"]

    /// Days that have a name in every calendar.
    static func holiday(_ a: Double, _ b: Double) -> Occasion? {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        guard b - a < 3.5 * 86400 else { return nil }
        let x = cal.dateComponents([.month, .day], from: Date(timeIntervalSince1970: a)), y = cal.dateComponents([.month, .day], from: Date(timeIntervalSince1970: b))
        if x.month == 12, y.month == 12, x.day! >= 23, x.day! <= 26, y.day! <= 27 { return .init(prompts: [], pl: "Święta", en: "Christmas", de: "Weihnachten") }
        if (x.month == 12 && x.day! >= 30) || (x.month == 1 && x.day! == 1), (y.month == 1 && y.day! <= 2) || y.day! == 31 { return .init(prompts: [], pl: "Nowy Rok", en: "New Year", de: "Neujahr") }
        return nil
    }

    static func guess(_ c: [Candidate]) -> Occasion? {
        guard let clip = Sight.shared else { return nil }
        let top = c.sorted { $0.score > $1.score }.prefix(60).filter { !$0.emb.isEmpty }
        guard top.count >= 5 else { return nil }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let month = cal.component(.month, from: Date(timeIntervalSince1970: top.map(\.date).sorted()[top.count / 2]))
        let none = nothing.map { clip.embed($0) }
        var best: (Double, Occasion)?
        for o in all where o.months.contains(month) {
            let p = o.prompts.map { clip.embed($0) }
            // share of pictures that clearly show it
            let hits = top.filter { x in
                let a = p.map { Sight.dot($0, x.emb) }.max() ?? 0, b = none.map { Sight.dot($0, x.emb) }.max() ?? 0
                return a > b + o.limit
            }.count
            let r = Double(hits) / Double(top.count)
            if r > best?.0 ?? 0.27 { best = (r, o) }
        }
        return best?.1
    }
}
