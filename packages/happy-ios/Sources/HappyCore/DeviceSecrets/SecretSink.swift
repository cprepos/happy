import Foundation

/// Where one field of an approved credential goes: the phone's clipboard
/// (the default), typed into the viewer, or the remote clipboard.
/// Implementations live in HappyUI. A sink reads the field only inside
/// `Credential.withBytes` and keeps no copy once `deliver` returns.
public protocol SecretSink {
    func deliver(_ c: Credential, field: CredentialField) async throws
}
