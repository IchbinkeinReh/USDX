import Foundation
import XCTest
@testable import USDXKern
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

final class ChaCha20Tests: XCTestCase {

    let key = (0..<32).map { UInt8($0) }

    /// RFC 8439, 2.3.2 - und dasselbe, was web/js/krypto.js rechnet.
    func testBlockWieRFC8439() {
        let block = ChaCha20.block(key: key, nonce: [0, 0, 0, 9, 0, 0, 0, 0x4a, 0, 0, 0, 0], counter: 1)
        XCTAssertEqual(hex(block), "10f1e7e4d13b5915500fdd1fa32071c4c7d1f4c733c068030422aa9ac3d46c4ed2826446079faa0914c2d705d98b02a2b5129cd1de164eb9cbd083e8a2503c4e")
    }

    /// Einmalwerte wie nonceForFile in krypto.js (Werte von dort).
    func testEinmalwert() {
        XCTAssertEqual(hex(ChaCha20.nonce(liedIndex: 4711, art: .karaoke)), "060000006712000000000000")
        XCTAssertEqual(hex(ChaCha20.nonce(liedIndex: 1 << 40 + 5, art: .audio)), "010000000500000000010000")
    }

    /// Ein Stueck mitten aus der Datei (Stelle 1000, nicht auf einer
    /// Blockgrenze) - Vergleichswert aus krypto.js.
    func testStueckAbStelle() {
        var daten = (0..<150).map { UInt8(($0 * 7) & 255) }
        ChaCha20.xor(key: key, nonce: ChaCha20.nonce(liedIndex: 4711, art: .audio), offset: 1000, daten: &daten)
        XCTAssertEqual(hex(daten), "c46f5f2e70f9a422e8c9cba222ef6127688a07dd8f995f02b689c01111dffaa502b7a2f12f2055c6b06ee65b9c1d39e40f6b38466cca315c7ef49f83148244e9bb779e36056a2021ac1abf64550fc6fe7ad7dc74a0749f5b2851c13b72c2858a380bb999570a64d2ff3548a2150866b9054c0c18edeca3c0f8edef83d9b23948c569cb68c5a52e1744a4b38021839e8dc2d4e0cc28ac")
    }

    /// In Stuecken entschluesselt ergibt dasselbe wie am Stueck.
    func testStueckeGleichGanzem() {
        let klar = (0..<1000).map { UInt8(($0 * 13) & 255) }
        let nonce = ChaCha20.nonce(liedIndex: 3, art: .txt)
        var ganz = klar
        ChaCha20.xor(key: key, nonce: nonce, offset: 0, daten: &ganz)
        var stueckweise = [UInt8]()
        for (von, bis) in [(0, 63), (63, 64), (64, 500), (500, 1000)] {
            var teil = Array(klar[von..<bis])
            ChaCha20.xor(key: key, nonce: nonce, offset: von, daten: &teil)
            stueckweise += teil
        }
        XCTAssertEqual(stueckweise, ganz)
    }

    func testHex() {
        XCTAssertEqual(ChaCha20.hexZuBytes("00ffA1"), [0, 255, 0xa1])
        XCTAssertNil(ChaCha20.hexZuBytes("0"))
        XCTAssertNil(ChaCha20.hexZuBytes("zz"))
    }

    private func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }
}

final class LiedTests: XCTestCase {

    let solo = """
    #TITLE:Test
    #ARTIST:Jemand
    #MP3:test.m4a
    #BPM:300
    #GAP:1000
    : 0 4 60 Hal
    : 4 4 60 lo~
    * 8 4 62  Welt
    - 14
    : 16 4 60 Zwei
    F 20 4 0 te
    E
    """

    func testKopfUndZeilen() throws {
        let lied = try Lied(text: solo)
        XCTAssertEqual(lied.titel, "Test")
        XCTAssertEqual(lied.interpret, "Jemand")
        XCTAssertEqual(lied.tondatei, "test.m4a")
        XCTAssertEqual(lied.bpm, 1200)
        XCTAssertEqual(lied.spuren.count, 1)
        XCTAssertEqual(lied.spuren[0].zeilen.map(\.text), ["Hallo Welt", "Zweite"])
    }

    func testZeitUndAnzeige() throws {
        let lied = try Lied(text: solo)
        // GAP 1 s, 1200 Schlaege je Minute: Schlag 16 = 1,8 s.
        XCTAssertEqual(lied.zeit(schlag: 16), 1.8, accuracy: 1e-9)
        XCTAssertEqual(lied.textstand(zeit: 0)?.jetzt, "Hallo Welt")
        XCTAssertEqual(lied.textstand(zeit: 0)?.danach, "Zweite")
        // Nach dem Ende der ersten Zeile (Schlag 12 = 1,6 s) gilt schon die zweite.
        XCTAssertEqual(lied.textstand(zeit: 1.65)?.index, 1)
        XCTAssertEqual(lied.textstand(zeit: 1.65)?.danach, "")
        XCTAssertEqual(lied.singStart, 0)
        XCTAssertEqual(lied.zeit(zeile: 1)!, 1.8, accuracy: 1e-9)
    }

    func testDuettUndRelativ() throws {
        let lied = try Lied(text: """
        #BPM:100,5
        #GAP:0
        #RELATIVE:yes
        P1
        : 0 2 1 Eins
        - 4 4
        : 0 2 1 Drei
        P2
        : 0 2 1 Zwei
        E
        """)
        XCTAssertTrue(lied.istDuett)
        XCTAssertEqual(lied.bpm, 402)
        XCTAssertEqual(lied.spuren[0].zeilen.map(\.startSchlag), [0, 4])
        XCTAssertEqual(lied.spuren[0].zeilen[1].noten[0].start, 4)
        // Der Versatz zaehlt je Spur: die zweite Stimme beginnt wieder bei 0.
        XCTAssertEqual(lied.spuren[1].zeilen[0].noten[0].start, 0)
    }

    func testSpurwechselImSololied() {
        XCTAssertThrowsError(try Lied(text: "#BPM:100\n: 0 1 1 a\nP2\n: 1 1 1 b"))
    }

    func testWindows1252() throws {
        var daten = Data("#TITLE:M".utf8)
        daten.append(0xFC)   // ue in Windows-1252, kein gueltiges UTF-8
        daten.append(Data("de\n#BPM:100\n: 0 1 1 x\n".utf8))
        XCTAssertEqual(try Lied(daten: daten).titel, "M\u{fc}de")
    }

    func testInhaltsbereich() {
        let antwort = HTTPURLResponse(url: URL(string: "http://x")!, statusCode: 206, httpVersion: nil,
                                      headerFields: ["Content-Range": "bytes 8388608-16777215/20000000"])!
        XCTAssertEqual(Server.inhaltsbereich(antwort)?.anfang, 8_388_608)
        XCTAssertEqual(Server.inhaltsbereich(antwort)?.gesamt, 20_000_000)
    }
}

final class KatalogTests: XCTestCase {

    let katalog = Katalog(stand: "1", lieder: [
        LiedEintrag(index: 0, artist: "ABBA", title: "Waterloo", genre: "Pop, Disco", language: "English", year: 1974),
        LiedEintrag(index: 1, artist: "Die Ärzte", title: "Westerland", genre: "Punk", language: "German", year: 1988),
        LiedEintrag(index: 2, artist: "Udo Jürgens", title: "Griechischer Wein", genre: "Schlager", language: "German", year: 1974, duet: false),
        LiedEintrag(index: 3, artist: "Westerland Band", title: "Irgendwas", genre: "pop", language: "German", year: 2001, duet: true),
        LiedEintrag(index: 4, artist: "50 Cent", title: "In da Club", genre: "", language: "English", year: 0),
    ])

    func testSucheOhneAkzente() {
        XCTAssertEqual(katalog.suche("arzte").map(\.index), [1])
        XCTAssertEqual(katalog.suche("UDO wein").map(\.index), [2])
        XCTAssertEqual(katalog.suche("").map(\.index), [])
    }

    func testGenaueTrefferZuerst() {
        // "Westerland" ist ein Titel (genau) und Teil eines Interpreten (Anfang).
        XCTAssertEqual(katalog.suche("westerland").map(\.index), [1, 3])
    }

    func testSucheNachInterpret() {
        XCTAssertEqual(katalog.suche("", interpret: "abba").map(\.index), [0])
        XCTAssertEqual(katalog.suche("waterloo", interpret: "udo").map(\.index), [])
    }

    func testBuchstaben() {
        XCTAssertEqual(Katalog.buchstabe("Die Ärzte"), "D")
        XCTAssertEqual(Katalog.buchstabe("Ärzte"), "A")
        XCTAssertEqual(Katalog.buchstabe("50 Cent"), "#")
        XCTAssertEqual(Katalog.buchstabe("“Weird Al”"), "W")
        XCTAssertEqual(katalog.buchstaben, ["A", "D", "U", "W", "#"])
        XCTAssertEqual(katalog.interpreten(unter: "D").map(\.name), ["Die Ärzte"])
    }

    func testGruppen() {
        // "Pop" und "pop" sind dasselbe Genre, die erste Schreibweise gilt.
        XCTAssertEqual(katalog.genres.first?.name, "Pop")
        XCTAssertEqual(katalog.genres.first?.lieder.map(\.index), [0, 3])
        XCTAssertEqual(katalog.jahrzehnte.map(\.name), ["2000er", "1980er", "1970er"])
        XCTAssertEqual(katalog.duette.map(\.index), [3])
    }

    func testSpeichernUndLaden() throws {
        let datei = FileManager.default.temporaryDirectory.appendingPathComponent("katalog-test.json")
        defer { try? FileManager.default.removeItem(at: datei) }
        try katalog.speichere(in: datei)
        XCTAssertEqual(Katalog.gespeichert(in: datei), katalog)
    }
}

/// Gegen einen laufenden Dienst, nur wenn USDX_SERVER gesetzt ist (etwa
/// http://127.0.0.1:8942 auf dem Rechner, auf dem er laeuft). Laedt eine
/// Liste, eine Lieddatei und eine Tondatei und prueft, dass sie
/// entschluesselt sinnvoll aussehen.
final class ServerTests: XCTestCase {

    func testGegenLaufendenDienst() async throws {
        guard let adresse = ProcessInfo.processInfo.environment["USDX_SERVER"], let basis = URL(string: adresse) else {
            throw XCTSkip("USDX_SERVER nicht gesetzt")
        }
        let env = ProcessInfo.processInfo.environment
        let server = Server(basis: basis, zugang: Zugangsdaten(benutzer: env["USDX_BENUTZER"] ?? "", passwort: env["USDX_PASSWORT"] ?? ""))
        let seite = try await server.lieder(suche: env["USDX_SUCHE"] ?? "", hoechstens: 5)
        XCTAssertGreaterThan(seite.total, 0)
        let eintrag = try XCTUnwrap(seite.songs.first)
        let lied = try await server.lied(eintrag.index)
        XCTAssertEqual(lied.titel, eintrag.title)
        XCTAssertFalse(lied.spuren[0].zeilen.isEmpty)

        let ziel = FileManager.default.temporaryDirectory.appendingPathComponent("usdx-test-\(eintrag.index)")
        defer { try? FileManager.default.removeItem(at: ziel) }
        try await server.ladeTon(eintrag.index, karaoke: false, nach: ziel)
        let anfang = try XCTUnwrap(FileHandle(forReadingFrom: ziel).readData(ofLength: 12))
        let kennung = [UInt8](anfang)
        // m4a: "ftyp" ab Byte 4; mp3: "ID3" oder ein Rahmenkopf 0xFFEx.
        let istM4a = kennung.count >= 8 && Array(kennung[4..<8]) == Array("ftyp".utf8)
        let istMp3 = Array(kennung.prefix(3)) == Array("ID3".utf8) || (kennung[0] == 0xFF && kennung[1] & 0xE0 == 0xE0)
        XCTAssertTrue(istM4a || istMp3, "Tondatei sieht nicht entschluesselt aus: \(kennung)")
    }

    func testGanzerKatalog() async throws {
        guard let adresse = ProcessInfo.processInfo.environment["USDX_SERVER"], let basis = URL(string: adresse) else {
            throw XCTSkip("USDX_SERVER nicht gesetzt")
        }
        let server = Server(basis: basis, zugang: Zugangsdaten(benutzer: "", passwort: ""))
        let katalog = try await Katalog.lade(von: server)
        let seite = try await server.lieder(hoechstens: 1)
        XCTAssertEqual(katalog.lieder.count, seite.total)
        XCTAssertEqual(Set(katalog.lieder.map(\.index)).count, katalog.lieder.count)
        XCTAssertFalse(katalog.buchstaben.isEmpty)
        print("Katalog: \(katalog.lieder.count) Lieder, \(katalog.genres.count) Genres, Stand \(katalog.stand)")
    }
}
