#if canImport(UIKit)
import Foundation

// Ours (addons): the device secret flow's words. English only for now, kept
// next to the flow and out of Strings/, so the translation catalogs and
// their counts don't change until the words settle. None of them ever
// holds any part of a credential.

enum DeviceSecretFlowText {
    static let keyButton = "Send a login"

    static let chooseTitle = "Send the login"
    static let chooseMessage = "It goes only where you pick. The agent never sees it."
    /// `site` is the host the login was asked for (or the desktop's machine).
    static func chooseMessageNaming(_ site: String) -> String { "For \(site). It goes only where you pick. The agent never sees it." }
    static let typeUsernameThenPassword = "Type username, Tab, password"
    static let typePasswordOnly = "Password only"
    static let typeUsernameOnly = "Type username only"
    static let copyPassword = "Copy password (phone only, 60 s)"
    static let pasteRemote = "Paste via remote clipboard"
    static let copyUsername = "Copy username"
    static let cancel = "Cancel"

    static let fieldsTitle = "Which part?"
    static let usernameThenPassword = "Username, Tab, then password"
    static let passwordOnly = "Password only"
    static let usernameOnly = "Username only"

    static let passwordCopied = "Password copied to this iPhone for 60 s. Paste it with the viewer’s Paste."
    static let usernameCopied = "Username copied to this iPhone for 60 s. Paste it with the viewer’s Paste."
    static let sent = "Sent to the screen."

    static let ok = "OK"
    static func notInstalledTitle(_ provider: String) -> String { "\(provider) isn’t on this iPhone" }
    static func notInstalledMessage(_ provider: String) -> String {
        "Install \(provider) and turn it on in Settings › General › AutoFill & Passwords, or pick another password manager in Settings."
    }
    static let unavailableTitle = "Couldn’t ask for a login"
    static let unavailableMessage = "The password manager sheet couldn’t open here. Try again from the viewer’s key button."
    static let notSentTitle = "Nothing was sent"
    static let taintFailed = "The browser couldn’t be told to hide its page from the agent, so the login wasn’t sent. Try again."
    static let viewerGone = "The viewer closed before the login could be sent."

    static let wrongBrowserTitle = "Can’t send a login"
    static let wrongBrowser = "This request doesn’t match this chat’s browser"
    static let noDesktopTitle = "Can’t open the desktop"
    static let unknownMachine = "This request names a computer this account doesn’t know."
    static let noDesktopHere = "Open the computer’s desktop from its screen in Machines, then use the key button."
}
#endif
