// Einstieg. Zwei Szenen (Info.plist, UIApplicationSceneManifest): das
// iPhone mit der Weboberflaeche (PhoneSzene) und das Auto (CarPlaySzene).

import Intents
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {

    func application(_ application: UIApplication, didFinishLaunchingWithOptions optionen: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Task { await KatalogQuelle.shared.aktualisiere() }
        return true
    }

    // MARK: - Siri

    func application(_ application: UIApplication, handlerFor absicht: INIntent) -> Any? {
        absicht is INPlayMediaIntent ? SiriSuche() : nil
    }

    /// Die Absicht kommt mit .handleInApp hierher zurueck: jetzt singen.
    func application(_ application: UIApplication, handle absicht: INIntent,
                     completionHandler fertig: @escaping (INIntentResponse) -> Void) {
        guard let spielen = absicht as? INPlayMediaIntent else {
            fertig(INPlayMediaIntentResponse(code: .failure, userActivity: nil))
            return
        }
        Task { @MainActor in
            await KatalogQuelle.shared.aktualisiere()
            let ok = SiriSuche.singe(spielen)
            fertig(INPlayMediaIntentResponse(code: ok ? .success : .failureUnknownMediaType, userActivity: nil))
        }
    }
}

final class PhoneSzene: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?

    func scene(_ szene: UIScene, willConnectTo sitzung: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let fenster = szene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: fenster)
        window.rootViewController = WebAnsicht()
        window.makeKeyAndVisible()
        self.window = window
        // Einmal fragen, damit "Hey Siri, spiele ... in UltraStar" im Auto geht.
        // Ohne Siri-Berechtigung (neu signiert, LiveContainer) wirft
        // INPreferences eine Objective-C-Ausnahme - dann eben ohne Siri.
        if let ausnahme = Ausnahme_versuche({
            if INPreferences.siriAuthorizationStatus() == .notDetermined {
                INPreferences.requestSiriAuthorization { _ in }
            }
        }) {
            NSLog("Siri nicht verfuegbar: %@", ausnahme.reason ?? ausnahme.name.rawValue)
        }
    }
}
