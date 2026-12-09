// Spricht mit der Weboberflaeche (siehe WEB.md, Abschnitt "API").
//
// Vor dem Dienst steht eine Basic-Anmeldung (Vorschalt-Server); Ton und
// Noten kommen nur verschluesselt und nur gegen eine Sitzung heraus. Die App
// entschluesselt hier selbst, was im Browser der Dienstarbeiter (web/sw.js)
// tut.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Ein Treffer aus GET /api/songs.
public struct LiedEintrag: Codable, Equatable, Hashable {
    public let index: Int
    public let artist: String
    public let title: String
    public let genre: String?
    public let language: String?
    public let year: Int?
    public let duet: Bool?
    public let cover: Bool?

    public init(index: Int, artist: String, title: String, genre: String? = nil, language: String? = nil,
                year: Int? = nil, duet: Bool? = nil, cover: Bool? = nil) {
        self.index = index; self.artist = artist; self.title = title; self.genre = genre
        self.language = language; self.year = year; self.duet = duet; self.cover = cover
    }
}

public struct Trefferseite: Codable, Equatable {
    public let total: Int
    public let songs: [LiedEintrag]
}

/// Suchmodi wie in USearchStore.pas.
public enum Suchmodus: String, CaseIterable {
    case all, title, artist, language, edition, genre, year, creator, tags
}

public enum ServerFehler: Error, Equatable, CustomStringConvertible {
    case keineAnmeldung
    case anmeldungAbgelehnt
    case status(Int, String)
    case ungueltigeAntwort(String)

    public var description: String {
        switch self {
        case .keineAnmeldung: return "Noch keine Zugangsdaten - bitte zuerst am iPhone anmelden."
        case .anmeldungAbgelehnt: return "Benutzername oder Passwort stimmen nicht."
        case let .status(code, weg): return "Der Server antwortete \(code) auf \(weg)."
        case let .ungueltigeAntwort(was): return "Unerwartete Antwort: \(was)"
        }
    }
}

public struct Zugangsdaten: Equatable {
    public let benutzer: String
    public let passwort: String

    public init(benutzer: String, passwort: String) {
        self.benutzer = benutzer
        self.passwort = passwort
    }

    var kopfzeile: String {
        "Basic " + Data("\(benutzer):\(passwort)".utf8).base64EncodedString()
    }
}

public final class Server {

    /// Groesser schickt der Server ohnehin nicht (WEB_MAX_STUECK, 8 MB).
    static let stueck = 8 * 1024 * 1024

    public let basis: URL
    public var zugang: Zugangsdaten?
    private let session: URLSession
    private var sitzung: (sid: String, key: [UInt8])?
    private let sperre = NSLock()

    public init(basis: URL, zugang: Zugangsdaten?, session: URLSession = .shared) {
        self.basis = basis
        self.zugang = zugang
        self.session = session
    }

    // MARK: - Liste

    /// Suche, seitenweise. Der Server liefert hoechstens 200 auf einmal.
    public func lieder(suche: String = "", modus: Suchmodus = .all, ab: Int = 0, hoechstens: Int = 100) async throws -> Trefferseite {
        var teile = URLComponents(url: url("/api/songs"), resolvingAgainstBaseURL: false)!
        teile.queryItems = [
            URLQueryItem(name: "q", value: suche),
            URLQueryItem(name: "mode", value: modus.rawValue),
            URLQueryItem(name: "offset", value: String(ab)),
            URLQueryItem(name: "max", value: String(hoechstens)),
        ]
        let (daten, _) = try await hole(try anfrage(teile.url!))
        do {
            return try JSONDecoder().decode(Trefferseite.self, from: daten)
        } catch {
            throw ServerFehler.ungueltigeAntwort("/api/songs")
        }
    }

    /// Das Titelbild; offen, nicht verschluesselt. nil, wenn es keines gibt.
    public func titelbild(_ index: Int) async throws -> Data? {
        let (daten, antwort) = try await hole(try anfrage(url("/api/song/\(index)/cover")), erlaubt: [404])
        return antwort.statusCode == 404 ? nil : daten
    }

    /// GET /api/status, roh.
    public func status() async throws -> Data {
        try await hole(try anfrage(url("/api/status"))).0
    }

    /// Prueft die Zugangsdaten gegen die Liste.
    public func pruefeAnmeldung() async throws {
        _ = try await lieder(hoechstens: 1)
    }

    // MARK: - Lieddateien

    /// Die Lieddatei, entschluesselt und eingelesen.
    public func lied(_ index: Int) async throws -> Lied {
        try Lied(daten: try await entschluesselt(index, .txt))
    }

    /// Laedt die Tondatei entschluesselt nach ziel. Mit karaoke die Spur ohne
    /// Gesang, sofern es eine gibt - sonst das Original. Liefert, welche es
    /// geworden ist.
    @discardableResult
    public func ladeTon(_ index: Int, karaoke: Bool, nach ziel: URL) async throws -> Dateiart {
        if karaoke {
            do {
                try await ladeEntschluesselt(index, .karaoke, nach: ziel)
                return .karaoke
            } catch ServerFehler.status(404, _) {
                // Keine Karaoke-Spur: dann eben das Original.
            }
        }
        try await ladeEntschluesselt(index, .audio, nach: ziel)
        return .audio
    }

    /// Zaehlt das Singen wie die Weboberflaeche (zaehleAuffuehrung in
    /// game.js): ein Abruf mit Durchgang, nur das erste Byte. Fehler sind
    /// egal - die Zaehlung darf das Singen nie aufhalten.
    public func zaehle(_ index: Int, art: Dateiart, durchgang: String) async {
        guard let s = try? await aktuelleSitzung() else { return }
        var teile = URLComponents(url: url("/api/song/\(index)/\(art.weg)"), resolvingAgainstBaseURL: false)!
        teile.queryItems = [URLQueryItem(name: "sid", value: s.sid), URLQueryItem(name: "lauf", value: durchgang)]
        guard var a = try? anfrage(teile.url!) else { return }
        a.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        _ = try? await session.data(for: a)
    }

    // MARK: - Intern

    private func entschluesselt(_ index: Int, _ art: Dateiart) async throws -> Data {
        var gesammelt = Data()
        try await stueckweise(index, art) { gesammelt.append(contentsOf: $0) }
        return gesammelt
    }

    private func ladeEntschluesselt(_ index: Int, _ art: Dateiart, nach ziel: URL) async throws {
        let teil = ziel.appendingPathExtension("teil")
        try? FileManager.default.removeItem(at: teil)
        _ = FileManager.default.createFile(atPath: teil.path, contents: nil)
        let datei = try FileHandle(forWritingTo: teil)
        do {
            try await stueckweise(index, art) { try datei.write(contentsOf: $0) }
            try datei.close()
        } catch {
            try? datei.close()
            try? FileManager.default.removeItem(at: teil)
            throw error
        }
        try? FileManager.default.removeItem(at: ziel)
        try FileManager.default.moveItem(at: teil, to: ziel)
    }

    /// Holt eine geschuetzte Datei Stueck fuer Stueck per Range und reicht
    /// jedes entschluesselt weiter. Wo ein Stueck beginnt, steht in
    /// Content-Range der ANTWORT - der Server darf weniger schicken als
    /// gefragt. Eine abgelaufene Sitzung (403) wird einmal erneuert.
    private func stueckweise(_ index: Int, _ art: Dateiart, _ weiter: ([UInt8]) throws -> Void) async throws {
        let nonce = ChaCha20.nonce(liedIndex: index, art: art)
        var stelle = 0
        var neueSitzungVersucht = false
        while true {
            let s = try await aktuelleSitzung()
            var teile = URLComponents(url: url("/api/song/\(index)/\(art.weg)"), resolvingAgainstBaseURL: false)!
            teile.queryItems = [URLQueryItem(name: "sid", value: s.sid)]
            var a = try anfrage(teile.url!)
            a.setValue("bytes=\(stelle)-\(stelle + Server.stueck - 1)", forHTTPHeaderField: "Range")
            let (daten, antwort) = try await hole(a, erlaubt: [403])
            if antwort.statusCode == 403 {
                guard !neueSitzungVersucht else { throw ServerFehler.status(403, teile.path) }
                neueSitzungVersucht = true
                vergissSitzung()
                continue
            }
            let bereich = Server.inhaltsbereich(antwort)
            let anfang = bereich?.anfang ?? 0
            guard anfang == stelle || (bereich == nil && stelle == 0) else {
                throw ServerFehler.ungueltigeAntwort("Stueck ab \(anfang) statt \(stelle)")
            }
            var bytes = [UInt8](daten)
            ChaCha20.xor(key: s.key, nonce: nonce, offset: anfang, daten: &bytes)
            try weiter(bytes)
            stelle = anfang + bytes.count
            guard let gesamt = bereich?.gesamt, stelle < gesamt, !bytes.isEmpty else { return }
        }
    }

    /// "bytes 0-99/1234" -> (0, 1234). nil bei einer Antwort ohne Teilbereich.
    static func inhaltsbereich(_ antwort: HTTPURLResponse) -> (anfang: Int, gesamt: Int?)? {
        guard antwort.statusCode == 206, let kopf = antwort.value(forHTTPHeaderField: "Content-Range") else { return nil }
        let teile = kopf.lowercased().replacingOccurrences(of: "bytes", with: "").trimmingCharacters(in: .whitespaces)
            .split(separator: "/")
        guard let von = teile.first?.split(separator: "-").first.flatMap({ Int($0) }) else { return nil }
        return (von, teile.count > 1 ? Int(teile[1]) : nil)
    }

    private func aktuelleSitzung() async throws -> (sid: String, key: [UInt8]) {
        if let vorhanden = sperre.withLock({ sitzung }) { return vorhanden }

        var a = try anfrage(url("/api/session"))
        a.httpMethod = "POST"
        let (daten, _) = try await hole(a)
        struct Antwort: Decodable { let sid: String; let key: String }
        guard let d = try? JSONDecoder().decode(Antwort.self, from: daten),
              let key = ChaCha20.hexZuBytes(d.key), key.count == 32 else {
            throw ServerFehler.ungueltigeAntwort("/api/session")
        }
        sperre.withLock { sitzung = (d.sid, key) }
        return (d.sid, key)
    }

    private func vergissSitzung() {
        sperre.withLock { sitzung = nil }
    }

    private func url(_ weg: String) -> URL {
        URL(string: weg, relativeTo: basis)!.absoluteURL
    }

    private func anfrage(_ url: URL) throws -> URLRequest {
        guard let zugang else { throw ServerFehler.keineAnmeldung }
        var a = URLRequest(url: url)
        a.setValue(zugang.kopfzeile, forHTTPHeaderField: "Authorization")
        a.cachePolicy = .reloadIgnoringLocalCacheData
        a.timeoutInterval = 30
        return a
    }

    private func hole(_ a: URLRequest, erlaubt: Set<Int> = []) async throws -> (Data, HTTPURLResponse) {
        let (daten, antwort) = try await session.data(for: a)
        guard let http = antwort as? HTTPURLResponse else { throw ServerFehler.ungueltigeAntwort(a.url?.path ?? "") }
        if http.statusCode == 401 { throw ServerFehler.anmeldungAbgelehnt }
        guard (200..<300).contains(http.statusCode) || erlaubt.contains(http.statusCode) else {
            throw ServerFehler.status(http.statusCode, a.url?.path ?? "")
        }
        return (daten, http)
    }
}
