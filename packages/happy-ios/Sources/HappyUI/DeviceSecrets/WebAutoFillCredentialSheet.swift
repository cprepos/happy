#if canImport(UIKit)
import Foundation
import HappyCore
import UIKit
import WebKit

// Ours (addons): device secret handoff, EXPERIMENT. A sign-in form in a web
// view whose page origin is the site itself, to see whether iOS AutoFill
// (the QuickType bar) then offers the password manager's login for that
// site at once, without the share sheet.
//
// Isolation rules (hard requirement, see `SecretDeliverySink.swift`):
// - The value goes AutoFill -> the page's two inputs -> one script message
//   -> `Credential` -> a sink, and nowhere else. The message body is read
//   once, inside the handler, and dropped as it returns; its strings can't
//   be zeroed, so nothing keeps them. The inputs are blanked by script the
//   moment the credential is made, and the web view is torn down.
// - No logging in this file, and no analytics: this sheet is carved out of
//   the app's event collection. Never add an `Analytics.shared` call, a
//   print, an error report or a script that forwards anything here.
// - The page is ours, loaded from a string. Nothing else loads: a
//   non-persistent data store (no cookies, storage or cache on disk), a
//   content rule list blocking every subresource, a CSP allowing only the
//   inline style and script, and a navigation delegate that cancels every
//   navigation after the first. The base URL only gives the page the
//   site's origin, so AutoFill matches the site; nothing is fetched from it.
// - The page is covered while the app is in the background, so the app
//   switcher's snapshot (kept on disk) holds no username.
// - The hint is the agent's words: untrusted, shown natively as such (never
//   put into the page), and never used to pick a vault item.

/// A page sheet holding a web sign-in form at the site's own origin, which
/// the user's password manager fills through iOS AutoFill.
@MainActor
final class WebAutoFillCredentialSheet: UIViewController, UIAdaptivePresentationControllerDelegate, WKNavigationDelegate {
    /// What the sheet ended with: a login, or the user asking for the
    /// fallback (the find-login share sheet) instead.
    enum Outcome: Sendable {
        case credential(Credential)
        case fallback
    }

    /// The page's URL for `site`: `<scheme>://<host>[:port]/login`, for
    /// http and https sites only; nil otherwise (a `vnc://` desktop).
    static func pageURL(for site: DeviceSecretSite) -> URL? {
        guard let components = URLComponents(string: site.urlString),
              let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http"
        else { return nil }
        return URL(string: site.urlString + "/login")
    }

    /// Shows the sheet over `presenter` (or whatever it is already
    /// presenting) and returns what the user approved, or `.fallback` once
    /// the sheet is fully gone when they tap `fallbackTitle`'s button.
    /// Throws `PasswordManagerError.cancelled` when they back out or the
    /// calling task is cancelled, and `.unavailable` when `presenter` isn't
    /// on screen or the site isn't http(s).
    static func present(on presenter: UIViewController, site: DeviceSecretSite, hint: DeviceSecretHint,
                        origin: DeviceSecretOrigin, fallbackTitle: String?) async throws -> Outcome {
        guard !Task.isCancelled else { throw PasswordManagerError.cancelled }
        guard let pageURL = pageURL(for: site) else { throw PasswordManagerError.unavailable }
        var top = presenter
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let host = top
        guard host.viewIfLoaded?.window != nil else { throw PasswordManagerError.unavailable }

        let rules = await blockingRules()
        guard !Task.isCancelled else { throw PasswordManagerError.cancelled }

        let sheet = WebAutoFillCredentialSheet(site: site, pageURL: pageURL, hint: hint, origin: origin,
                                               fallbackTitle: fallbackTitle, rules: rules)
        let navigation = UINavigationController(rootViewController: sheet)
        navigation.modalPresentationStyle = .pageSheet
        if let controller = navigation.sheetPresentationController {
            controller.detents = [.large()]
            controller.prefersGrabberVisible = true
        }
        navigation.presentationController?.delegate = sheet

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                sheet.continuation = continuation
                host.present(navigation, animated: true)
            }
        } onCancel: {
            Task { @MainActor in sheet.finish(.failure(PasswordManagerError.cancelled)) }
        }
    }

    // MARK: Content rules

    /// Blocks every load but the page itself. The document is from a
    /// string, never fetched, so "document" is left out only so WebKit
    /// can't refuse the page; the navigation delegate cancels any other, and
    /// the page's CSP (`default-src 'none'`) covers fetch and sockets.
    private static let rulesJSON = """
    [{"trigger":{"url-filter":".*","resource-type":["image","style-sheet","script","font","raw","svg-document","media","popup","ping"]},"action":{"type":"block"}}]
    """
    private static let rulesIdentifier = "happy.device-secrets.web-autofill.block-all"
    private static var compiledRules: WKContentRuleList?

    /// The compiled rule list; nil if WebKit won't compile it (the CSP and
    /// the navigation delegate still hold then).
    private static func blockingRules() async -> WKContentRuleList? {
        if let compiledRules { return compiledRules }
        let list = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: rulesIdentifier, encodedContentRuleList: rulesJSON)
        compiledRules = list
        return list
    }

    // MARK: State

    /// The script message's name.
    private static let handlerName = "happyLogin"

    private let site: DeviceSecretSite
    private let pageURL: URL
    private let hint: DeviceSecretHint
    private let origin: DeviceSecretOrigin
    private let fallbackTitle: String?
    private let rules: WKContentRuleList?
    private var continuation: CheckedContinuation<Outcome, Error>?
    /// Set once the sheet is gone or going, so it is dismissed only once.
    private var dismissed = false
    /// Set once the page's own load has been let through; every navigation
    /// after it is cancelled.
    private var pageLoadStarted = false

    private var webView: WKWebView?
    private let cover = UIView()

    private init(site: DeviceSecretSite, pageURL: URL, hint: DeviceSecretHint, origin: DeviceSecretOrigin,
                 fallbackTitle: String?, rules: WKContentRuleList?) {
        self.site = site
        self.pageURL = pageURL
        self.hint = hint
        self.origin = origin
        self.fallbackTitle = fallbackTitle
        self.rules = rules
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: View

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.title = WebAutoFillSheetText.title
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.finish(.failure(PasswordManagerError.cancelled))
        })

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let controller = WKUserContentController()
        if let rules { controller.add(rules) }
        controller.add(MessageRelay(owner: self), name: Self.handlerName)
        configuration.userContentController = controller
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.dataDetectorTypes = []
        configuration.allowsInlineMediaPlayback = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true

        let web = WKWebView(frame: .zero, configuration: configuration)
        web.navigationDelegate = self
        web.allowsLinkPreview = false
        web.allowsBackForwardNavigationGestures = false
        web.isInspectable = false
        web.isOpaque = false
        web.backgroundColor = .systemBackground
        web.scrollView.backgroundColor = .systemBackground
        web.translatesAutoresizingMaskIntoConstraints = false
        webView = web

        var rows: [UIView] = []
        if origin == .agent { rows.append(hintBox()) }
        rows.append(web)
        if let fallbackTitle { rows.append(fallbackButton(fallbackTitle)) }
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        cover.backgroundColor = .systemBackground
        cover.isHidden = true
        cover.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(cover)

        let margins = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            cover.topAnchor.constraint(equalTo: view.topAnchor),
            cover.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            cover.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        let center = NotificationCenter.default
        // Covered before iOS takes the app switcher's snapshot.
        center.addObserver(self, selector: #selector(enteredBackground), name: UIScene.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(enteringForeground), name: UIScene.willEnterForegroundNotification, object: nil)

        // The base URL gives the page the site's origin; nothing is fetched.
        web.loadHTMLString(WebAutoFillPage.html(host: site.name), baseURL: pageURL)
    }

    private func hintBox() -> UIView {
        let badge = UILabel()
        badge.text = WebAutoFillSheetText.requestedByAgent
        badge.font = .preferredFont(forTextStyle: .caption1)
        badge.adjustsFontForContentSizeCategory = true
        badge.textColor = .secondaryLabel

        var rows: [UIView] = [badge]
        if let label = Self.untrusted(hint.label) {
            let line = UILabel()
            line.text = "\u{201C}\(label)\u{201D}"
            line.font = .preferredFont(forTextStyle: .subheadline)
            line.adjustsFontForContentSizeCategory = true
            line.textColor = .secondaryLabel
            line.numberOfLines = 3
            rows.append(line)
        }

        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.spacing = 4
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14)
        stack.backgroundColor = .secondarySystemBackground
        stack.layer.cornerRadius = 12
        stack.layer.cornerCurve = .continuous
        stack.isAccessibilityElement = true
        stack.accessibilityLabel = rows.compactMap { ($0 as? UILabel)?.text }.joined(separator: ", ")
        return stack
    }

    private func fallbackButton(_ title: String) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = title
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.finish(.success(.fallback))
        })
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    /// The agent's text, one line, at most 120 characters; nil when blank.
    private static func untrusted(_ text: String?) -> String? {
        guard let text else { return nil }
        let flat = String(text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : Character($0) })
            .trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { return nil }
        return flat.count > 120 ? String(flat.prefix(119)) + "\u{2026}" : flat
    }

    // MARK: Navigation

    /// Lets the page's own load through once, in the main frame; cancels
    /// everything else (links, form posts, reloads, frames, redirects).
    /// The first main-frame load can only be ours (nothing else has run
    /// yet); its URL isn't compared, as WebKit may normalize the base URL.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let isPage = !pageLoadStarted
            && action.targetFrame?.isMainFrame == true
            && action.navigationType == .other
        if isPage { pageLoadStarted = true }
        return isPage ? .allow : .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(PasswordManagerError.cancelled))
    }

    // MARK: Filling

    /// The page's message: `{username, password}`. Read straight into the
    /// credential; the dictionary goes as this returns.
    fileprivate func received(_ message: WKScriptMessage) {
        guard continuation != nil, message.frameInfo.isMainFrame,
              let fields = message.body as? [String: Any] else { return }
        let username = (fields["username"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let password = (fields["password"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard username != nil || password != nil else { return }
        let credential = Credential(username: username, password: password, totp: nil)
        finish(.success(.credential(credential)))
    }

    /// Drops the page: the message handler removed at once (no second
    /// message), the inputs blanked by script, then loading stopped and the
    /// web view out of the hierarchy. The script's completion holds the
    /// web view until the inputs are blank.
    private func tearDownWebView() {
        guard let web = webView else { return }
        webView = nil
        web.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName)
        web.navigationDelegate = nil
        web.endEditing(true)
        web.isHidden = true
        web.evaluateJavaScript(WebAutoFillPage.clearScript) { _, _ in
            web.stopLoading()
            web.configuration.userContentController.removeAllContentRuleLists()
            web.removeFromSuperview()
        }
    }

    /// Resolves once: blanks and drops the page, dismisses the sheet unless
    /// it is already gone, and resumes the caller. `.fallback` resumes only
    /// once the sheet is fully gone, so the next sheet can be presented.
    private func finish(_ result: Result<Outcome, Error>) {
        guard let continuation else {
            // A credential nobody will take is wiped at once.
            if case .success(.credential(let credential)) = result { credential.wipe() }
            return
        }
        self.continuation = nil
        tearDownWebView()
        viewIfLoaded?.endEditing(true)
        let waitsForDismissal: Bool
        if case .success(.fallback) = result { waitsForDismissal = true } else { waitsForDismissal = false }
        guard !dismissed else { return continuation.resume(with: result) }
        dismissed = true
        let dismissing = navigationController ?? self
        if waitsForDismissal {
            dismissing.dismiss(animated: true) { continuation.resume(with: result) }
        } else {
            dismissing.dismiss(animated: true)
            continuation.resume(with: result)
        }
    }

    // MARK: Presentation

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        dismissed = true
        finish(.failure(PasswordManagerError.cancelled))
    }

    @objc private func enteredBackground() {
        cover.isHidden = false
        view.bringSubviewToFront(cover)
    }

    @objc private func enteringForeground() {
        cover.isHidden = true
    }
}

/// Passes the page's message on without the user content controller
/// keeping the sheet alive (it retains its handlers).
private final class MessageRelay: NSObject, WKScriptMessageHandler {
    weak var owner: WebAutoFillCredentialSheet?

    init(owner: WebAutoFillCredentialSheet) {
        self.owner = owner
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { owner?.received(message) }
    }
}

/// The sign-in page: inline style and script only, light and dark.
private enum WebAutoFillPage {
    /// Blanks both inputs and stops a pending auto-send.
    static let clearScript = "window.happyClear && window.happyClear();"

    static func html(host: String) -> String {
        let site = escape(host)
        return """
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; form-action 'none'; base-uri 'none'">
        <meta name="color-scheme" content="light dark">
        <meta name="referrer" content="no-referrer">
        <title>Sign in to \(site)</title>
        <style>
        :root { color-scheme: light dark; --bg: #ffffff; --fg: #000000; --muted: #6c6c70; --field: #f2f2f7; --line: #c6c6c8; --accent: #007aff; }
        @media (prefers-color-scheme: dark) {
          :root { --bg: #000000; --fg: #ffffff; --muted: #98989f; --field: #1c1c1e; --line: #38383a; --accent: #0a84ff; }
        }
        html, body { margin: 0; padding: 0; background: var(--bg); color: var(--fg); }
        body { font: -apple-system-body; padding: 8px 4px 24px; -webkit-text-size-adjust: 100%; }
        h1 { font: -apple-system-headline; font-size: 1.25em; margin: 0 0 6px; word-break: break-all; }
        p { color: var(--muted); margin: 0 0 18px; }
        label { display: block; font: -apple-system-subheadline; color: var(--muted); margin: 0 0 4px; }
        input { box-sizing: border-box; width: 100%; font: -apple-system-body; font-size: 17px; padding: 11px 12px; margin: 0 0 14px; border: 1px solid var(--line); border-radius: 10px; background: var(--field); color: var(--fg); }
        input:focus { outline: none; border-color: var(--accent); }
        button { width: 100%; font: -apple-system-headline; font-size: 17px; padding: 12px; border: 0; border-radius: 12px; background: var(--accent); color: #ffffff; }
        </style>
        </head>
        <body>
        <form id="f" method="post" action="/login" autocomplete="on" novalidate>
        <h1>Sign in to \(site)</h1>
        <p>Tap a field, then pick your login above the keyboard.</p>
        <label for="u">Username</label>
        <input id="u" name="username" type="text" autocomplete="username" autocapitalize="none" autocorrect="off" spellcheck="false" autofocus>
        <label for="p">Password</label>
        <input id="p" name="password" type="password" autocomplete="current-password" autocapitalize="none" autocorrect="off" spellcheck="false">
        <button type="submit">Use</button>
        </form>
        <script>
        (function () {
          var f = document.getElementById('f'), u = document.getElementById('u'), p = document.getElementById('p');
          var timer = null, sent = false, filled = false, lengths = { u: 0, p: 0 };
          function send() {
            if (sent || (!u.value && !p.value)) { return; }
            sent = true;
            clearTimeout(timer);
            window.webkit.messageHandlers.happyLogin.postMessage({ username: u.value, password: p.value });
          }
          // A jump of more than one character is AutoFill (or a paste)
          // filling the form; typed by hand, the user taps Use.
          function changed(event) {
            var key = event.target === u ? 'u' : 'p', length = event.target.value.length;
            if (length - lengths[key] > 1) { filled = true; }
            lengths[key] = length;
            clearTimeout(timer);
            if (filled && u.value && p.value) { timer = setTimeout(send, 300); }
          }
          u.addEventListener('input', changed);
          p.addEventListener('input', changed);
          u.addEventListener('change', changed);
          p.addEventListener('change', changed);
          f.addEventListener('submit', function (event) { event.preventDefault(); send(); });
          window.happyClear = function () {
            clearTimeout(timer);
            sent = true;
            u.value = '';
            p.value = '';
            lengths = { u: 0, p: 0 };
          };
          u.focus();
        })();
        </script>
        </body>
        </html>
        """
    }

    /// The host, safe as HTML text.
    private static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(character)
            }
        }
        return out
    }
}

/// The sheet's words. Kept here, with the sheet, so the flow stays in its
/// own files.
private enum WebAutoFillSheetText {
    static let title = "Sign-In Request"
    static let requestedByAgent = "Requested by the agent (unverified)"
}
#endif
