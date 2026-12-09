// Am iPhone: die Weboberflaeche, unveraendert, in einer WKWebView.
//
// Drei Dinge muessen dafuer stimmen, sonst bleibt das Singen stumm:
//
//   * App-gebundene Domain (WKAppBoundDomains in Info.plist und
//     limitsNavigationsToAppBoundDomains): Nur dann gibt es in einer
//     WKWebView Dienstarbeiter - und ohne den keinen Ton, weil Lieddateien
//     nur verschluesselt kommen (WEB.md, "Warum ein Dienstarbeiter").
//   * Die Basic-Anmeldung des Vorschalt-Servers beantwortet die App selbst,
//     mit den Daten aus dem Schluesselbund - dieselben braucht CarPlay.
//   * Das Mikrofon gibt die App ohne zweite Rueckfrage frei; gefragt hat
//     iOS schon (NSMicrophoneUsageDescription).

import UIKit
import USDXKern
import WebKit

final class WebAnsicht: UIViewController {

    private var web: WKWebView!
    private var fehlerAnsicht: UIView?
    private var mikrofonBeobachter: NSKeyValueObservation?

    override func loadView() {
        let einstellungen = WKWebViewConfiguration()
        einstellungen.limitsNavigationsToAppBoundDomains = true
        einstellungen.allowsInlineMediaPlayback = true
        einstellungen.mediaTypesRequiringUserActionForPlayback = []
        if #available(iOS 16.4, *) { einstellungen.preferences.isElementFullscreenEnabled = true }

        web = WKWebView(frame: .zero, configuration: einstellungen)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.scrollView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 16.4, *) { web.isInspectable = true }

        let neuLaden = UIRefreshControl()
        neuLaden.addTarget(self, action: #selector(ladeNeu), for: .valueChanged)
        web.scrollView.refreshControl = neuLaden

        // Waehrend gesungen wird (Mikrofon an), soll das Display nicht ausgehen.
        mikrofonBeobachter = web.observe(\.microphoneCaptureState, options: [.new]) { web, _ in
            DispatchQueue.main.async { UIApplication.shared.isIdleTimerDisabled = web.microphoneCaptureState == .active }
        }

        view = web
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        web.load(URLRequest(url: Umgebung.basis))
    }

    @objc private func ladeNeu() {
        fehlerAnsicht?.removeFromSuperview()
        fehlerAnsicht = nil
        if web.url == nil { web.load(URLRequest(url: Umgebung.basis)) } else { web.reload() }
    }

    // MARK: - Anmeldung

    /// Fragt Benutzer und Passwort ab und prueft sie am Server, bevor sie
    /// in den Schluesselbund kommen.
    private func frageZugang(hinweis: String?, fertig: @escaping (Zugangsdaten?) -> Void) {
        let frage = UIAlertController(title: "Anmelden bei UltraStar",
                                      message: hinweis ?? "Benutzer und Passwort wie im Browser.",
                                      preferredStyle: .alert)
        frage.addTextField { feld in
            feld.placeholder = "Benutzer"
            feld.text = Schluesselbund.zugang?.benutzer
            feld.textContentType = .username
            feld.autocapitalizationType = .none
            feld.autocorrectionType = .no
        }
        frage.addTextField { feld in
            feld.placeholder = "Passwort"
            feld.isSecureTextEntry = true
            feld.textContentType = .password
        }
        frage.addAction(UIAlertAction(title: "Abbrechen", style: .cancel) { _ in fertig(nil) })
        frage.addAction(UIAlertAction(title: "Anmelden", style: .default) { [weak self, weak frage] _ in
            let zugang = Zugangsdaten(benutzer: frage?.textFields?[0].text ?? "", passwort: frage?.textFields?[1].text ?? "")
            Task { @MainActor in
                let probe = Server(basis: Umgebung.basis, zugang: zugang)
                do {
                    try await probe.pruefeAnmeldung()
                    Umgebung.setzeZugang(zugang)
                    fertig(zugang)
                } catch {
                    let text = (error as? ServerFehler)?.description ?? error.localizedDescription
                    self?.frageZugang(hinweis: text, fertig: fertig)
                }
            }
        })
        present(frage, animated: true)
    }

    private func zeigeFehler(_ fehler: Error) {
        fehlerAnsicht?.removeFromSuperview()
        let ansicht = UIStackView()
        ansicht.axis = .vertical
        ansicht.spacing = 16
        ansicht.alignment = .center
        ansicht.translatesAutoresizingMaskIntoConstraints = false
        let text = UILabel()
        text.text = "UltraStar ist gerade nicht erreichbar.\n\(fehler.localizedDescription)"
        text.textColor = .white
        text.numberOfLines = 0
        text.textAlignment = .center
        let knopf = UIButton(type: .system, primaryAction: UIAction(title: "Erneut versuchen") { [weak self] _ in self?.ladeNeu() })
        ansicht.addArrangedSubview(text)
        ansicht.addArrangedSubview(knopf)
        view.addSubview(ansicht)
        NSLayoutConstraint.activate([
            ansicht.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ansicht.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            ansicht.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
        ])
        fehlerAnsicht = ansicht
    }
}

extension WebAnsicht: WKNavigationDelegate {

    func webView(_ web: WKWebView, didReceive anfrage: URLAuthenticationChallenge,
                 completionHandler fertig: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard anfrage.protectionSpace.authenticationMethod == NSURLAuthenticationMethodHTTPBasic else {
            fertig(.performDefaultHandling, nil)
            return
        }
        if anfrage.previousFailureCount == 0, let zugang = Schluesselbund.zugang {
            fertig(.useCredential, URLCredential(user: zugang.benutzer, password: zugang.passwort, persistence: .forSession))
            return
        }
        let hinweis = anfrage.previousFailureCount > 0 ? "Benutzer oder Passwort stimmen nicht." : nil
        frageZugang(hinweis: hinweis) { zugang in
            guard let zugang else { return fertig(.cancelAuthenticationChallenge, nil) }
            fertig(.useCredential, URLCredential(user: zugang.benutzer, password: zugang.passwort, persistence: .forSession))
        }
    }

    /// Links nach draussen (etwa im Impressum) im Browser oeffnen - in der
    /// App ginge es ohnehin nicht, sie ist an eine Domain gebunden.
    func webView(_ web: WKWebView, decidePolicyFor aktion: WKNavigationAction,
                 decisionHandler entscheide: @escaping (WKNavigationActionPolicy) -> Void) {
        if let ziel = aktion.request.url, let host = ziel.host, host != Umgebung.basis.host,
           ["http", "https", "mailto", "tel"].contains(ziel.scheme ?? "") {
            UIApplication.shared.open(ziel)
            return entscheide(.cancel)
        }
        if let ziel = aktion.request.url, ["mailto", "tel"].contains(ziel.scheme ?? "") {
            UIApplication.shared.open(ziel)
            return entscheide(.cancel)
        }
        entscheide(.allow)
    }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        web.scrollView.refreshControl?.endRefreshing()
    }

    func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError fehler: Error) {
        web.scrollView.refreshControl?.endRefreshing()
        if (fehler as NSError).code == NSURLErrorCancelled { return }
        zeigeFehler(fehler)
    }

    func webViewWebContentProcessDidTerminate(_ web: WKWebView) {
        web.reload()
    }
}

extension WebAnsicht: WKUIDelegate {

    @available(iOS 15.0, *)
    func webView(_ web: WKWebView, requestMediaCapturePermissionFor herkunft: WKSecurityOrigin, initiatedByFrame rahmen: WKFrameInfo,
                 type art: WKMediaCaptureType, decisionHandler entscheide: @escaping (WKPermissionDecision) -> Void) {
        entscheide(herkunft.host == Umgebung.basis.host ? .grant : .deny)
    }

    func webView(_ web: WKWebView, runJavaScriptAlertPanelWithMessage text: String, initiatedByFrame rahmen: WKFrameInfo,
                 completionHandler fertig: @escaping () -> Void) {
        let hinweis = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        hinweis.addAction(UIAlertAction(title: "OK", style: .default) { _ in fertig() })
        present(hinweis, animated: true)
    }

    func webView(_ web: WKWebView, runJavaScriptConfirmPanelWithMessage text: String, initiatedByFrame rahmen: WKFrameInfo,
                 completionHandler fertig: @escaping (Bool) -> Void) {
        let frage = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        frage.addAction(UIAlertAction(title: "Abbrechen", style: .cancel) { _ in fertig(false) })
        frage.addAction(UIAlertAction(title: "OK", style: .default) { _ in fertig(true) })
        present(frage, animated: true)
    }

    func webView(_ web: WKWebView, runJavaScriptTextInputPanelWithPrompt text: String, defaultText vorgabe: String?,
                 initiatedByFrame rahmen: WKFrameInfo, completionHandler fertig: @escaping (String?) -> Void) {
        let frage = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        frage.addTextField { $0.text = vorgabe }
        frage.addAction(UIAlertAction(title: "Abbrechen", style: .cancel) { _ in fertig(nil) })
        frage.addAction(UIAlertAction(title: "OK", style: .default) { [weak frage] _ in fertig(frage?.textFields?.first?.text) })
        present(frage, animated: true)
    }
}
