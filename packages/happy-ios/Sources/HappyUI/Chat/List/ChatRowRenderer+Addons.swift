#if canImport(UIKit)
import HappyCore
import HappyLayout
import UIKit

// Our additions to `ChatRowRenderer`, kept out of `ChatRowRenderer.swift`
// so upstream merges don't conflict there; `agentText` calls in.

extension ChatRowRenderer {
    /// A live browser's link comes out of an agent's text as a chip under
    /// it, which opens the chat's player (`LiveBrowserDock`): the text
    /// without the links, and the links in order. Text with no link comes
    /// back as it was.
    static func liveBrowserSplit(_ message: String) -> (text: String, links: [LiveBrowserLink]) {
        var text = message
        var links: [LiveBrowserLink] = []
        if LiveBrowserLink.mayContainLink(text) {
            let segments = LiveBrowserLink.split(text)
            links = segments.compactMap { if case .link(let link) = $0 { link } else { nil } }
            if !links.isEmpty {
                text = segments.compactMap { if case .markdown(let part) = $0 { part } else { nil } }
                    .joined().trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return (text, links)
    }

    /// The chips, where the agent text's layout put them.
    static func liveBrowserChipItems(_ links: [LiveBrowserLink], frames: [CGRect]) -> [ChatDrawItem] {
        zip(links, frames).map { .embed(.liveBrowser($0), frame: $1) }
    }
}
#endif
