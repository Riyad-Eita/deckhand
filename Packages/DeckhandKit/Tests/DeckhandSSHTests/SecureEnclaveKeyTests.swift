import CryptoKit
import Foundation
import NIOSSH
import Security
import Testing
@testable import DeckhandSSH
import DeckhandCore

struct SecureEnclaveKeyTests {
    /// Needs a Secure Enclave (Apple silicon Macs, iPhones); skipped on machines without one.
    @Test func makesAnOpenSSHKeyThatSigns() throws {
        guard SecureEnclaveKeys.isAvailable, let made = try? SecureEnclaveKeys.generate(comment: "deckhand@test") else { return }
        #expect(made.privateKey.hasPrefix(SecureEnclaveKeys.prefix))
        #expect(made.publicKey.hasPrefix("ecdsa-sha2-nistp256 ") && made.publicKey.hasSuffix(" deckhand@test"))
        #expect(SSHKeys.publicKeyLine(privateKey: made.privateKey, comment: "deckhand@test") == made.publicKey)
        // The stored handle turns back into the same key, and it signs what the public key verifies.
        let key = try SecureEnclaveKeys.key(made.privateKey)
        let message = Data("session".utf8)
        let signature = try key.signature(for: message)
        let pub = try P256.Signing.PublicKey(rawRepresentation: key.publicKey.rawRepresentation)
        #expect(pub.isValidSignature(signature, for: message))
        _ = try SSHKeys.authenticationMethod(username: "me", credential: .privateKey(made.privateKey, passphrase: nil))
        #expect(SSHKeys.fingerprint(openSSHPublicKey: made.publicKey).hasPrefix("SHA256:"))
    }

    /// Background checks run while the phone is locked: the key must work after the first unlock, on this device only.
    @Test func usableWhileLocked() {
        #expect(SecureEnclaveKeys.accessibility == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
    }

    @Test func foreignHandlesAreRefused() {
        #expect(throws: SSHError.self) { _ = try SecureEnclaveKeys.key(SecureEnclaveKeys.prefix + "bm90IGEga2V5") }
        #expect(SSHKeys.publicKeyLine(privateKey: SecureEnclaveKeys.prefix + "bm90IGEga2V5", comment: "x") == nil)
        #expect(!SecureEnclaveKeys.isSecureEnclave("-----BEGIN OPENSSH PRIVATE KEY-----"))
    }
}

/// A real login with a Secure Enclave key: the key is added to authorized_keys over a password login, used, and
/// removed again. Runs only with DECKHAND_SE_HOST/PORT/USER/PASSWORD on a machine with a Secure Enclave.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DECKHAND_SE_HOST"] != nil && SecureEnclaveKeys.isAvailable), .serialized)
struct LiveSecureEnclaveTests {
    @Test func logsInWithTheSecureEnclaveKey() async throws {
        let env = ProcessInfo.processInfo.environment
        let endpoint = SSHEndpoint(host: env["DECKHAND_SE_HOST"]!, port: Int(env["DECKHAND_SE_PORT"] ?? "22")!, username: env["DECKHAND_SE_USER"]!)
        let admin = SSHConnection(endpoint: endpoint, credential: .password(env["DECKHAND_SE_PASSWORD"]!))
        try await admin.connect(pinnedHostKey: nil, trustNewHostKey: { _, _ in true })
        let made = try SecureEnclaveKeys.generate(comment: "deckhand-se-test")
        let blob = try #require(AuthorizedKeys.blob(ofPublicKey: made.publicKey))
        #expect(KeyInstall.succeeded(try await admin.run(KeyInstall.command(publicKey: made.publicKey), timeout: .seconds(20))))
        do {
            let se = SSHConnection(endpoint: endpoint, credential: .privateKey(made.privateKey, passphrase: nil))
            try await se.connect(pinnedHostKey: nil, trustNewHostKey: { _, _ in true })
            let who = try await se.run("echo signed-in-with-secure-enclave", timeout: .seconds(20))
            #expect(who.stdout == "signed-in-with-secure-enclave\n")
            await se.disconnect()
        } catch {
            Issue.record("Secure Enclave login failed: \(error)")
        }
        _ = try await admin.run(AuthorizedKeys.removeCommand(blobs: [blob])!, timeout: .seconds(20))
        let left = try await admin.run("grep -c deckhand-se-test ~/.ssh/authorized_keys || true", timeout: .seconds(20))
        #expect(left.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "0")
        await admin.disconnect()
    }
}
