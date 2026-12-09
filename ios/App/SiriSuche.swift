// Suchen im Auto: "Hey Siri, spiele Waterloo in UltraStar".
//
// CarPlay gibt Audio-Apps kein Suchfeld; der vorgesehene Weg ist die
// Medien-Absicht von SiriKit (INPlayMediaIntent). Siri liefert, was gesagt
// wurde (Titel, Interpret oder beides), gesucht wird in der Liederliste auf
// dem Geraet, gesungen wird in der App (handleInApp).

import Intents
import USDXKern

final class SiriSuche: NSObject, INPlayMediaIntentHandling {

    func resolveMediaItems(for absicht: INPlayMediaIntent, with fertig: @escaping ([INPlayMediaMediaItemResolutionResult]) -> Void) {
        Task { @MainActor in
            await KatalogQuelle.shared.aktualisiere()
            let treffer = SiriSuche.treffer(absicht)
            guard !treffer.isEmpty else {
                fertig([.unsupported(forReason: .unsupportedMediaType)])
                return
            }
            fertig(INPlayMediaMediaItemResolutionResult.successes(with: [SiriSuche.medium(treffer[0])]))
        }
    }

    func handle(intent absicht: INPlayMediaIntent, completion fertig: @escaping (INPlayMediaIntentResponse) -> Void) {
        // Gesungen wird in der App selbst - dort laeuft der Ton.
        fertig(INPlayMediaIntentResponse(code: .handleInApp, userActivity: nil))
    }

    /// Wird aus AppDelegate.application(_:handle:completionHandler:) gerufen.
    @MainActor
    static func singe(_ absicht: INPlayMediaIntent) -> Bool {
        let katalog = KatalogQuelle.shared.katalog
        if let kennung = absicht.mediaItems?.first?.identifier, let index = Int(kennung),
           let lied = katalog?.lieder.first(where: { $0.index == index }) {
            Saenger.shared.singe(lied)
            return true
        }
        guard let lied = treffer(absicht).first else { return false }
        Saenger.shared.singe(lied)
        return true
    }

    @MainActor
    static func treffer(_ absicht: INPlayMediaIntent) -> [LiedEintrag] {
        guard let katalog = KatalogQuelle.shared.katalog else { return [] }
        let suche = absicht.mediaSearch
        let titel = suche?.mediaName ?? ""
        let interpret = suche?.artistName
        var treffer = katalog.suche(titel, interpret: interpret, hoechstens: 10)
        // Siri ordnet nicht immer richtig zu ("Waterloo von ABBA" landet mal
        // ganz im Titel) - dann alles als eine Suche.
        if treffer.isEmpty {
            treffer = katalog.suche([titel, interpret ?? ""].joined(separator: " "), hoechstens: 10)
        }
        // "Spiele etwas in UltraStar" ohne Angaben: ein Zufallslied.
        if treffer.isEmpty && titel.isEmpty && interpret == nil, let zufall = katalog.lieder.randomElement() {
            treffer = [zufall]
        }
        return treffer
    }

    static func medium(_ lied: LiedEintrag) -> INMediaItem {
        INMediaItem(identifier: String(lied.index), title: lied.title, type: .song, artwork: nil, artist: lied.artist)
    }
}
