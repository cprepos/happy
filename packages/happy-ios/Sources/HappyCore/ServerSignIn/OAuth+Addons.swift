import Foundation

// Our additions to the token endpoint's answer and to what a failed refresh
// means, kept out of OAuth.swift and ServerAuthorization.swift so upstream
// merges do not conflict there. `exchange` calls `unreadableIsNetwork` once,
// after upstream's own 5xx and 429 check; `ServerAuthorization.refresh`
// asks `keepsGrant` before upstream's sign-out cases.
extension OAuthTokenClient {
    /// A body that isn't a JSON object at all (a proxy's error page, a
    /// captive portal) says nothing about the grant: it is tried again like
    /// a network failure. A redirect is the endpoint's answer, and stays
    /// invalid.
    static func unreadableIsNetwork(_ response: HTTPResponse) throws {
        guard !(300..<400).contains(response.status),
              !((try? JSONSerialization.jsonObject(with: response.body)) is [String: Any]) else { return }
        throw OAuthError.network
    }
}

extension OAuthError {
    /// A failed refresh that keeps the grant, where upstream would sign out:
    /// only the authorization server saying the grant is no good
    /// (`invalid_grant`) means signing in again. Any other error code (a busy
    /// or misconfigured sign-in server) and an answer that isn't OAuth keep
    /// the grant for the next try, so a team server isn't signed out by a
    /// sign-in server's bad moment. Everything else is upstream's to decide.
    static func keepsGrant(_ error: any Error) -> Bool {
        switch error {
        case OAuthError.server(code: "invalid_grant", _): false
        case OAuthError.server, OAuthError.invalidResponse: true
        default: false
        }
    }
}
