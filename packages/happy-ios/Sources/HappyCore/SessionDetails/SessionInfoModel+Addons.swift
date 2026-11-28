import Foundation
import HappyWire

/// Our addons' additions to `SessionInfoModel`, kept out of
/// SessionInfoModel.swift so upstream merges do not conflict there.
extension SessionInfoModel {
    /// The process row's pid. A desktop app session's `hostPid` is its
    /// mirror's, not the desktop's own process: no process row rather than
    /// the wrong one.
    static func addonsHostPid(_ metadata: JSONValue) -> JSONValue? {
        ClaudeDesktopHarness.isSession(metadata) ? nil : metadata["hostPid"]
    }
}
