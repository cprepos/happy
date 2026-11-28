#if canImport(UIKit)
import HappyCore

// Our additions to `ChatRows`, kept out of `ChatRowsPipeline.swift` so
// upstream merges don't conflict there; `rows` calls in once.

extension ChatRows {
    /// The tool rows that carry a live browser's chip, by row id: each
    /// browser once, on the oldest of `shown` (newest first) to name it.
    /// An agent's words that link it, before or after, already show its
    /// chip, so no tool row repeats it; a newer row of the same browser
    /// adds nothing.
    static func liveBrowserChips(_ shown: [ChatListItem]) -> [String: LiveBrowserLink] {
        var seen: Set<String> = []
        for item in shown {
            guard case .message(.agentText(let agent)) = item, LiveBrowserLink.mayContainLink(agent.text) else { continue }
            for case .link(let link) in LiveBrowserLink.split(agent.text) { seen.insert(link.id) }
        }
        var chips: [String: LiveBrowserLink] = [:]
        for item in shown.reversed() {
            guard case .message(.toolCall(let call)) = item, let link = LiveBrowserLink.latest(inResult: call.tool.result) else { continue }
            if seen.insert(link.id).inserted { chips[item.id] = link }
        }
        return chips
    }
}
#endif
