#if canImport(UIKit)
import UIKit

// Our Command-R on a computer's home, kept out of
// AgentHomeViewController.swift so upstream merges do not conflict there.
// The status tapped while not online runs the same refresh
// (`AccountSwitcher.onRefresh`).
extension AgentHomeViewController {
    @objc func refreshFromKeyboard() { v2.refresh() }
}
#endif
