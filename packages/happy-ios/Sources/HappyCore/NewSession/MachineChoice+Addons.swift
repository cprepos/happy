import Foundation
import HappyWire

/// Our addons' harnesses in a computer's new-session choices, kept out of
/// MachineChoice+NewSession.swift so upstream merges do not conflict there.
extension MachineChoice {
    /// Whether the computer runs one of our addons' harnesses; nil for the
    /// others, which keep upstream's rule.
    func addonsAvailable(_ agent: String, _ availability: JSONValue?) -> Bool? {
        switch agent {
        case OpencodeHarness.key: OpencodeHarness.available(cliAvailability: availability)
        case ClaudeDesktopHarness.key: ClaudeDesktopHarness.available(cliAvailability: availability)
        default: nil
        }
    }
}
