import Foundation

// Our addition to the token endpoint's answer, kept out of OAuth.swift so
// upstream merges do not conflict there. `exchange` calls it once, after
// upstream's own 5xx and 429 check.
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
