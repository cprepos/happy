#if canImport(UIKit)
import Foundation
import HappyCore
import UIKit

// Ours (addons): device secret handoff, end to end.
//
// Request card or viewer key button -> the user's password manager
// (`PasswordManagerRegistry.shared.defaultProvider`) -> the user picks a
// sink -> (a live browser) the taint call -> the sink -> `wipe()`.
//
// Isolation rules (hard requirement, see `SecretDeliverySink.swift`):
// - The value lives only in the `Credential` and, for the one call, in a
//   sink. Nothing here reads a field: only the sinks do, inside
//   `Credential.withBytes`. The credential is wiped when `run` returns,
//   however it returns.
// - Nothing goes to the agent or the server: there is no reply to a
//   request, cancelled or not. The one network call is the browser taint,
//   which has no body.
// - No logging, no analytics, no draft capture in this file. Closures kept
//   past `run` (the paste guard, the blanking tasks) hold no value: they
//   read the phone clipboard only at the moment they send it.
// - A delivery into a live browser (typed, remote paste, or a later Paste
//   of the phone clipboard) waits for the taint first, and sends nothing
//   when it fails.

@MainActor
enum DeviceSecretFlow {
    /// Marks the live browser tainted (`POST /live/<id>/taint`); throws
    /// unless the bridge says it is. Nil for a desktop.
    typealias Taint = @MainActor () async throws -> Void

    enum Delivery: Sendable, Equatable { case copyPassword, copyUsername, type(Fields), remotePaste }
    enum Fields: Sendable, Equatable { case both, password, username }

    /// One flow at a time: a second card tap or key press while one runs
    /// does nothing.
    private static var running = false

    // MARK: The flow

    /// Asks the default password manager for a credential, then asks how
    /// to deliver it, and delivers it. Cancelling anywhere is silent.
    /// `target` nil offers only the phone clipboard; `browserTaint` is
    /// awaited before anything goes into the remote; `source` anchors the
    /// action sheets on iPad; `origin` says whether an agent asked;
    /// `hint.host` is the site the login is for (the page, or
    /// `vnc://<machine>`), named in the choose sheet; `passwordFirst` puts
    /// typing the password alone first (a desktop's lock screen).
    static func run(hint: DeviceSecretHint, origin: DeviceSecretOrigin, target: (any RemoteTextTarget)?, browserTaint: Taint?,
                    presenter: UIViewController, source: UIBarButtonItem? = nil, passwordFirst: Bool = false) async {
        guard !running else { return }
        running = true
        BitwardenFindLogin.anchor = source
        defer {
            running = false
            BitwardenFindLogin.anchor = nil
        }

        let provider = PasswordManagerRegistry.shared.defaultProvider
        guard let host = await settledTop(from: presenter) else { return }
        let credential: Credential
        do {
            credential = try await provider.requestCredential(hint: hint, origin: origin, presenter: host)
        } catch PasswordManagerError.cancelled {
            return
        } catch PasswordManagerError.notInstalled {
            let name = provider.displayName
            return await tell(DeviceSecretFlowText.notInstalledTitle(name), DeviceSecretFlowText.notInstalledMessage(name), on: presenter)
        } catch {
            return await tell(DeviceSecretFlowText.unavailableTitle, DeviceSecretFlowText.unavailableMessage, on: presenter)
        }
        defer { credential.wipe() }

        let hasPassword = credential.has(.password)
        let hasUsername = credential.has(.username)
        typealias T = DeviceSecretFlowText
        var options: [(String, Delivery)] = []
        // Typing first: the user's default. A desktop takes the password
        // alone first.
        if target != nil {
            var typed: [(String, Delivery)] = []
            if hasUsername, hasPassword { typed.append((T.typeUsernameThenPassword, .type(.both))) }
            if hasPassword { typed.append((T.typePasswordOnly, .type(.password))) }
            options += passwordFirst ? typed.reversed() : typed
        }
        if hasPassword { options.append((T.copyPassword, .copyPassword)) }
        if target != nil { options.append((T.pasteRemote, .remotePaste)) }
        if hasUsername { options.append((T.copyUsername, .copyUsername)) }
        if target != nil, hasUsername { options.append((T.typeUsernameOnly, .type(.username))) }
        let message = DeviceSecretSite(hint.host).map { T.chooseMessageNaming($0.name) } ?? T.chooseMessage
        guard !options.isEmpty,
              let delivery = await choose(title: T.chooseTitle, message: message, options: options, from: presenter, source: source)
        else { return }

        switch delivery {
        case .copyPassword:
            await copy(credential, .password, on: presenter)
        case .copyUsername:
            await copy(credential, .username, on: presenter)
        case .type(let fields):
            guard let target else { return }
            await deliverToRemote(credential, fields, by: delivery, into: target, taint: browserTaint, on: presenter)
        case .remotePaste:
            guard let target else { return }
            let fields: Fields
            if hasUsername, hasPassword {
                let picked = await choose(title: T.fieldsTitle, message: nil, options: [
                    (T.usernameThenPassword, Fields.both), (T.passwordOnly, .password), (T.usernameOnly, .username),
                ], from: presenter, source: source)
                guard let picked else { return }
                fields = picked
            } else {
                fields = hasPassword ? .password : .username
            }
            await deliverToRemote(credential, fields, by: delivery, into: target, taint: browserTaint, on: presenter)
        }
    }

    private static func copy(_ credential: Credential, _ field: CredentialField, on presenter: UIViewController) async {
        do {
            try await PhoneClipboardSink.shared.deliver(credential, field: field)
        } catch {
            return
        }
        toast(field == .password ? DeviceSecretFlowText.passwordCopied : DeviceSecretFlowText.usernameCopied, over: presenter)
    }

    /// Taints (a browser), then types or remote-pastes `fields` into
    /// `target`, a Tab between two; says so when nothing could be sent.
    static func deliverToRemote(_ credential: Credential, _ fields: Fields, by delivery: Delivery, into target: any RemoteTextTarget,
                                taint: Taint?, on presenter: UIViewController) async {
        typealias T = DeviceSecretFlowText
        guard isLive(target) else { return await tell(T.notSentTitle, T.viewerGone, on: presenter) }
        if let taint {
            do {
                try await taint()
            } catch {
                return await tell(T.notSentTitle, T.taintFailed, on: presenter)
            }
            // The viewer may have closed while the bridge answered.
            guard isLive(target) else { return await tell(T.notSentTitle, T.viewerGone, on: presenter) }
        }
        let order: [CredentialField]
        switch fields {
        case .both: order = [.username, .password]
        case .password: order = [.password]
        case .username: order = [.username]
        }
        // One sink for the whole delivery, so its own blanking 3 s after
        // the last field isn't cut short by an earlier one's.
        let remote = delivery == .remotePaste ? RemoteClipboardSink(target: target) : nil
        do {
            for (index, field) in order.enumerated() {
                if index > 0 {
                    // The remote paste's Ctrl+V follows its cut text after a
                    // moment: let it land before Tab moves on.
                    if remote != nil { try await Task.sleep(for: .milliseconds(400)) }
                    guard isLive(target) else { throw SecretSinkError.targetGone }
                    target.typeText("\t")
                    if remote != nil { try await Task.sleep(for: .milliseconds(150)) }
                }
                if let remote {
                    try await remote.deliver(credential, field: field)
                    rememberClear(target, sink: remote)
                } else {
                    try await TypeIntoViewerSink(target: target).deliver(credential, field: field)
                }
            }
        } catch SecretSinkError.targetGone {
            return await tell(T.notSentTitle, T.viewerGone, on: presenter)
        } catch {
            return
        }
        toast(T.sent, over: presenter)
    }

    /// A viewer still connected (or connecting), not stopped.
    private static func isLive(_ target: any RemoteTextTarget) -> Bool {
        guard let viewer = target as? LiveBrowserVNCController else { return true }
        return !viewer.stopped
    }

    // MARK: The viewer's Paste

    /// The viewer's `onBeforePaste`: while the phone clipboard may hold a
    /// device secret, a browser is tainted before the paste (sent here,
    /// after the bridge said so), and the remote clipboard is blanked
    /// `RemoteClipboardSink.clearAfter` after a paste. Otherwise the paste
    /// goes as before. Holds the viewer weakly, and no value.
    static func pasteGuard(for viewer: LiveBrowserVNCController, taint: Taint?) -> (_ typed: Bool) -> Bool {
        { [weak viewer] typed in
            guard let viewer, PhoneClipboardSink.shared.holdsValue else { return false }
            guard let taint else {
                // A desktop: the controller pastes now, the blanking follows.
                if !typed { scheduleClear(viewer) }
                return false
            }
            Task { @MainActor [weak viewer] in
                do {
                    try await taint()
                } catch {
                    if let viewer { await tell(DeviceSecretFlowText.notSentTitle, DeviceSecretFlowText.taintFailed, on: viewer) }
                    return
                }
                guard let viewer, !viewer.stopped, let text = UIPasteboard.general.string, !text.isEmpty else { return }
                if typed {
                    viewer.typeText(text)
                } else {
                    viewer.sendRemoteClipboard(text)
                    scheduleClear(viewer)
                }
            }
            return true
        }
    }

    // MARK: Remote clipboard blanking

    /// A blanking of a viewer's remote clipboard still to come: done at
    /// once if the viewer closes first. Holds no value.
    private struct PendingClear {
        weak var target: (any RemoteTextTarget)?
        var until: ContinuousClock.Instant
        /// The sink that sent it (it blanks by itself); nil for a phone
        /// paste, blanked by `task`.
        var sink: RemoteClipboardSink?
        var task: Task<Void, Never>?
    }

    private static var pendingClears: [ObjectIdentifier: PendingClear] = [:]

    private static func rememberClear(_ target: any RemoteTextTarget, sink: RemoteClipboardSink) {
        let key = ObjectIdentifier(target)
        pendingClears[key]?.task?.cancel()
        pendingClears[key] = PendingClear(target: target, until: ContinuousClock.now + RemoteClipboardSink.clearAfter, sink: sink, task: nil)
    }

    /// Blanks `target`'s remote clipboard `clearAfter` from now (a phone
    /// paste of a device secret).
    private static func scheduleClear(_ target: any RemoteTextTarget) {
        let key = ObjectIdentifier(target)
        pendingClears[key]?.task?.cancel()
        let task = Task { @MainActor [weak target] in
            try? await Task.sleep(for: RemoteClipboardSink.clearAfter)
            guard !Task.isCancelled else { return }
            target?.clearRemoteClipboard()
            pendingClears[key] = nil
        }
        pendingClears[key] = PendingClear(target: target, until: ContinuousClock.now + RemoteClipboardSink.clearAfter, sink: nil, task: task)
    }

    /// `target` closes: a blanking still due is done now.
    static func viewerClosing(_ target: any RemoteTextTarget) {
        let key = ObjectIdentifier(target)
        pendingClears = pendingClears.filter { $0.value.target != nil && $0.value.until > ContinuousClock.now || $0.key == key }
        guard let pending = pendingClears.removeValue(forKey: key) else { return }
        pending.task?.cancel()
        guard pending.until > ContinuousClock.now else { return }
        if let sink = pending.sink { sink.clearNow() } else { target.clearRemoteClipboard() }
    }

    // MARK: The viewers' key button

    /// The key button for a viewer's bar: starts the flow with no agent
    /// request (an empty hint).
    static func keyButton(_ action: @escaping @MainActor (UIBarButtonItem) -> Void) -> UIBarButtonItem {
        let item = UIBarButtonItem()
        item.image = UIImage(systemName: "key.fill")
        item.accessibilityLabel = DeviceSecretFlowText.keyButton
        item.accessibilityIdentifier = "device-secret-key"
        item.primaryAction = UIAction(title: DeviceSecretFlowText.keyButton, image: UIImage(systemName: "key.fill")) { [weak item] _ in
            guard let item else { return }
            action(item)
        }
        return item
    }

    // MARK: Presenting

    /// The top of what `base` presents once no presentation or dismissal
    /// is under way (the AutoFill sheet goes as its credential returns),
    /// nil when it isn't settled on screen within `timeout`.
    static func settledTop(from base: UIViewController, timeout: Duration = .seconds(3)) async -> UIViewController? {
        let deadline = ContinuousClock.now + timeout
        while true {
            var top = base
            var busy = base.viewIfLoaded?.window == nil
            while !busy, let next = top.presentedViewController {
                if next.isBeingDismissed || next.isBeingPresented { busy = true } else { top = next }
            }
            if !busy, top.transitionCoordinator == nil, !top.isBeingPresented, top.navigationController?.isBeingPresented != true {
                return top
            }
            guard ContinuousClock.now < deadline, (try? await Task.sleep(for: .milliseconds(50))) != nil else { return nil }
        }
    }

    /// An action sheet of `options` and Cancel; nil when cancelled (or it
    /// couldn't show).
    private static func choose<Value: Sendable>(title: String?, message: String?, options: [(String, Value)],
                                                from presenter: UIViewController, source: UIBarButtonItem?) async -> Value? {
        guard let host = await settledTop(from: presenter) else { return nil }
        let answer = Answer<Value>()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Value?, Never>) in
            answer.continuation = continuation
            let sheet = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
            for (words, value) in options {
                sheet.addAction(UIAlertAction(title: words, style: .default) { _ in answer.give(value) })
            }
            sheet.addAction(UIAlertAction(title: DeviceSecretFlowText.cancel, style: .cancel) { _ in answer.give(nil) })
            if let popover = sheet.popoverPresentationController {
                if let source {
                    popover.sourceItem = source
                } else {
                    popover.sourceView = host.view
                    popover.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
                    popover.permittedArrowDirections = []
                }
            }
            host.present(sheet, animated: true)
            // A sheet UIKit wouldn't show answers nil rather than hang.
            Task { @MainActor [weak sheet] in
                try? await Task.sleep(for: .seconds(1))
                if sheet?.presentingViewController == nil { answer.give(nil) }
            }
        }
    }

    /// Resumes an action sheet's wait once.
    private final class Answer<Value: Sendable> {
        var continuation: CheckedContinuation<Value?, Never>?
        func give(_ value: Value?) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }

    static func tell(_ title: String, _ message: String, on presenter: UIViewController) async {
        guard let host = await settledTop(from: presenter) else { return }
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: DeviceSecretFlowText.ok, style: .default))
        host.present(alert, animated: true)
    }

    /// A short note over the screen that doesn't block the viewer (the
    /// user pastes next), and is read out by VoiceOver.
    static func toast(_ text: String, over presenter: UIViewController) {
        UIAccessibility.post(notification: .announcement, argument: text)
        guard let window = presenter.viewIfLoaded?.window else { return }
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.75)
        label.layer.cornerRadius = 10
        label.layer.masksToBounds = true
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: window.widthAnchor, constant: -48),
            label.topAnchor.constraint(equalTo: window.safeAreaLayoutGuide.topAnchor, constant: 56),
            label.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
        ])
        Task { @MainActor [weak label] in
            try? await Task.sleep(for: .seconds(3))
            label?.removeFromSuperview()
        }
    }
}
#endif
