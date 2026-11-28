#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

// Addons: Settings › Appearance's Input group gains this device's hardware
// keyboard Enter to send (`SendShortcut`).
extension SettingsAppearanceViewController {
    /// This device's own (`LocalSettings.enterToSend`), not the web's synced
    /// Enter to send; the composers read it as they list their keys. Its
    /// subtitle says what Return does now, so `rebuild` runs at once.
    static func enterToSendRow(_ session: AccountSession, _ toggles: SettingsToggleRows, tint: ColorToken, rebuild: @escaping () -> Void) -> ItemRowView {
        let on = session.localSettings.enterToSend
        return toggles.row(
            "hardwareKeyboardEnterToSend",
            title: Strings.SettingsFeatures.enterToSend,
            subtitle: on ? Strings.SettingsFeatures.enterToSendEnabled : Strings.SettingsFeatures.enterToSendDisabled,
            icon: ItemIcon(.ionicons("return-down-forward-outline"), tint: tint),
            isOn: on
        ) { [weak session] on in
            session?.localSettings.enterToSend = on
            rebuild()
        }
    }
}
#endif
