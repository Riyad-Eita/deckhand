import DeckhandSSH
import Foundation

/// The keys this device makes for logging in: in the Secure Enclave when it can (the private key never leaves the
/// chip), otherwise Ed25519. Keys that sync through iCloud Keychain must be Ed25519, since a Secure Enclave key only
/// works on the device that made it.
@MainActor
enum DeviceKeys {
    nonisolated static var secureEnclaveAvailable: Bool { SecureEnclaveKeys.isAvailable }

    /// Whether new keys are made in the Secure Enclave.
    static var useSecureEnclave: Bool {
        secureEnclaveAvailable && AppSettings.shared.secureEnclaveKeys && !AppSettings.shared.syncKeys
    }

    static func generate(comment: String) -> (privateKey: String, publicKey: String) {
        if useSecureEnclave, let key = try? SecureEnclaveKeys.generate(comment: comment) { return key }
        return SSHKeys.generateEd25519(comment: comment)
    }

    nonisolated static func isSecureEnclave(_ stored: String) -> Bool { SecureEnclaveKeys.isSecureEnclave(stored) }
}
