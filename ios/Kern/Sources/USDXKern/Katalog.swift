// Die ganze Liederliste, einmal geholt und auf dem Geraet gehalten.
//
// Warum nicht jedes Mal den Server fragen: Im Auto gibt es keine Tastatur
// (CarPlay erlaubt Audio-Apps kein Suchfeld), gesucht wird per Siri und
// gestoebert ueber Interpret, Genre, Sprache und Jahrzehnt. Das alles
// braucht die ganze Liste, und die ist mit knapp dreissigtausend Liedern ein
// paar Megabyte - einmal geholt, dann bis zur naechsten Aenderung am Server
// (/api/status) aus dem Speicher.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct Katalog: Codable, Equatable {

    /// Kennung des Serverstands (/api/status); aendert sie sich, wird neu geholt.
    public let stand: String
    public let lieder: [LiedEintrag]

    public init(stand: String, lieder: [LiedEintrag]) {
        self.stand = stand
        self.lieder = lieder
    }

    // MARK: - Laden

    /// Holt die ganze Liste, 200 je Anfrage (mehr gibt der Server nicht her).
    public static func lade(von server: Server, fortschritt: ((Int, Int) -> Void)? = nil) async throws -> Katalog {
        let stand = try await server.stand()
        var lieder = [LiedEintrag]()
        var gesamt = Int.max
        while lieder.count < gesamt {
            let seite = try await server.lieder(ab: lieder.count, hoechstens: 200)
            gesamt = seite.total
            if seite.songs.isEmpty { break }
            lieder += seite.songs
            fortschritt?(lieder.count, gesamt)
        }
        return Katalog(stand: stand, lieder: lieder)
    }

    public static func gespeichert(in datei: URL) -> Katalog? {
        guard let daten = try? Data(contentsOf: datei) else { return nil }
        return try? JSONDecoder().decode(Katalog.self, from: daten)
    }

    public func speichere(in datei: URL) throws {
        try JSONEncoder().encode(self).write(to: datei, options: .atomic)
    }

    // MARK: - Suchen

    /// Kleingeschrieben, ohne Akzente: "Ärzte" findet man auch als "arzte".
    public static func falte(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .replacingOccurrences(of: "ß", with: "ss")
    }

    /// Lieder, in deren Interpret und Titel alle Woerter vorkommen. Vorn,
    /// was genau passt: erst Titel oder Interpret gleich der Suche, dann
    /// Anfaenge, dann der Rest.
    public func suche(_ text: String, interpret: String? = nil, hoechstens: Int = 50) -> [LiedEintrag] {
        let woerter = Katalog.falte(text).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let gesuchterInterpret = interpret.map(Katalog.falte)
        guard !woerter.isEmpty || gesuchterInterpret != nil else { return [] }
        let ganz = woerter.joined(separator: " ")

        var treffer = [(rang: Int, lied: LiedEintrag)]()
        for lied in lieder {
            let titel = Katalog.falte(lied.title)
            let kuenstler = Katalog.falte(lied.artist)
            if let gesuchterInterpret, !kuenstler.contains(gesuchterInterpret) { continue }
            let beides = kuenstler + " " + titel
            guard woerter.allSatisfy({ beides.contains($0) }) else { continue }
            let rang: Int
            if ganz.isEmpty { rang = 2 }
            else if titel == ganz || kuenstler == ganz { rang = 0 }
            else if titel.hasPrefix(ganz) || kuenstler.hasPrefix(ganz) { rang = 1 }
            else { rang = 2 }
            treffer.append((rang, lied))
        }
        // Die Liste ist schon nach Interpret und Titel sortiert; die stabile
        // Sortierung erhaelt das innerhalb eines Rangs.
        return Array(treffer.enumerated().sorted { ($0.element.rang, $0.offset) < ($1.element.rang, $1.offset) }
            .prefix(hoechstens).map(\.element.lied))
    }

    // MARK: - Stoebern

    /// Der Buchstabe, unter dem ein Interpret steht: A-Z, alles andere "#".
    public static func buchstabe(_ name: String) -> String {
        guard let erstes = falte(name).first(where: { $0.isLetter || $0.isNumber }) else { return "#" }
        let gross = String(erstes).uppercased()
        return ("A"..."Z").contains(gross) && gross.count == 1 ? gross : "#"
    }

    /// Die Buchstaben, unter denen es Interpreten gibt, "#" zuletzt.
    public var buchstaben: [String] {
        let alle = Set(lieder.map { Katalog.buchstabe($0.artist) })
        return alle.sorted { ($0 == "#" ? "\u{FFFF}" : $0) < ($1 == "#" ? "\u{FFFF}" : $1) }
    }

    /// Interpreten unter einem Buchstaben, jeweils mit ihren Liedern.
    public func interpreten(unter buchstabe: String) -> [Gruppe] {
        gruppen(lieder.filter { Katalog.buchstabe($0.artist) == buchstabe }) { [$0.artist] }
    }

    public var genres: [Gruppe] {
        gruppen(lieder) { ($0.genre ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            .sorted { $0.lieder.count > $1.lieder.count }
    }

    public var sprachen: [Gruppe] {
        gruppen(lieder) { [$0.language ?? ""] }.sorted { $0.lieder.count > $1.lieder.count }
    }

    /// "1980er", "2010er" ... neueste zuerst.
    public var jahrzehnte: [Gruppe] {
        gruppen(lieder) { lied in
            guard let jahr = lied.year, jahr >= 1900 else { return [] }
            return ["\(jahr / 10 * 10)er"]
        }.sorted { $0.name > $1.name }
    }

    public var duette: [LiedEintrag] { lieder.filter { $0.duet == true } }

    public struct Gruppe: Equatable {
        public let name: String
        public let lieder: [LiedEintrag]
    }

    /// Gruppiert nach den Namen, die schluessel liefert; Gross- und
    /// Kleinschreibung und Akzente zaehlen nicht, der erste Name gibt die
    /// Schreibweise vor. Leere Namen fallen weg.
    private func gruppen(_ auswahl: [LiedEintrag], _ schluessel: (LiedEintrag) -> [String]) -> [Gruppe] {
        var reihenfolge = [String]()
        var namen = [String: String]()
        var inhalt = [String: [LiedEintrag]]()
        for lied in auswahl {
            for name in schluessel(lied) where !name.isEmpty {
                let k = Katalog.falte(name)
                if inhalt[k] == nil {
                    reihenfolge.append(k)
                    namen[k] = name
                }
                inhalt[k, default: []].append(lied)
            }
        }
        return reihenfolge.map { Gruppe(name: namen[$0]!, lieder: inhalt[$0]!) }
    }
}

extension Server {
    /// Kennung des Serverstands: Anzahl, Stand und Fassung aus /api/status.
    public func stand() async throws -> String {
        let daten = try await status()
        guard let json = try? JSONSerialization.jsonObject(with: daten) as? [String: Any] else {
            throw ServerFehler.ungueltigeAntwort("/api/status")
        }
        return ["songs", "stand", "version"].map { json[$0].map { "\($0)" } ?? "" }.joined(separator: "/")
    }
}
