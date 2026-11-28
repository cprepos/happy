import Foundation
import HappyCore

// Harness names not shared with happy-app's catalogs. A harness's product name
// is the same in every language.

extension Strings {
    enum Harnesses {
        static var opencode: String { OpencodeHarness.name }
        static var claudeDesktop: String { ClaudeDesktopHarness.name }
    }
}

extension Strings.SessionDetail {
    /// info.tsx's Harness row, which every session but Happy Agent's shows.
    public static var harness: String { localized("sessionInfo.harness", "Harness") }
}
