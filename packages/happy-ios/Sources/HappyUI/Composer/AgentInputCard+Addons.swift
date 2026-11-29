#if canImport(UIKit)
import HappyCore
import UIKit

// Our additions to `AgentInputCardView`, kept out of the upstream file so
// upstream merges don't conflict there; the upstream file only calls in, one
// line per call site marked `// addons`.
extension AgentInputCardView {
    /// One chip per kind, in the settings' order: the gear lists a model
    /// section for each provider, and those are still the one Model chip.
    /// Never nil: the optional only lets the hook sit beside upstream's
    /// lines, which give one chip per section.
    func mergedMenuChips(_ chips: [(AgentInputChip, AgentInputChipConfiguration)], settings: AgentInputSettingsMenu) -> [(AgentInputChip, AgentInputChipConfiguration)]? {
        var kinds: [AgentInputChip] = []
        for section in settings.sections where section.chip != .permission && !kinds.contains(section.chip) {
            kinds.append(section.chip)
        }
        return kinds.map { kind in
            if let existing = chips.first(where: { $0.0 == kind }) { return existing }
            let sections = settings.sections.filter { $0.chip == kind }
            let first = sections[0]
            let menu = AgentInputMenu(
                sections: sections.map { .init(title: sections.count > 1 ? $0.title : nil, options: $0.options) },
                selectedKey: first.selectedKey
            )
            return (kind, AgentInputChipConfiguration(content: .label(first.title), accessibilityLabel: first.title, menu: menu))
        }
    }

    /// A hardware keyboard's Return and its newlines while the text has
    /// the keyboard (`SendShortcut`), ahead of `inherited`.
    func sendShortcutCommands(_ inherited: [UIKeyCommand]?) -> [UIKeyCommand]? {
        guard textView.isFirstResponder else { return inherited }
        return SendShortcut.commands(send: #selector(sendShortcut(_:)), newline: #selector(newlineShortcut(_:))) + (inherited ?? [])
    }

    /// Whether the card answers a shortcut action now: neither while an
    /// input method is composing, since Return is its. Nil for any other
    /// action, which the superclass decides.
    func sendShortcutAllows(_ action: Selector) -> Bool? {
        guard action == #selector(sendShortcut(_:)) || action == #selector(newlineShortcut(_:)) else { return nil }
        return SendShortcut.takes(in: textView)
    }

    /// What the send button does, only when it would send: the flat
    /// panel's send, or the round button showing send. A plain Return goes
    /// to the owner first, as a typed one does, so an open suggestion list
    /// picks with it (`agentInputCardShouldInsertNewline`).
    @objc func sendShortcut(_ sender: Any?) {
        if SendShortcut.isPlainReturn(sender), delegate?.agentInputCardShouldInsertNewline(self) == false { return }
        if let desktop = configuration.desktop {
            SendShortcut.fire(allowed: SendShortcut.allows(desktop: desktop.send)) {
                delegate?.agentInputCardDidPressSend(self)
            }
        } else {
            // The round button's own action (`primaryTapped`).
            SendShortcut.fire(allowed: SendShortcut.allows(primary: configuration.primaryAction, busy: configuration.isPrimaryBusy)) {
                delegate?.agentInputCardDidPressPrimary(self)
            }
        }
    }

    /// ⇧↩, and ⌘↩ or ⌃↩: a newline at the cursor, whatever the owner
    /// would do with a typed Return.
    @objc func newlineShortcut(_ sender: Any?) {
        SendShortcut.insertNewline(in: textView)
    }
}
#endif
