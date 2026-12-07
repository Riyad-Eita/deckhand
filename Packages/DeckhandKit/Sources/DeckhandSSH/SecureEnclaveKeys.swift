@preconcurrency import Citadel
import CryptoKit
import Foundation
import NIOCore
import NIOSSH
import Security

/// SSH keys made in the Secure Enclave (ECDSA P-256): the private key never exists outside the chip, so it can't be
/// copied off the device — not even from a backup. What's stored is an opaque handle only this device can use.
public enum SecureEnclaveKeys {
    /// Marks a stored "private key" that is a Secure Enclave handle.
    public static let prefix = "deckhand-secure-enclave:"

    public static var isAvailable: Bool { SecureEnclave.isAvailable }

    public static func isSecureEnclave(_ stored: String) -> Bool { stored.hasPrefix(prefix) }

    /// When the chip may sign with a new key.
    static var accessibility: CFString { kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }

    /// A new key in the Secure Enclave: the stored handle and the `ecdsa-sha2-nistp256 AAAA… comment` line.
    public static func generate(comment: String) throws -> (privateKey: String, publicKey: String) {
        var error: Unmanaged<CFError>?
        // Usable after the first unlock, like the other login secrets: checks and pushes run in the background while
        // the phone is locked. Face ID protection (KeyProtection) is a separate, stricter choice.
        guard let access = SecAccessControlCreateWithFlags(nil, accessibility, .privateKeyUsage, &error) else {
            throw error?.takeRetainedValue() ?? SSHError.unsupportedKey("Secure Enclave")
        }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        return (prefix + key.dataRepresentation.base64EncodedString(), publicKeyLine(for: key, comment: comment))
    }

    public static func publicKeyLine(for key: SecureEnclave.P256.Signing.PrivateKey, comment: String) -> String {
        String(openSSHPublicKey: NIOSSHPrivateKey(secureEnclaveP256Key: key).publicKey) + " " + comment
    }

    static func key(_ stored: String) throws -> SecureEnclave.P256.Signing.PrivateKey {
        guard stored.hasPrefix(prefix), let data = Data(base64Encoded: String(stored.dropFirst(prefix.count))) else {
            throw SSHError.unsupportedKey("Secure Enclave")
        }
        do {
            return try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: data)
        } catch {
            // A handle from another device (restored from a backup) or a reset Secure Enclave.
            throw SSHError.unsupportedKey(String(localized: "a Secure Enclave key from another device — make a new key here"))
        }
    }

    static func authenticationMethod(username: String, stored: String) throws -> SSHAuthenticationMethod {
        .custom(Offer(username: username, key: NIOSSHPrivateKey(secureEnclaveP256Key: try key(stored))))
    }

    /// Offers the Secure Enclave key once for public-key authentication.
    final class Offer: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
        let username: String
        let key: NIOSSHPrivateKey
        private var offered = false
        init(username: String, key: NIOSSHPrivateKey) { self.username = username; self.key = key }

        func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                    nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
            guard !offered, availableMethods.contains(.publicKey) else { nextChallengePromise.succeed(nil); return }
            offered = true
            nextChallengePromise.succeed(NIOSSHUserAuthenticationOffer(username: username, serviceName: "",
                                                                      offer: .privateKey(.init(privateKey: key))))
        }
    }
}
