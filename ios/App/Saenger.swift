// Spielt ein Lied im Auto und laesst den Liedtext mitlaufen.
//
// CarPlay erlaubt Audio-Apps keine eigene Zeichenflaeche - nur Listen und die
// Anzeige "Wird gespielt". Der Text laeuft deshalb ueber die Angaben zum
// laufenden Titel (MPNowPlayingInfoCenter): oben die Zeile, die jetzt dran
// ist, darunter die naechste. Dieselben Angaben zeigt auch der
// Sperrbildschirm. Ausserdem gibt es den ganzen Text als Liste, in der die
// laufende Zeile markiert ist (CarPlaySzene).

import AVFoundation
import MediaPlayer
import UIKit
import USDXKern

extension Notification.Name {
    /// Lied, Zeile oder Abspielzustand haben sich geaendert.
    static let saengerGeaendert = Notification.Name("USDXSaengerGeaendert")
}

@MainActor
final class Saenger {

    static let shared = Saenger()

    enum Zustand: Equatable {
        case still
        case laedt(LiedEintrag)
        case singt(LiedEintrag)
        case fehler(String)
    }

    private(set) var zustand: Zustand = .still
    private(set) var lied: Lied?
    private(set) var eintrag: LiedEintrag?
    /// Welche Zeile der ersten Stimme gerade dran ist (-1: noch keine).
    private(set) var zeile = -1
    /// Ob die Spur ohne Gesang laeuft. Gewuenscht ist sie von Haus aus -
    /// gesungen wird ja selbst; gemerkt ueber den Neustart hinaus.
    private(set) var karaoke = UserDefaults.standard.object(forKey: "karaoke") as? Bool ?? true {
        didSet { UserDefaults.standard.set(karaoke, forKey: "karaoke") }
    }
    /// Ob es zum Lied eine Spur ohne Gesang gibt (bis zum ersten Versuch: ja).
    private(set) var hatKaraoke = true
    /// Lieder, bei denen der Server keine Karaoke-Spur hatte (404).
    private var ohneKaraoke = Set<Int>()

    private var spieler: AVPlayer?
    private var beobachter: Any?
    private var endeBeobachter: NSObjectProtocol?
    private var titelbild: MPMediaItemArtwork?
    private var ladeAuftrag: Task<Void, Never>?

    /// Hier liegen die entschluesselten Tondateien. Nur ein paar, damit der
    /// Speicher des Telefons nicht volllaeuft (siehe raeumeAuf).
    private let ablage: URL = {
        let ordner = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("lieder")
        try? FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        return ordner
    }()

    private init() {
        richteFernbedienungEin()
    }

    var isPlaying: Bool { spieler?.timeControlStatus == .playing }

    // MARK: - Singen

    func singe(_ eintrag: LiedEintrag) {
        ladeAuftrag?.cancel()
        halteAn(vergessen: true)
        self.eintrag = eintrag
        zustand = .laedt(eintrag)
        melde()
        ladeAuftrag = Task { await lade(eintrag, karaoke: karaoke, ab: nil) }
    }

    /// Zwischen Original und Karaoke wechseln, an derselben Stelle weiter.
    func wechsleTonspur() {
        guard let eintrag, case .singt = zustand else { return }
        guard karaoke || hatKaraoke else { return }
        karaoke.toggle()
        let stelle = spieler?.currentTime().seconds
        ladeAuftrag?.cancel()
        ladeAuftrag = Task { await lade(eintrag, karaoke: karaoke, ab: stelle) }
    }

    func umschalten() {
        guard let spieler else { return }
        if spieler.timeControlStatus == .playing { spieler.pause() } else { spieler.play() }
        aktualisiereAnzeige()
    }

    /// Zu einer Zeile springen (aus der Textliste in CarPlay).
    func springe(zuZeile index: Int) {
        guard let lied, let zeit = lied.zeit(zeile: index) else { return }
        // Etwas Vorlauf, damit man den Einsatz nicht verpasst.
        spieler?.seek(to: CMTime(seconds: max(0, zeit - 1.5), preferredTimescale: 600))
    }

    func halteAn(vergessen: Bool = false) {
        spieler?.pause()
        if let beobachter { spieler?.removeTimeObserver(beobachter) }
        beobachter = nil
        if let endeBeobachter { NotificationCenter.default.removeObserver(endeBeobachter) }
        endeBeobachter = nil
        spieler = nil
        if vergessen {
            lied = nil
            zeile = -1
            titelbild = nil
        }
        zustand = .still
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        melde()
    }

    private func lade(_ eintrag: LiedEintrag, karaoke: Bool, ab stelle: Double?) async {
        let server = Umgebung.server
        do {
            if lied == nil {
                lied = try await server.lied(eintrag.index)
                if let bild = try? await server.titelbild(eintrag.index), let image = UIImage(data: bild) {
                    titelbild = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                }
            }
            guard let lied, !Task.isCancelled else { return }

            // Die Endung braucht AVPlayer, um das Format zu erkennen (m4a/mp3).
            let endung = (lied.tondatei as NSString).pathExtension.lowercased()
            func datei(_ art: Dateiart) -> URL {
                ablage.appendingPathComponent("\(eintrag.index)-\(art.weg).\(endung.isEmpty ? "m4a" : endung)")
            }
            let gewuenscht: Dateiart = karaoke && !ohneKaraoke.contains(eintrag.index) ? .karaoke : .audio
            var geladen = gewuenscht
            if !FileManager.default.fileExists(atPath: datei(gewuenscht).path) {
                // Erst unter vorlaeufigem Namen: Ob es die Karaoke-Spur gibt,
                // weiss man erst nach der Antwort.
                let vorlaeufig = ablage.appendingPathComponent("\(eintrag.index)-laden")
                geladen = try await server.ladeTon(eintrag.index, karaoke: gewuenscht == .karaoke, nach: vorlaeufig)
                try? FileManager.default.removeItem(at: datei(geladen))
                try FileManager.default.moveItem(at: vorlaeufig, to: datei(geladen))
            }
            guard !Task.isCancelled else { return }
            if gewuenscht == .karaoke && geladen == .audio { ohneKaraoke.insert(eintrag.index) }
            hatKaraoke = !ohneKaraoke.contains(eintrag.index)
            self.karaoke = geladen == .karaoke
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: datei(geladen).path)
            raeumeAuf(behalte: datei(geladen))

            let erstesMal = stelle == nil
            spiele(datei(geladen), ab: stelle ?? lied.singStart, ende: lied.singEnde)
            zustand = .singt(eintrag)
            if erstesMal {
                Verlauf.merke(eintrag)
                // Wie die Weboberflaeche zaehlen; der Durchgang ist je Auffuehrung neu.
                let gezaehlt = geladen
                Task.detached { await server.zaehle(eintrag.index, art: gezaehlt, durchgang: UUID().uuidString) }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            zustand = .fehler((error as? ServerFehler)?.description ?? error.localizedDescription)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
        melde()
    }

    private func spiele(_ datei: URL, ab start: Double, ende: Double?) {
        let warSpielend = spieler == nil || isPlaying
        if let beobachter { spieler?.removeTimeObserver(beobachter) }
        if let endeBeobachter { NotificationCenter.default.removeObserver(endeBeobachter) }
        spieler?.pause()

        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try? AVAudioSession.sharedInstance().setActive(true)

        let element = AVPlayerItem(url: datei)
        if let ende { element.forwardPlaybackEndTime = CMTime(seconds: ende, preferredTimescale: 600) }
        let spieler = AVPlayer(playerItem: element)
        spieler.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        self.spieler = spieler

        // Zehnmal je Sekunde reicht fuer zeilenweise Anzeige.
        beobachter = spieler.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] zeit in
            MainActor.assumeIsolated { self?.zeitVergangen(zeit.seconds) }
        }
        endeBeobachter = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: element, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.halteAn() }
        }
        if warSpielend { spieler.play() }
        zeile = -1
        zeitVergangen(start)
    }

    private func zeitVergangen(_ sekunden: Double) {
        guard let lied, sekunden.isFinite else { return }
        let stand = lied.textstand(zeit: sekunden)
        if (stand?.index ?? -1) != zeile {
            zeile = stand?.index ?? -1
            melde()
        }
        aktualisiereAnzeige()
    }

    // MARK: - Anzeige

    /// Die Zeilen fuer "Wird gespielt": beim Solo die laufende und die
    /// naechste, beim Duett je Stimme die laufende.
    func anzeigezeilen() -> (oben: String, unten: String) {
        guard let lied else { return ("", "") }
        let sekunden = spieler?.currentTime().seconds ?? 0
        if lied.istDuett && lied.spuren.count > 1 {
            let eins = lied.textstand(zeit: sekunden, spur: 0)?.jetzt ?? ""
            let zwei = lied.textstand(zeit: sekunden, spur: 1)?.jetzt ?? ""
            return ("\(lied.spuren[0].name): \(eins)", "\(lied.spuren[1].name): \(zwei)")
        }
        let stand = lied.textstand(zeit: sekunden)
        return (stand?.jetzt ?? "", stand?.danach ?? "")
    }

    private var letzteAnzeige: (String, String)?

    private func aktualisiereAnzeige() {
        guard let eintrag, let spieler else { return }
        let (oben, unten) = anzeigezeilen()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: oben.isEmpty ? "♪ \(eintrag.title)" : oben,
            MPMediaItemPropertyArtist: unten.isEmpty ? " " : unten,
            MPMediaItemPropertyAlbumTitle: "\(eintrag.artist) – \(eintrag.title)\(karaoke ? " (Karaoke)" : "")",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: spieler.currentTime().seconds,
            MPNowPlayingInfoPropertyPlaybackRate: spieler.rate,
        ]
        if let dauer = spieler.currentItem?.duration.seconds, dauer.isFinite { info[MPMediaItemPropertyPlaybackDuration] = dauer }
        if let titelbild { info[MPMediaItemPropertyArtwork] = titelbild }
        // Nur bei neuem Text alles neu setzen; sonst laeuft die Zeit ohnehin
        // anhand der Rate von selbst weiter.
        let neu = (oben, unten)
        if letzteAnzeige.map({ $0 != neu }) ?? true || MPNowPlayingInfoCenter.default().nowPlayingInfo == nil {
            letzteAnzeige = neu
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        } else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] = spieler.rate
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] = spieler.currentTime().seconds
        }
        MPNowPlayingInfoCenter.default().playbackState = spieler.rate > 0 ? .playing : .paused
    }

    private func melde() {
        NotificationCenter.default.post(name: .saengerGeaendert, object: self)
    }

    // MARK: - Fernbedienung (Lenkrad, Sperrbildschirm, CarPlay)

    private func richteFernbedienungEin() {
        let befehle = MPRemoteCommandCenter.shared()
        befehle.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.spieler?.play(); self?.aktualisiereAnzeige() }
            return .success
        }
        befehle.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.spieler?.pause(); self?.aktualisiereAnzeige() }
            return .success
        }
        befehle.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.umschalten() }
            return .success
        }
        befehle.changePlaybackPositionCommand.addTarget { [weak self] ereignis in
            guard let ereignis = ereignis as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated {
                self?.spieler?.seek(to: CMTime(seconds: ereignis.positionTime, preferredTimescale: 600))
            }
            return .success
        }
        // Vor/Zurueck springen zeilenweise - am Lenkrad das Naheliegende.
        befehle.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.zeile >= 0 else { return }
                self.springe(zuZeile: self.zeile + 1)
            }
            return .success
        }
        befehle.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.springe(zuZeile: max(0, self.zeile - 1))
            }
            return .success
        }
    }

    /// Behaelt die zuletzt gespielten Dateien, raeumt den Rest weg.
    private func raeumeAuf(behalte aktuell: URL) {
        let dateien = (try? FileManager.default.contentsOfDirectory(at: ablage, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let alt = dateien.filter { $0 != aktuell && $0.pathExtension != "teil" }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for datei in alt.dropFirst(10) { try? FileManager.default.removeItem(at: datei) }
    }
}
