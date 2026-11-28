#if canImport(UIKit)
import HappyCore
import HappyIcons
import HappyLayout
import UIKit

/// Our additions to `MachineViewController` (more harnesses in the CLI
/// group), kept out of its file so
/// upstream merges don't conflict there.
extension MachineViewController {
    /// Claude Desktop after Claude, and OpenCode after OpenClaw, when the
    /// daemon reported them. `rows` starts as upstream's four.
    func addAddonHarnesses(to rows: inout [ItemRowView], _ cli: MachineDetailsModel.CLIAvailability, row: (String, Bool) -> ItemRowView) {
        if let desktop = cli.claudeDesktop { rows.insert(row(Strings.Harnesses.claudeDesktop, desktop), at: 1) }
        if let opencode = cli.opencode { rows.append(row(Strings.Harnesses.opencode, opencode)) }
    }

    /// Upstream's hook for our links row: the machine's desktop, when it
    /// publishes displays (`metadata.screens`). A chat's links have no row:
    /// they open through the computer they run on, never a picked one.
    func linksGroup() -> ItemGroupView? {
        guard let machine else { return nil }
        let screens = MachineScreens.parse(machine.metadata)
        guard !screens.isEmpty else { return nil }
        typealias S = Strings.Desktop
        let row = ItemRowView(title: S.viewDesktop, subtitle: screens.count > 1 ? S.displays(screens.count) : nil) { [weak self] in
            guard let self, let machine = self.machine else { return }
            self.openDesktop(machine: machine, session: self.session, context: self.context)
        }
        row.trailingView = DetailTrailingIcon(.ionicons("chevron-forward"), size: 20, tint: SecondaryPalette.chevron)
        row.accessibilityIdentifier = "machine-view-desktop"
        return ItemGroupView(title: S.group, rows: [row])
    }
}
#endif
