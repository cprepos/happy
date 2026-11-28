#if canImport(UIKit)
import HappyCore
import HappyStore
import UIKit

// Ours (addons): what a chat does when the person taps an agent request
// card's button (`AgentRequestButtonView`, found up the responder chain).
// Nothing here answers the agent: the request is only acted on, on this
// phone, by the person.

extension LegacyChatViewController: AgentRequestHosting {
    func handleAgentRequest(_ request: AgentRequest) {
        view.endEditing(true)
        switch request {
        case .screen(let screen): openRequestedDesktop(screen)
        case .deviceSecret(let secret): fillRequestedSecret(secret)
        }
    }

    /// The desktop the agent asked for: only this chat's own machine (a
    /// request naming another is refused, `AgentDesktopScope`), on the
    /// display it names (else the machine's main one), one viewer per
    /// machine (`DesktopViewerRegistry`). The machine is read off the main
    /// thread, as `openChatLink` reads it.
    private func openRequestedDesktop(_ request: ScreenRequestHuman) {
        guard let machineId = AgentDesktopScope.machineId(named: request.machineId, from: self) else { return }
        let store = account.store
        Task { @MainActor [weak self] in
            let machine = await Task.detached(priority: .userInitiated) {
                try? store.machine(id: machineId)
            }.value
            guard let self else { return }
            guard let machine else {
                return presentAgentRequestAlert(AgentRequestWords.noMachineTitle, AgentRequestWords.noMachine)
            }
            openDesktop(machine: machine, session: account, context: context, screenId: request.screenId, owner: desktopOwnerKey)
        }
    }

    /// The person's own password manager, through the device secret flow
    /// (`DeviceSecretRequestRouter`); the agent never sees what it fills.
    private func fillRequestedSecret(_ request: DeviceSecretRequest) {
        guard let handler = DeviceSecretRequestRouter.handler else {
            return presentAgentRequestAlert(AgentRequestWords.unavailableTitle, AgentRequestWords.unavailable)
        }
        handler(request, self)
    }

    func presentAgentRequestAlert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: AgentRequestWords.ok, style: .default))
        present(alert, animated: true)
    }
}
#endif
