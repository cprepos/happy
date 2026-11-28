#if canImport(UIKit)
import HappyCore
import UIKit

// Our additions to `SettingsViewController`, kept out of the upstream file
// so upstream merges don't conflict there; the upstream file only calls in,
// one line per call site marked `// addons`.
//
// Settings › Password Manager: which of this device's password manager apps
// the device secret handoff asks (`PasswordManagerRegistry`). This phone's
// own choice, for every profile; it holds an id, never a credential.
extension SettingsViewController {
    /// The card with the Password Manager row, which opens its page.
    func passwordManagerRows() -> [SettingsRow] {
        [SettingsRow(id: "password-manager", title: PasswordManagerText.title, icon: ("key-outline", .teal), action: { [weak self] in
            self?.navigationController?.pushViewController(SettingsViewController.passwordManagerPage(registry: .shared), animated: true)
        })]
    }

    /// One row per registered provider, in the registry's order: a tick on
    /// the default, whether the app is on this device under its name. A tap
    /// makes it the default; the page asks again and moves the tick.
    static func passwordManagerPage(registry: PasswordManagerRegistry) -> SettingsPageViewController {
        SettingsPageViewController(title: PasswordManagerText.title) { [weak registry] in
            guard let registry else { return [] }
            let chosen = registry.defaultProvider.id
            let rows = registry.providers.map { provider in
                let id = provider.id
                let installed = provider.isInstalled
                return SettingsRow(
                    id: "password-manager-\(id)",
                    title: provider.displayName,
                    value: id == chosen ? "✓" : nil,
                    accessory: .none,
                    subtitle: installed ? PasswordManagerText.installed : PasswordManagerText.notInstalled,
                    action: { [weak registry] in registry?.setDefault(id: id) }
                )
            }
            return [rows.withFooter(PasswordManagerText.footer)]
        }
    }
}

/// Settings' Password Manager words, kept here rather than in `Strings` so
/// the translation catalogs and their counts don't change with it.
private enum PasswordManagerText {
    static let title = "Password Manager"
    static let installed = "Installed"
    static let notInstalled = "Not installed"
    static let footer = "When an agent asks for a login, or you tap the key in a live view, this app opens the AutoFill sheet. You approve the login in your password manager; the agent never sees it."
}
#endif
