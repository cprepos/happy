#if canImport(UIKit)
import HappyCore
import UIKit

// Our pull to refresh and Command-R on a chat's details, kept out of
// SessionDetailViewController.swift so upstream merges do not conflict there.
extension SessionDetailViewController {
    @objc func refreshFromKeyboard() { runRefresh(on: scroll) }

    /// The pull: the computer's connection and this chat asked again,
    /// then what failed to load and the shared media and links.
    func reload() async -> RefreshOutcome {
        let outcome = await session.refresh(conversation: warm.chat.conversation)
        loader.retryFailed()
        askShared(media: true, links: true)
        return outcome
    }
}
#endif
