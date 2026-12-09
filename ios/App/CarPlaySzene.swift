// Die Oberflaeche im Auto.
//
// CarPlay gibt Audio-Apps nur Vorlagen: Listen, Raster, Reiter und "Wird
// gespielt". Ein Suchfeld gibt es fuer sie nicht (CPSearchTemplate ist
// Navigations-Apps vorbehalten) - gesucht wird per Siri ("Spiele Waterloo in
// UltraStar", siehe SiriSuche) und gestoebert ueber Interpret, Genre,
// Sprache und Jahrzehnt.
//
// Reiter:
//   Interpreten  A-Z -> Interpreten -> Lieder
//   Entdecken    Siri-Hinweis, Zufall, Duette, Genres, Sprachen, Jahrzehnte
//   Zuletzt      zuletzt im Auto gesungen

import CarPlay
import UIKit
import USDXKern

@MainActor
final class CarPlaySzene: UIResponder, CPTemplateApplicationSceneDelegate {

    private var steuerung: CPInterfaceController?
    private var textliste: CPListTemplate?
    private var karaokeKnopf: CPNowPlayingImageButton?
    private var beobachter: [NSObjectProtocol] = []

    // MARK: - Verbinden

    func templateApplicationScene(_ szene: CPTemplateApplicationScene, didConnect steuerung: CPInterfaceController) {
        self.steuerung = steuerung
        richteWirdGespieltEin()
        let zentrale = NotificationCenter.default
        beobachter = [
            zentrale.addObserver(forName: .katalogGeladen, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.baueReiter() }
            },
            zentrale.addObserver(forName: .zugangGeaendert, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.baueReiter() }
            },
            zentrale.addObserver(forName: .saengerGeaendert, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saengerGeaendert() }
            },
        ]
        baueReiter()
        Task { await KatalogQuelle.shared.aktualisiere() }
    }

    func templateApplicationScene(_ szene: CPTemplateApplicationScene, didDisconnectInterfaceController steuerung: CPInterfaceController) {
        beobachter.forEach(NotificationCenter.default.removeObserver)
        beobachter = []
        self.steuerung = nil
        textliste = nil
    }

    // MARK: - Reiter

    private func baueReiter() {
        guard let steuerung else { return }
        guard Umgebung.server.zugang != nil else {
            let hinweis = CPListTemplate(title: "UltraStar", sections: [CPListSection(items: [
                CPListItem(text: "Bitte zuerst am iPhone anmelden", detailText: "App öffnen und Benutzer und Passwort eingeben"),
            ])])
            steuerung.setRootTemplate(hinweis, animated: false, completion: nil)
            return
        }
        guard let katalog = KatalogQuelle.shared.katalog else {
            let text = KatalogQuelle.shared.fehler.map { "Liederliste nicht geladen: \(beschreibe($0))" } ?? "Liederliste wird geladen …"
            let laden = CPListTemplate(title: "UltraStar", sections: [CPListSection(items: [CPListItem(text: text, detailText: nil)])])
            steuerung.setRootTemplate(laden, animated: false, completion: nil)
            return
        }

        let interpreten = CPListTemplate(title: "Interpreten", sections: [CPListSection(items: katalog.buchstaben.map { b in
            eintrag(b == "#" ? "0–9 und Zeichen" : b) { [weak self] in self?.zeigeBuchstabe(b, katalog) }
        })])
        interpreten.tabTitle = "Interpreten"
        interpreten.tabImage = UIImage(systemName: "person.2")

        let entdecken = CPListTemplate(title: "Entdecken", sections: entdeckenAbschnitte(katalog))
        entdecken.tabTitle = "Entdecken"
        entdecken.tabImage = UIImage(systemName: "sparkles")

        let zuletzt = CPListTemplate(title: "Zuletzt", sections: [])
        zuletzt.tabTitle = "Zuletzt"
        zuletzt.tabImage = UIImage(systemName: "clock")
        fuelleZuletzt(zuletzt, katalog)

        let reiter = CPTabBarTemplate(templates: [interpreten, entdecken, zuletzt])
        reiter.delegate = self
        steuerung.setRootTemplate(reiter, animated: false, completion: nil)
    }

    private func entdeckenAbschnitte(_ katalog: Katalog) -> [CPListSection] {
        let siri = CPListItem(text: "Suchen: „Hey Siri, spiele … in UltraStar“",
                              detailText: "Titel oder Interpret sagen – das Lied startet gleich")
        siri.setImage(UIImage(systemName: "mic"))
        let zufall = eintrag("Zufallslied", bild: "dice") {
            if let lied = katalog.lieder.randomElement() { Saenger.shared.singe(lied) }
        }
        let duette = eintrag("Duette", detail: "\(katalog.duette.count) Lieder", bild: "person.2.wave.2") { [weak self] in
            self?.zeigeLieder("Duette", katalog.duette)
        }
        return [
            CPListSection(items: [siri, zufall, duette]),
            CPListSection(items: gruppenEintraege(katalog.genres), header: "Genres", sectionIndexTitle: nil),
            CPListSection(items: gruppenEintraege(katalog.sprachen), header: "Sprachen", sectionIndexTitle: nil),
            CPListSection(items: gruppenEintraege(katalog.jahrzehnte), header: "Jahrzehnte", sectionIndexTitle: nil),
        ]
    }

    private func gruppenEintraege(_ gruppen: [Katalog.Gruppe]) -> [CPListItem] {
        // Eine Liste darf nur so lang sein, wie CarPlay erlaubt; die
        // groessten Gruppen zuerst, der Rest bleibt per Siri erreichbar.
        gruppen.prefix(min(40, CPListTemplate.maximumItemCount)).map { gruppe in
            eintrag(gruppe.name, detail: "\(gruppe.lieder.count) Lieder") { [weak self] in
                self?.zeigeLieder(gruppe.name, gruppe.lieder)
            }
        }
    }

    private func fuelleZuletzt(_ liste: CPListTemplate, _ katalog: Katalog) {
        // Die Nummern gelten nur fuer einen Serverstand - frisch nachschlagen.
        let lieder = Verlauf.lieder.compactMap { alt in
            katalog.lieder.first { $0.artist == alt.artist && $0.title == alt.title }
        }
        let eintraege = lieder.isEmpty
            ? [CPListItem(text: "Noch nichts gesungen", detailText: "Hier erscheinen die zuletzt gesungenen Lieder")]
            : lieder.map(liedEintrag)
        liste.updateSections([CPListSection(items: eintraege)])
    }

    // MARK: - Listen

    private func zeigeBuchstabe(_ buchstabe: String, _ katalog: Katalog) {
        let gruppen = katalog.interpreten(unter: buchstabe)
        let grenze = CPListTemplate.maximumItemCount
        let eintraege = gruppen.map { gruppe in
            eintrag(gruppe.name, detail: gruppe.lieder.count == 1 ? gruppe.lieder[0].title : "\(gruppe.lieder.count) Lieder") { [weak self] in
                if gruppe.lieder.count == 1 { Saenger.shared.singe(gruppe.lieder[0]) } else { self?.zeigeLieder(gruppe.name, gruppe.lieder) }
            }
        }
        if eintraege.count <= grenze {
            push(CPListTemplate(title: buchstabe, sections: [CPListSection(items: eintraege)]))
            return
        }
        // Zu viele fuer eine Liste: in Abschnitte nach den ersten zwei
        // Buchstaben ("Sa", "Sc", ...) teilen und davor eine Auswahl setzen.
        var teile = [(String, [CPListItem])]()
        for (gruppe, item) in zip(gruppen, eintraege) {
            let k = String(Katalog.falte(gruppe.name).filter { $0.isLetter || $0.isNumber }.prefix(2)).capitalized
            if teile.last?.0 == k { teile[teile.count - 1].1.append(item) } else { teile.append((k, [item])) }
        }
        push(CPListTemplate(title: buchstabe, sections: [CPListSection(items: teile.map { teil in
            eintrag(teil.0, detail: "\(teil.1.count) Interpreten") { [weak self] in
                self?.push(CPListTemplate(title: teil.0, sections: [CPListSection(items: Array(teil.1.prefix(grenze)))]))
            }
        }.prefix(grenze).map { $0 })]))
    }

    private func zeigeLieder(_ titel: String, _ lieder: [LiedEintrag]) {
        let grenze = CPListTemplate.maximumItemCount
        var eintraege = lieder.prefix(grenze).map(liedEintrag)
        if lieder.count > grenze {
            eintraege[grenze - 1] = CPListItem(text: "… und \(lieder.count - grenze + 1) weitere",
                                               detailText: "Per Siri gezielt suchen")
        }
        push(CPListTemplate(title: titel, sections: [CPListSection(items: eintraege)]))
    }

    private func liedEintrag(_ lied: LiedEintrag) -> CPListItem {
        let detail = [lied.artist, lied.duet == true ? "Duett" : nil, lied.year.flatMap { $0 > 0 ? String($0) : nil }]
            .compactMap { $0 }.joined(separator: " · ")
        let item = eintrag(lied.title, detail: detail) { Saenger.shared.singe(lied) }
        if case .singt(let laufend) = Saenger.shared.zustand, laufend.index == lied.index { item.isPlaying = true }
        return item
    }

    private func eintrag(_ text: String, detail: String? = nil, bild: String? = nil, _ aktion: @escaping () -> Void) -> CPListItem {
        let item = CPListItem(text: text, detailText: detail)
        if let bild { item.setImage(UIImage(systemName: bild)) }
        item.handler = { _, fertig in
            aktion()
            fertig()
        }
        return item
    }

    private func push(_ vorlage: CPTemplate) {
        steuerung?.pushTemplate(vorlage, animated: true, completion: nil)
    }

    // MARK: - Wird gespielt

    private func richteWirdGespieltEin() {
        let vorlage = CPNowPlayingTemplate.shared
        vorlage.isUpNextButtonEnabled = true
        vorlage.upNextTitle = "Liedtext"
        vorlage.add(self)
        let knopf = CPNowPlayingImageButton(image: UIImage(systemName: "music.mic")!) { _ in
            Saenger.shared.wechsleTonspur()
        }
        karaokeKnopf = knopf
        vorlage.updateNowPlayingButtons([knopf])
    }

    private func saengerGeaendert() {
        let saenger = Saenger.shared
        switch saenger.zustand {
        case .laedt:
            zeigeWirdGespielt()
        case .singt:
            zeigeWirdGespielt()
            karaokeKnopf?.isEnabled = saenger.hatKaraoke
            karaokeKnopf?.isSelected = saenger.karaoke
            aktualisiereTextliste()
        case .fehler(let text):
            let hinweis = CPAlertTemplate(titleVariants: ["Lied lässt sich nicht laden", text], actions: [
                CPAlertAction(title: "OK", style: .cancel) { [weak self] _ in self?.steuerung?.dismissTemplate(animated: true, completion: nil) },
            ])
            steuerung?.presentTemplate(hinweis, animated: true, completion: nil)
        case .still:
            break
        }
    }

    private func zeigeWirdGespielt() {
        guard let steuerung, steuerung.topTemplate !== CPNowPlayingTemplate.shared,
              steuerung.topTemplate !== textliste else { return }
        steuerung.pushTemplate(CPNowPlayingTemplate.shared, animated: true, completion: nil)
    }

    /// Der ganze Text als Liste; die laufende Zeile traegt das
    /// Wiedergabe-Zeichen. Antippen springt dorthin.
    private func zeigeTextliste() {
        let liste = CPListTemplate(title: Saenger.shared.eintrag?.title ?? "Liedtext", sections: [])
        textliste = liste
        aktualisiereTextliste()
        push(liste)
    }

    private func aktualisiereTextliste() {
        guard let liste = textliste, let lied = Saenger.shared.lied else { return }
        let laufend = Saenger.shared.zeile
        let grenze = CPListTemplate.maximumItemCount
        let zeilen = lied.spuren[0].zeilen
        // Ab einer Zeile vor der laufenden, damit sie oben steht - CarPlay
        // laesst eine Liste nicht von aussen scrollen.
        let von = min(max(0, laufend - 1), max(0, zeilen.count - grenze))
        let items = zeilen.indices.dropFirst(von).prefix(grenze).map { i -> CPListItem in
            let item = eintrag(zeilen[i].text.isEmpty ? "…" : zeilen[i].text) { Saenger.shared.springe(zuZeile: i) }
            item.isPlaying = i == laufend
            return item
        }
        liste.updateSections([CPListSection(items: items)])
    }

    private func beschreibe(_ fehler: Error) -> String {
        (fehler as? ServerFehler)?.description ?? fehler.localizedDescription
    }
}

extension CarPlaySzene: CPNowPlayingTemplateObserver {
    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ vorlage: CPNowPlayingTemplate) {
        MainActor.assumeIsolated { zeigeTextliste() }
    }
}

extension CarPlaySzene: CPTabBarTemplateDelegate {
    nonisolated func tabBarTemplate(_ reiter: CPTabBarTemplate, didSelect vorlage: CPTemplate) {
        MainActor.assumeIsolated {
            if let liste = vorlage as? CPListTemplate, liste.tabTitle == "Zuletzt", let katalog = KatalogQuelle.shared.katalog {
                fuelleZuletzt(liste, katalog)
            }
        }
    }
}
