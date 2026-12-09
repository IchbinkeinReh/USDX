// Was iPhone- und CarPlay-Seite teilen: Serveradresse, Zugangsdaten,
// Liederliste.

import Foundation
import Security
import USDXKern

extension Notification.Name {
    /// Neue Zugangsdaten - CarPlay baut dann seine Listen neu.
    static let zugangGeaendert = Notification.Name("USDXZugangGeaendert")
    /// Die Liederliste ist (neu) da.
    static let katalogGeladen = Notification.Name("USDXKatalogGeladen")
}

enum Umgebung {

    /// Aus Info.plist (USDXServer), gesetzt ueber USDX_SERVER in project.yml.
    static let basis: URL = {
        let text = Bundle.main.object(forInfoDictionaryKey: "USDXServer") as? String ?? ""
        return URL(string: text.isEmpty ? "https://ultrastar.ichbinkeinreh.de/" : text)!
    }()

    static let server = Server(basis: basis, zugang: Schluesselbund.zugang)

    static func setzeZugang(_ zugang: Zugangsdaten) {
        Schluesselbund.zugang = zugang
        server.zugang = zugang
        NotificationCenter.default.post(name: .zugangGeaendert, object: nil)
        Task { await KatalogQuelle.shared.aktualisiere() }
    }
}

/// Benutzer und Passwort der Basic-Anmeldung vor dem Dienst. Liegen im
/// Schluesselbund, damit CarPlay sie auch bei gesperrtem iPhone hat
/// (kSecAttrAccessibleAfterFirstUnlock).
enum Schluesselbund {

    private static let dienst = "ultrastar-anmeldung"

    static var zugang: Zugangsdaten? {
        get {
            let frage: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: dienst,
                kSecReturnAttributes as String: true,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            var ergebnis: CFTypeRef?
            guard SecItemCopyMatching(frage as CFDictionary, &ergebnis) == errSecSuccess,
                  let eintrag = ergebnis as? [String: Any],
                  let benutzer = eintrag[kSecAttrAccount as String] as? String,
                  let daten = eintrag[kSecValueData as String] as? Data,
                  let passwort = String(data: daten, encoding: .utf8) else { return nil }
            return Zugangsdaten(benutzer: benutzer, passwort: passwort)
        }
        set {
            let suche: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: dienst]
            SecItemDelete(suche as CFDictionary)
            guard let newValue else { return }
            var neu = suche
            neu[kSecAttrAccount as String] = newValue.benutzer
            neu[kSecValueData as String] = Data(newValue.passwort.utf8)
            neu[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(neu as CFDictionary, nil)
        }
    }
}

/// Haelt die Liederliste: sofort die gespeicherte, im Hintergrund die
/// aktuelle, sobald sich am Server etwas geaendert hat.
@MainActor
final class KatalogQuelle {

    static let shared = KatalogQuelle()

    private(set) var katalog: Katalog?
    private(set) var fehler: Error?
    private var laeuft = false

    private let datei = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("katalog.json")

    private init() {
        katalog = Katalog.gespeichert(in: datei)
    }

    /// Holt die Liste neu, wenn sich der Serverstand geaendert hat.
    func aktualisiere() async {
        guard !laeuft, Umgebung.server.zugang != nil else { return }
        laeuft = true
        defer { laeuft = false }
        do {
            if let katalog, try await Umgebung.server.stand() == katalog.stand { return }
            let neu = try await Katalog.lade(von: Umgebung.server)
            try? FileManager.default.createDirectory(at: datei.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? neu.speichere(in: datei)
            katalog = neu
            fehler = nil
        } catch {
            fehler = error
        }
        NotificationCenter.default.post(name: .katalogGeladen, object: nil)
    }
}

/// Zuletzt im Auto gesungene Lieder, neueste zuerst.
enum Verlauf {
    private static let schluessel = "zuletztGesungen"
    private static let hoechstens = 30

    static var lieder: [LiedEintrag] {
        guard let daten = UserDefaults.standard.data(forKey: schluessel) else { return [] }
        return (try? JSONDecoder().decode([LiedEintrag].self, from: daten)) ?? []
    }

    static func merke(_ lied: LiedEintrag) {
        var liste = lieder.filter { $0.index != lied.index }
        liste.insert(lied, at: 0)
        if let daten = try? JSONEncoder().encode(Array(liste.prefix(hoechstens))) {
            UserDefaults.standard.set(daten, forKey: schluessel)
        }
    }
}
