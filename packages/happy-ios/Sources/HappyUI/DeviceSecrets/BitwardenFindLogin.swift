#if canImport(UIKit)
import Foundation
import HappyCore
import UIKit

// Ours (addons): device secret handoff, Bitwarden's "find login" action
// extension (`org.appextension.find-login-action`, the old app extension
// protocol Bitwarden for iOS still ships). The app sends the site's URL in a
// share sheet; Bitwarden lists the logins matching it, asks for Face ID, and
// hands back the one the user picks.
//
// Isolation rules (hard requirement, see `SecretDeliverySink.swift`):
// - The value goes Bitwarden -> the returned property list -> `Credential`
//   -> the caller's sink, and nowhere else. The dictionary is read once,
//   inside the item provider's callback, and dropped as it returns; its
//   strings can't be zeroed, so nothing keeps them.
// - No logging in this file, and no analytics: never add an
//   `Analytics.shared` call, a print or an error report with the result.
// - The site is only what we ask Bitwarden to match; Bitwarden matches it
//   against the item's own saved URIs. The agent can steer the page (it
//   drives the browser), but gets nothing back.

/// The site a login is asked for: the URL handed to the password manager
/// and the name shown to the user. From a page URL (`https://github.com/login`
/// gives `https://github.com`), a `vnc://<machine>` URI, or a bare host.
struct DeviceSecretSite: Equatable {
    /// Scheme and host (and port), e.g. `https://github.com`, `vnc://prep-air`.
    let urlString: String
    /// The host alone, for the sheets' words.
    let name: String

    init?(_ raw: String?) {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2048,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespaces.contains($0) })
        else { return nil }
        let text = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(), !scheme.isEmpty,
              let host = components.host?.lowercased(), !host.isEmpty
        else { return nil }
        let port = components.port.map { ":\($0)" } ?? ""
        urlString = "\(scheme)://\(host)\(port)"
        name = host
    }
}

/// Bitwarden's find-login action, shown as a share sheet from the viewer.
@MainActor
enum BitwardenFindLogin {
    /// The item type the action extension takes.
    private static let findLoginType = "org.appextension.find-login-action"
    /// What it hands back: a property list with `username` and `password`.
    nonisolated private static let resultType = "public.property-list"
    /// The app extension protocol's version, as Bitwarden expects it.
    private static let versionNumber = "184"
    /// Registered by a password manager that answers the protocol. It must
    /// be listed in `LSApplicationQueriesSchemes`, or `canOpenURL` always
    /// says no.
    private static let featureURL = URL(string: "org-appextension-feature-password-management://")

    /// The bar button the flow started from, to anchor the share sheet's
    /// popover on iPad. Set by `DeviceSecretFlow.run` for its one run; nil
    /// anchors it on the middle of the screen.
    static weak var anchor: UIBarButtonItem?

    /// Whether a password manager on this device answers the find-login
    /// action.
    static var isAvailable: Bool {
        guard let featureURL else { return false }
        return UIApplication.shared.canOpenURL(featureURL)
    }

    /// Shows the share sheet over `presenter` (or whatever it is already
    /// presenting) asking for a login for `site`, and returns what the user
    /// picked. Throws `PasswordManagerError.cancelled` when they back out,
    /// pick nothing or the calling task is cancelled, and `.unavailable`
    /// when `presenter` isn't on screen.
    static func request(for site: DeviceSecretSite, on presenter: UIViewController) async throws -> Credential {
        guard !Task.isCancelled else { throw PasswordManagerError.cancelled }
        var top = presenter
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let host = top
        guard let hostView = host.viewIfLoaded, hostView.window != nil else { throw PasswordManagerError.unavailable }

        let details: NSDictionary = ["version_number": versionNumber, "url_string": site.urlString]
        let item = NSExtensionItem()
        item.attachments = [NSItemProvider(item: details, typeIdentifier: findLoginType)]
        let sheet = UIActivityViewController(activityItems: [item], applicationActivities: nil)
        sheet.excludedActivityTypes = excludedTypes
        if let popover = sheet.popoverPresentationController {
            if let anchor {
                popover.sourceItem = anchor
            } else {
                popover.sourceView = hostView
                popover.sourceRect = CGRect(x: hostView.bounds.midX, y: hostView.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }

        let once = Once()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Credential, Error>) in
                once.start(continuation)
                // Cancelled already: nothing to show.
                guard !Task.isCancelled else { return }
                sheet.completionWithItemsHandler = { _, completed, returned, _ in
                    guard completed, let attachment = resultAttachment(in: returned) else {
                        return once.finish(.failure(PasswordManagerError.cancelled))
                    }
                    attachment.loadItem(forTypeIdentifier: resultType, options: nil) { loaded, _ in
                        // Read straight into the credential; the dictionary
                        // goes as this closure returns.
                        guard let credential = credential(from: loaded) else {
                            return once.finish(.failure(PasswordManagerError.cancelled))
                        }
                        once.finish(.success(credential))
                    }
                }
                host.present(sheet, animated: true)
                // A sheet UIKit wouldn't show cancels rather than hang.
                Task { @MainActor [weak sheet, weak host] in
                    try? await Task.sleep(for: .seconds(1))
                    if sheet?.presentingViewController == nil, host?.presentedViewController == nil {
                        once.finish(.failure(PasswordManagerError.cancelled))
                    }
                }
            }
        } onCancel: {
            once.finish(.failure(PasswordManagerError.cancelled))
            Task { @MainActor [weak sheet] in
                if let sheet, sheet.presentingViewController != nil, !sheet.isBeingDismissed { sheet.dismiss(animated: true) }
            }
        }
    }

    /// Everything the system's share sheet offers besides app extensions:
    /// only the password manager's action belongs in this sheet.
    private static var excludedTypes: [UIActivity.ActivityType] {
        [
            .addToReadingList, .airDrop, .assignToContact, .copyToPasteboard, .mail, .markupAsPDF, .message,
            .openInIBooks, .postToFacebook, .postToFlickr, .postToTencentWeibo, .postToTwitter, .postToVimeo,
            .postToWeibo, .print, .saveToCameraRoll, .sharePlay, .collaborationCopyLink, .collaborationInviteWithLink,
        ]
    }

    /// The first returned attachment holding the property list.
    nonisolated private static func resultAttachment(in returned: [Any]?) -> NSItemProvider? {
        guard let extensionItem = returned?.first as? NSExtensionItem else { return nil }
        return extensionItem.attachments?.first { $0.hasItemConformingToTypeIdentifier(resultType) }
    }

    /// The login in the returned property list; nil when it holds neither
    /// a username nor a password.
    nonisolated private static func credential(from loaded: NSSecureCoding?) -> Credential? {
        guard let fields = loaded as? [String: Any] else { return nil }
        let username = (fields["username"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let password = (fields["password"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard username != nil || password != nil else { return nil }
        return Credential(username: username, password: password, totp: nil)
    }

    /// Resumes the caller once, from whichever of the share sheet, the item
    /// provider's queue or a cancel answers first. A credential that comes
    /// after is wiped at once.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Credential, Error>?
        /// An answer (a cancel) that came before `start`.
        private var early: Result<Credential, Error>?
        private var done = false

        func start(_ continuation: CheckedContinuation<Credential, Error>) {
            lock.lock()
            guard let early else {
                self.continuation = continuation
                lock.unlock()
                return
            }
            self.early = nil
            done = true
            lock.unlock()
            continuation.resume(with: early)
        }

        func finish(_ result: Result<Credential, Error>) {
            lock.lock()
            guard !done, early == nil else {
                lock.unlock()
                if case .success(let credential) = result { credential.wipe() }
                return
            }
            guard let continuation else {
                early = result
                lock.unlock()
                return
            }
            done = true
            self.continuation = nil
            lock.unlock()
            continuation.resume(with: result)
        }
    }
}
#endif
