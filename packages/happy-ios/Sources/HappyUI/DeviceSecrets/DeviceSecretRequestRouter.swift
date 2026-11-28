#if canImport(UIKit)
import HappyCore
import UIKit

/// Where a chat's "Fill from password manager" button hands an agent's
/// `DeviceSecretRequest`, with the screen to present from. Set once at
/// launch by the device secret flow; nil until then (the chat then says the
/// fill isn't available). The request's hint is the agent's untrusted words,
/// and nothing about the fill is ever sent back to the agent.
@MainActor
enum DeviceSecretRequestRouter {
    static var handler: ((DeviceSecretRequest, UIViewController) -> Void)?
}
#endif
