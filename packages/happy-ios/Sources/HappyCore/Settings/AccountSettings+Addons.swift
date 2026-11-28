import Foundation
import HappyWire

/// Our addons' additions to the account's synced settings: grouping by
/// computer, kept out of AccountSettings.swift so upstream merges do not
/// conflict there. Enter to send is the device's
/// (`LocalSettings.enterToSend`), not the synced `agentInputEnterToSend`.
extension SessionListGrouping {
    /// What a tap on Appearance's row moves to (settings/appearance.tsx).
    public var next: SessionListGrouping {
        switch self {
        case .flat: .project
        case .project: .machine
        case .machine: .flat
        }
    }
}
