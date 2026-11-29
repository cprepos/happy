#if canImport(UIKit)
import Foundation
import HappyCore
import UIKit

// Ours (addons): device secret handoff, the sheet the user's own password
// manager fills.
//
// Isolation rules (hard requirement, see `SecretDeliverySink.swift`):
// - The value goes AutoFill -> these two fields -> `Credential` -> a sink,
//   and nowhere else. The fields are blanked the moment the credential is
//   made, and on cancel.
// - No logging in this file, and no analytics: this sheet is carved out of
//   the app's event collection. Never add an `Analytics.shared` call, a
//   draft capture or a text observer that forwards anything here. (The
//   app's analytics is the typed-event facade in HappyAnalytics, with no
//   session replay, autocapture or view recording to opt out of; this
//   file stays out of it entirely.)
// - The password field is secure entry, which iOS blacks out in screenshots
//   and screen recordings; the sheet is covered while the app is in the
//   background, so the app switcher's snapshot (kept on disk) holds no
//   username either.
// - The hint is the agent's words: untrusted, shown as such, and never used
//   to pick a vault item. The user picks it in their password manager.

/// Shows one view controller as a `SecretPresenter`, for providers.
extension UIViewController: SecretPresenter {}

/// A sheet with a username and a password field the user's password
/// manager (Bitwarden, 1Password) fills through iOS AutoFill. The QuickType
/// bar's Passwords key opens the system's credential picker, with Face ID,
/// for any enabled provider; no associated domain is needed for that.
@MainActor
public final class AutoFillCredentialSheet: UIViewController, UITextFieldDelegate, UIAdaptivePresentationControllerDelegate {
    /// Shows the sheet over `presenter` (or whatever it is already
    /// presenting) and returns what the user approved. Throws
    /// `PasswordManagerError.cancelled` when they back out or the calling
    /// task is cancelled, and `.unavailable` when `presenter` isn't on screen.
    public static func present(on presenter: UIViewController, hint: DeviceSecretHint, origin: DeviceSecretOrigin,
                               providerName: String) async throws -> Credential {
        guard !Task.isCancelled else { throw PasswordManagerError.cancelled }
        var top = presenter
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let host = top
        guard host.viewIfLoaded?.window != nil else { throw PasswordManagerError.unavailable }

        let sheet = AutoFillCredentialSheet(hint: hint, origin: origin, providerName: providerName)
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

    private let hint: DeviceSecretHint
    /// An agent's request shows its hint, labelled unverified; the user's
    /// own key button shows none.
    private let origin: DeviceSecretOrigin
    private let providerName: String
    private var continuation: CheckedContinuation<Credential, Error>?
    /// Set once the sheet is gone or going, so it is dismissed only once.
    private var dismissed = false

    private let usernameField = UITextField()
    private let passwordField = UITextField()
    /// Each field's length (UTF-16) after its last change: a jump of more
    /// than one is AutoFill (or a paste) filling it. Lengths only, never text.
    private var usernameLength = 0
    private var passwordLength = 0
    private let cover = UIView()

    private init(hint: DeviceSecretHint, origin: DeviceSecretOrigin, providerName: String) {
        self.hint = hint
        self.origin = origin
        self.providerName = providerName
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: View

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.title = AutoFillSheetText.title
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.finish(.failure(PasswordManagerError.cancelled))
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: AutoFillSheetText.use, style: .done, target: self, action: #selector(useTapped))
        navigationItem.rightBarButtonItem?.isEnabled = false

        configure(usernameField, placeholder: AutoFillSheetText.username, content: .username, secure: false)
        configure(passwordField, placeholder: AutoFillSheetText.password, content: .password, secure: true)

        let instruction = instructionLabel()
        let head: [UIView] = origin == .agent ? [hintBox(), instruction] : [instruction]
        let stack = UIStackView(arrangedSubviews: head + [usernameField, passwordField, footnoteLabel()])
        stack.axis = .vertical
        stack.spacing = 12
        stack.setCustomSpacing(20, after: instruction)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        cover.backgroundColor = .systemBackground
        cover.isHidden = true
        cover.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(cover)

        let margins = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            usernameField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            passwordField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            cover.topAnchor.constraint(equalTo: view.topAnchor),
            cover.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            cover.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(fieldChanged(_:)), name: UITextField.textDidChangeNotification, object: usernameField)
        center.addObserver(self, selector: #selector(fieldChanged(_:)), name: UITextField.textDidChangeNotification, object: passwordField)
        // Covered before iOS takes the app switcher's snapshot.
        center.addObserver(self, selector: #selector(enteredBackground), name: UIScene.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(enteringForeground), name: UIScene.willEnterForegroundNotification, object: nil)
    }

    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // Focused, the password field brings up the QuickType bar's
        // Passwords key at once (the pair still fills both fields).
        if continuation != nil, !usernameField.isFirstResponder, !passwordField.isFirstResponder {
            passwordField.becomeFirstResponder()
        }
    }

    private func configure(_ field: UITextField, placeholder: String, content: UITextContentType, secure: Bool) {
        field.placeholder = placeholder
        // The pair, .username then .password, is what makes iOS treat this
        // as a sign-in form and offer the credential providers.
        field.textContentType = content
        field.isSecureTextEntry = secure
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.autocapitalizationType = .none
        field.smartInsertDeleteType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.keyboardType = .default
        field.returnKeyType = secure ? .done : .next
        field.clearButtonMode = .whileEditing
        field.borderStyle = .roundedRect
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.delegate = self
        field.addTarget(self, action: #selector(fieldEdited(_:)), for: .editingChanged)
    }

    private func hintBox() -> UIView {
        let badge = UILabel()
        badge.text = AutoFillSheetText.requestedByAgent
        badge.font = .preferredFont(forTextStyle: .caption1)
        badge.adjustsFontForContentSizeCategory = true
        badge.textColor = .secondaryLabel

        let host = UILabel()
        host.text = Self.untrusted(hint.host) ?? AutoFillSheetText.noHost
        host.font = .preferredFont(forTextStyle: .headline)
        host.adjustsFontForContentSizeCategory = true
        host.numberOfLines = 2
        host.lineBreakMode = .byTruncatingMiddle

        var rows: [UIView] = [badge, host]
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
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
        stack.backgroundColor = .secondarySystemBackground
        stack.layer.cornerRadius = 12
        stack.layer.cornerCurve = .continuous
        stack.isAccessibilityElement = true
        stack.accessibilityLabel = rows.compactMap { ($0 as? UILabel)?.text }.joined(separator: ", ")
        return stack
    }

    private func instructionLabel() -> UILabel {
        let label = UILabel()
        label.text = AutoFillSheetText.instruction(providerName, site: DeviceSecretSite(hint.host)?.name)
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        return label
    }

    private func footnoteLabel() -> UILabel {
        let label = UILabel()
        label.text = AutoFillSheetText.footnote
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.numberOfLines = 0
        return label
    }

    /// The agent's text, one line, at most 120 characters; nil when blank.
    private static func untrusted(_ text: String?) -> String? {
        guard let text else { return nil }
        let flat = String(text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : Character($0) })
            .trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { return nil }
        return flat.count > 120 ? String(flat.prefix(119)) + "\u{2026}" : flat
    }

    // MARK: Filling

    @objc private func fieldEdited(_ field: UITextField) { changed(field) }

    @objc private func fieldChanged(_ note: Notification) {
        guard let field = note.object as? UITextField else { return }
        changed(field)
    }

    /// Notes the field's new length; a jump of more than one character is
    /// AutoFill filling the form, which settles on the next turn, and the
    /// sheet resolves then if both fields hold something. Typed by hand,
    /// the user taps Use.
    private func changed(_ field: UITextField) {
        let length = field.text?.utf16.count ?? 0
        let previous = field === usernameField ? usernameLength : passwordLength
        if field === usernameField { usernameLength = length } else { passwordLength = length }
        navigationItem.rightBarButtonItem?.isEnabled = usernameLength > 0 || passwordLength > 0
        guard length - previous > 1 else { return }
        Task { @MainActor [weak self] in self?.resolveIfFilled() }
    }

    private func resolveIfFilled() {
        guard usernameLength > 0, passwordLength > 0 else { return }
        use()
    }

    @objc private func useTapped() { use() }

    public func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        if textField === usernameField {
            passwordField.becomeFirstResponder()
        } else {
            use()
        }
        return false
    }

    /// Makes the credential from the fields, blanks them, and resolves.
    private func use() {
        guard continuation != nil else { return }
        let username = usernameField.text ?? ""
        let password = passwordField.text ?? ""
        guard !username.isEmpty || !password.isEmpty else { return }
        let credential = Credential(
            username: username.isEmpty ? nil : username,
            password: password.isEmpty ? nil : password,
            totp: nil
        )
        clearFields()
        finish(.success(credential))
    }

    private func clearFields() {
        usernameField.text = nil
        passwordField.text = nil
        usernameLength = 0
        passwordLength = 0
        navigationItem.rightBarButtonItem?.isEnabled = false
    }

    /// Resolves once: blanks the fields, dismisses the sheet unless it is
    /// already gone, and resumes the caller.
    private func finish(_ result: Result<Credential, Error>) {
        guard let continuation else {
            // A credential nobody will take is wiped at once.
            if case .success(let credential) = result { credential.wipe() }
            return
        }
        self.continuation = nil
        clearFields()
        view.endEditing(true)
        if !dismissed {
            dismissed = true
            (navigationController ?? self).dismiss(animated: true)
        }
        continuation.resume(with: result)
    }

    // MARK: Presentation

    public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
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

/// The sheet's words. Kept here, with the sheet, so the flow stays in its
/// own files.
private enum AutoFillSheetText {
    static let title = "Sign-In Request"
    static let use = "Use"
    static let username = "Username"
    static let password = "Password"
    static let requestedByAgent = "Requested by the agent (unverified)"
    static let noHost = "No site named"
    static let footnote = "You pick the login yourself. It stays on this iPhone: the agent never sees it, and it goes only where you send it next."

    /// With a site (the page's host, or the desktop's machine), what to
    /// search for in the picker: nothing can match it there by itself.
    static func instruction(_ provider: String, site: String?) -> String {
        guard let site else { return "Tap Passwords above the keyboard and choose \(provider)." }
        return "Tap Passwords above the keyboard, then search for \(site)."
    }
}
#endif
