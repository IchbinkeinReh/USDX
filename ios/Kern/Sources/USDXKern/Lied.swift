// Liest das UltraStar-Liedformat (.txt) - so weit, wie es fuer den
// mitlaufenden Liedtext gebraucht wird.
//
// Deckungsgleich mit web/js/song.js (und damit src/base/USong.pas). Die
// Stellen, an denen man sich sicher vertut, stehen dort im Kopfkommentar;
// die wichtigsten:
//
//   * #BPM wird intern MIT VIER MULTIPLIZIERT.
//   * Im Relativmodus zaehlt der Versatz JE SPUR.
//   * Das Leerzeichen am Ende einer Silbe gehoert zur Silbe - nicht trimmen.

import Foundation

public struct Note: Equatable {
    public let start: Int
    public let laenge: Int
    public let text: String
}

public struct Zeile: Equatable {
    public let startSchlag: Int
    public var noten: [Note]

    /// Der Text zum Lesen: "~" markiert im Format nur eine gehaltene Silbe.
    public var text: String {
        noten.map(\.text).joined()
            .replacingOccurrences(of: "~", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Schlag, an dem die letzte Note ausklingt.
    var endSchlag: Int {
        guard let letzte = noten.last else { return startSchlag }
        return letzte.start + letzte.laenge
    }
}

public struct Spur: Equatable {
    public var name: String
    public var zeilen: [Zeile] = []
}

public enum LiedFehler: Error, Equatable {
    case spurwechselImSololied(String)
    case unbekannteSpur(String)
}

public struct Lied {
    public private(set) var kopf: [String: String] = [:]
    public private(set) var spuren: [Spur] = []
    public private(set) var istDuett = false
    /// Bereits mal vier, wie USDX intern rechnet.
    public private(set) var bpm: Double = 0
    /// Millisekunden.
    public private(set) var gap: Double = 0

    public var titel: String { kopf["TITLE"] ?? "" }
    public var interpret: String { kopf["ARTIST"] ?? "" }
    public var tondatei: String { kopf["AUDIO"] ?? kopf["MP3"] ?? "" }
    /// #START in Sekunden.
    public var start: Double { Lied.zahl(kopf["START"]) }
    /// #END - steht in Millisekunden.
    public var ende: Double { Lied.zahl(kopf["END"]) }

    /// Schlag -> Sekunden, wie UNote.GetTimeFromBeat.
    public func zeit(schlag: Double) -> Double {
        guard bpm >= 1 else { return 0 }
        return gap / 1000 + schlag * 60 / bpm
    }

    public func schlag(zeit: Double) -> Double {
        guard bpm >= 1 else { return 0 }
        return (zeit - gap / 1000) * bpm / 60
    }

    /// Welche Zeile gehoert zu diesem Schlag? Wie lineIndexAt in song.js:
    /// Ist eine Zeile ausgesungen, gilt schon die naechste, auch wenn deren
    /// Einsatz noch bevorsteht. -1, wenn die Spur keine Zeilen hat.
    public func zeilenIndex(spur: Int = 0, schlag: Double) -> Int {
        guard spuren.indices.contains(spur) else { return -1 }
        let zeilen = spuren[spur].zeilen
        guard !zeilen.isEmpty else { return -1 }
        var index = 0
        for (i, zeile) in zeilen.enumerated() {
            if schlag >= Double(zeile.startSchlag) { index = i } else { break }
        }
        if schlag >= Double(zeilen[index].endSchlag) && index + 1 < zeilen.count { return index + 1 }
        return index
    }

    /// Ab wo das Singen beginnt, in Sekunden: ab #START, aber mindestens
    /// drei Sekunden vor der ersten Note (singStart in song.js).
    public var singStart: Double {
        let vorlauf = 3.0
        var erste = Double.infinity
        for spur in spuren {
            if let note = spur.zeilen.first?.noten.first { erste = min(erste, zeit(schlag: Double(note.start))) }
        }
        guard erste.isFinite else { return max(0, start) }
        return max(0, erste - start < vorlauf ? erste - vorlauf : start)
    }

    /// Wo das Singen endet, in Sekunden; nil = am Ende der Tondatei.
    public var singEnde: Double? { ende > 0 ? ende / 1000 : nil }

    // MARK: - Einlesen

    /// Liest die Lieddatei. Die Weboberflaeche nimmt sie als UTF-8; aeltere
    /// Dateien in Windows-1252 werden trotzdem lesbar.
    public init(daten: Data) throws {
        let text = String(data: daten, encoding: .utf8) ?? Lied.windows1252(daten)
        try self.init(text: text)
    }

    public init(text: String) throws {
        var ersteNotenzeileGesehen = false
        var aktuell: Int? = nil      // Index der laufenden Zeile in der aktuellen Spur
        var aktuelleSpur = 0
        var relativ = false
        var rel = [0, 0]

        func spur(_ index: Int) {
            while spuren.count <= index { spuren.append(Spur(name: "P\(spuren.count + 1)")) }
        }
        func beginneZeile(_ startSchlag: Int) {
            spur(aktuelleSpur)
            spuren[aktuelleSpur].zeilen.append(Zeile(startSchlag: startSchlag, noten: []))
            aktuell = spuren[aktuelleSpur].zeilen.count - 1
        }

        // Zeilen ohne Kuerzen: das Leerzeichen am Ende gehoert zur Silbe.
        let zeilen = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        for roh in zeilen {
            let zeile = roh.hasSuffix("\r") ? String(roh.dropLast()) : String(roh)
            if zeile.trimmingCharacters(in: .whitespaces).isEmpty { continue }

            if zeile.hasPrefix("#") {
                if let trenner = zeile.firstIndex(of: ":"), zeile.distance(from: zeile.startIndex, to: trenner) > 1 {
                    let schluessel = zeile[zeile.index(after: zeile.startIndex)..<trenner].trimmingCharacters(in: .whitespaces).uppercased()
                    kopf[schluessel] = zeile[zeile.index(after: trenner)...].trimmingCharacters(in: .whitespaces)
                }
                continue
            }

            let typ = zeile.first!
            if !ersteNotenzeileGesehen {
                ersteNotenzeileGesehen = true
                relativ = ["yes", "true", "1"].contains((kopf["RELATIVE"] ?? "").lowercased())
                if typ == "P" {
                    istDuett = true
                    spur(1)
                }
            }

            if typ == "E" { break }

            if typ == "P" {
                guard istDuett else { throw LiedFehler.spurwechselImSololied(zeile) }
                let nummer = Int(zeile.dropFirst().trimmingCharacters(in: .whitespaces).prefix(while: \.isNumber)) ?? 0
                guard nummer == 1 || nummer == 2 else { throw LiedFehler.unbekannteSpur(zeile) }
                aktuelleSpur = nummer - 1
                spur(aktuelleSpur)
                aktuell = nil
                continue
            }

            if typ == "-" {
                let teile = zeile.dropFirst().split(whereSeparator: \.isWhitespace)
                let p1 = teile.first.flatMap { Int($0) } ?? 0
                beginneZeile(p1 + (relativ ? rel[aktuelleSpur] : 0))
                if relativ && teile.count > 1 { rel[aktuelleSpur] += Int(teile[1]) ?? 0 }
                continue
            }

            guard ":*FRG".contains(typ) else { continue }

            // Drei Zahlen, dann der Text (der Leerzeichen enthalten darf).
            var rest = Substring(zeile.dropFirst())
            rest = rest.drop(while: { $0 == " " || $0 == "\t" })
            var zahlen = [Int]()
            for _ in 0..<3 {
                let wort = rest.prefix(while: { !$0.isWhitespace })
                guard let wert = Int(wort) else { break }
                zahlen.append(wert)
                rest = rest.dropFirst(wort.count)
                if zahlen.count < 3 { rest = rest.drop(while: { $0 == " " || $0 == "\t" }) }
            }
            guard zahlen.count == 3 else { continue }
            // Genau ein Trennzeichen vor dem Text, wie \s? in song.js.
            if let erstes = rest.first, erstes.isWhitespace { rest = rest.dropFirst() }
            let start = zahlen[0] + (relativ ? rel[aktuelleSpur] : 0)

            if aktuell == nil { beginneZeile(start) }
            spuren[aktuelleSpur].zeilen[aktuell!].noten.append(Note(start: start, laenge: zahlen[1], text: String(rest)))
        }

        bpm = Lied.zahl(kopf["BPM"]) * 4
        gap = Lied.zahl(kopf["GAP"])
        if spuren.isEmpty { spur(0) }

        let namen = [kopf["P1"] ?? kopf["DUETSINGERP1"], kopf["P2"] ?? kopf["DUETSINGERP2"]]
        for i in spuren.indices where i < namen.count {
            if let name = namen[i], !name.isEmpty { spuren[i].name = name }
        }
        for i in spuren.indices { spuren[i].zeilen.removeAll { $0.noten.isEmpty } }
        if istDuett && spuren.count > 1 && spuren[1].zeilen.isEmpty {
            spuren.removeLast(spuren.count - 1)
            istDuett = false
        }
    }

    /// Selbst umgesetzt statt String.Encoding.windowsCP1252: Das liefert
    /// unter Linux eine leere Zeichenkette statt eines Fehlers.
    static func windows1252(_ daten: Data) -> String {
        let mitte: [UInt32] = [
            0x20AC, 0x81, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8D, 0x017D, 0x8F,
            0x90, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x9D, 0x017E, 0x0178,
        ]
        var text = String.UnicodeScalarView()
        for byte in daten {
            let wert = (0x80...0x9F).contains(byte) ? mitte[Int(byte) - 0x80] : UInt32(byte)
            text.append(Unicode.Scalar(wert)!)
        }
        return String(text)
    }

    /// Liedautoren schreiben Kommazahlen mal mit Punkt, mal mit Komma.
    static func zahl(_ text: String?) -> Double {
        guard let text else { return 0 }
        let bereinigt = text.replacingOccurrences(of: ",", with: ".")
        // Wie parseFloat: fuehrende Zahl lesen, Rest ignorieren.
        let fuehrend = bereinigt.prefix { "0123456789.-+eE".contains($0) }
        return Double(fuehrend) ?? 0
    }
}

/// Was gerade zu singen ist: die laufende und die naechste Zeile.
public struct Textstand: Equatable {
    public let index: Int
    public let jetzt: String
    public let danach: String
}

extension Lied {
    /// Der Text zu dieser Stelle im Lied (Sekunden Tonzeit), wie das Spiel
    /// ihn zeigt: laufende Zeile oben, die naechste darunter.
    public func textstand(zeit: Double, spur: Int = 0) -> Textstand? {
        let i = zeilenIndex(spur: spur, schlag: schlag(zeit: zeit))
        guard i >= 0 else { return nil }
        let zeilen = spuren[spur].zeilen
        return Textstand(index: i, jetzt: zeilen[i].text, danach: i + 1 < zeilen.count ? zeilen[i + 1].text : "")
    }

    /// Wann eine Zeile beginnt, in Sekunden Tonzeit.
    public func zeit(zeile: Int, spur: Int = 0) -> Double? {
        guard spuren.indices.contains(spur), spuren[spur].zeilen.indices.contains(zeile),
              let note = spuren[spur].zeilen[zeile].noten.first else { return nil }
        return zeit(schlag: Double(note.start))
    }
}
