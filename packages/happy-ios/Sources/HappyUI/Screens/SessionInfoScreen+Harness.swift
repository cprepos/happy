#if canImport(UIKit)
import HappyCore
import UIKit

// Our Harness row on a chat's info, kept out of SessionInfoScreen.swift so
// upstream merges do not conflict there.
extension SessionInfoViewController {
    /// The Harness row for a normal session, or the AI Provider row for
    /// Happy Agent: exactly one of them is set
    /// (`SessionDetails.harness` / `.addonsAIProvider`). Upstream named every
    /// session's flavor as its provider.
    static func addonsHarnessRows(_ metadata: SessionInfoModel.Metadata) -> [SettingsRow] {
        func row(_ id: String, _ title: String, _ subtitle: String) -> SettingsRow {
            var row = SettingsRow(id: id, title: title, icon: ("sparkles-outline", .purple), value: nil, accessory: .none)
            row.subtitle = subtitle
            return row
        }
        var rows: [SettingsRow] = []
        if let harness = metadata.harness { rows.append(row("harness", Strings.SessionDetail.harness, harness)) }
        if let provider = metadata.aiProvider { rows.append(row("ai-provider", Strings.SessionDetail.aiProvider, provider)) }
        return rows
    }
}
#endif
