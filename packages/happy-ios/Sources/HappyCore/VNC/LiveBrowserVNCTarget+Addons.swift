import Foundation

// `LiveBrowserVNCTarget` as a `VNCViewerTarget`, unchanged: the stream is
// `AgentClient.liveBrowserVNC`'s, as `LiveBrowserDock` opens it today.
extension LiveBrowserVNCTarget: VNCViewerTarget {
    public func connect(_ client: AgentClient, workspaceID: String) async throws -> any BrowserStream {
        try await client.liveBrowserVNC(self, workspaceID: workspaceID)
    }
}
