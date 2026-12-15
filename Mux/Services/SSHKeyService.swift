import Foundation
import Crypto
import Citadel
import NIO
@preconcurrency import NIOSSH

enum SSHKeyServiceError: LocalizedError {
    case unsupportedOrInvalidKey(String)
    case missingPrivateKey

    var errorDescription: String? {
        switch self {
        case .unsupportedOrInvalidKey(let detail):
            "Could not parse SSH private key: \(detail)"
        case .missingPrivateKey:
            "Private key material was not found in Keychain."
        }
    }
}

struct ParsedSSHKey {
    let algorithm: String
    let publicKey: String
    let fingerprint: String
}

enum SSHKeyService {
    static func generateEd25519(label: String) -> (record: SSHKeyRecord, privateKeyPEM: String) {
        let key = Curve25519.Signing.PrivateKey()
        let comment = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "mux@ios" : label
        let privateKeyPEM = key.makeSSHRepresentation(comment: comment)
        let (publicKey, fingerprint) = formatEd25519PublicKey(key.publicKey, comment: comment)
        let record = SSHKeyRecord(
            label: comment,
            algorithm: "Ed25519",
            publicKey: publicKey,
            fingerprint: fingerprint,
            hasPassphrase: false
        )
        return (record, privateKeyPEM)
    }

    static func parsePrivateKey(pem: String, passphrase: String?, comment: String) throws -> ParsedSSHKey {
        let trimmed = pem.trimmingCharacters(in: .whitespacesAndNewlines)
        let decryptionData = passphrase.flatMap { $0.isEmpty ? nil : Data($0.utf8) }

        if let ed25519 = (try? Curve25519.Signing.PrivateKey(sshEd25519: trimmed, decryptionKey: decryptionData))
            ?? extractUnencryptedOpenSSHEd25519(from: trimmed)
        {
            let info = HostKeyTrustStore.fingerprint(for: NIOSSHPrivateKey(ed25519Key: ed25519).publicKey)
            let pub = comment.isEmpty ? info.openSSH : "\(info.openSSH) \(comment)"
            return ParsedSSHKey(algorithm: "Ed25519", publicKey: pub, fingerprint: info.fingerprint)
        }

        if let rsa = try? Insecure.RSA.PrivateKey(sshRsa: trimmed, decryptionKey: decryptionData) {
            let info = HostKeyTrustStore.fingerprint(for: NIOSSHPrivateKey(custom: rsa).publicKey)
            let pub = comment.isEmpty ? info.openSSH : "\(info.openSSH) \(comment)"
            return ParsedSSHKey(algorithm: "RSA", publicKey: pub, fingerprint: info.fingerprint)
        }

        if let p256 = try? P256.Signing.PrivateKey(pemRepresentation: trimmed) {
            let info = HostKeyTrustStore.fingerprint(for: NIOSSHPrivateKey(p256Key: p256).publicKey)
            let pub = comment.isEmpty ? info.openSSH : "\(info.openSSH) \(comment)"
            return ParsedSSHKey(algorithm: "ECDSA P-256", publicKey: pub, fingerprint: info.fingerprint)
        }

        if let p384 = try? P384.Signing.PrivateKey(pemRepresentation: trimmed) {
            let info = HostKeyTrustStore.fingerprint(for: NIOSSHPrivateKey(p384Key: p384).publicKey)
            let pub = comment.isEmpty ? info.openSSH : "\(info.openSSH) \(comment)"
            return ParsedSSHKey(algorithm: "ECDSA P-384", publicKey: pub, fingerprint: info.fingerprint)
        }

        if let p521 = try? P521.Signing.PrivateKey(pemRepresentation: trimmed) {
            let info = HostKeyTrustStore.fingerprint(for: NIOSSHPrivateKey(p521Key: p521).publicKey)
            let pub = comment.isEmpty ? info.openSSH : "\(info.openSSH) \(comment)"
            return ParsedSSHKey(algorithm: "ECDSA P-521", publicKey: pub, fingerprint: info.fingerprint)
        }

        throw SSHKeyServiceError.unsupportedOrInvalidKey("Ensure it is an OpenSSH Ed25519/RSA or PEM ECDSA private key and check the passphrase.")
    }

    nonisolated static func authenticationMethod(
        username: String,
        privateKeyPEM: String,
        passphrase: String?
    ) throws -> SSHAuthenticationMethod {
        let trimmed = privateKeyPEM.trimmingCharacters(in: .whitespacesAndNewlines)
        let decryptionData = passphrase.flatMap { $0.isEmpty ? nil : Data($0.utf8) }

        if let ed25519 = (try? Curve25519.Signing.PrivateKey(sshEd25519: trimmed, decryptionKey: decryptionData))
            ?? extractUnencryptedOpenSSHEd25519(from: trimmed)
        {
            return .ed25519(username: username, privateKey: ed25519)
        }
        if let rsa = try? Insecure.RSA.PrivateKey(sshRsa: trimmed, decryptionKey: decryptionData) {
            return .rsa(username: username, privateKey: rsa)
        }
        if let p256 = try? P256.Signing.PrivateKey(pemRepresentation: trimmed) {
            return .p256(username: username, privateKey: p256)
        }
        if let p384 = try? P384.Signing.PrivateKey(pemRepresentation: trimmed) {
            return .p384(username: username, privateKey: p384)
        }
        if let p521 = try? P521.Signing.PrivateKey(pemRepresentation: trimmed) {
            return .p521(username: username, privateKey: p521)
        }

        throw SSHKeyServiceError.unsupportedOrInvalidKey("Unsupported key format or wrong passphrase.")
    }

    /// Fallback parser for unencrypted OpenSSH Ed25519 keys (including keys written by
    /// Citadel's `makeSSHRepresentation`, which double-wraps the public key blob and can
    /// emit 8-byte padding that Citadel's own strict parser rejects).
    nonisolated private static func extractUnencryptedOpenSSHEd25519(from pem: String) -> Curve25519.Signing.PrivateKey? {
        let stripped = pem
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let begin = "-----BEGIN OPENSSH PRIVATE KEY-----"
        let end = "-----END OPENSSH PRIVATE KEY-----"
        guard stripped.hasPrefix(begin), stripped.hasSuffix(end) else { return nil }
        let b64 = String(stripped.dropFirst(begin.count).dropLast(end.count))
        guard let data = Data(base64Encoded: b64) else { return nil }

        var offset = 0
        func readBytes(_ count: Int) -> Data? {
            guard count >= 0, offset + count <= data.count else { return nil }
            let slice = data.subdata(in: offset..<(offset + count))
            offset += count
            return slice
        }
        func readUInt32() -> UInt32? {
            guard let b = readBytes(4) else { return nil }
            return b.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        }
        func readSSHString() -> Data? {
            guard let len = readUInt32() else { return nil }
            return readBytes(Int(len))
        }

        // Magic: "openssh-key-v1\0"
        guard let magic = readBytes(15), magic == Data("openssh-key-v1\0".utf8) else { return nil }
        guard let cipher = readSSHString(), cipher == Data("none".utf8) else { return nil }
        guard let kdf = readSSHString(), kdf == Data("none".utf8) else { return nil }
        guard readSSHString() != nil else { return nil } // kdf options
        guard let keyCount = readUInt32(), keyCount == 1 else { return nil }
        guard readSSHString() != nil else { return nil } // public key blob (skip)
        guard let privBlob = readSSHString() else { return nil }

        // Parse private key section
        var pOff = 0
        func pRead(_ count: Int) -> Data? {
            guard count >= 0, pOff + count <= privBlob.count else { return nil }
            let slice = privBlob.subdata(in: pOff..<(pOff + count))
            pOff += count
            return slice
        }
        func pReadUInt32() -> UInt32? {
            guard let b = pRead(4) else { return nil }
            return b.withUnsafeBytes { $0.load(as: UInt32.self).bigEndian }
        }
        func pReadString() -> Data? {
            guard let len = pReadUInt32() else { return nil }
            return pRead(Int(len))
        }

        guard let c0 = pReadUInt32(), let c1 = pReadUInt32(), c0 == c1 else { return nil }
        guard let keyType = pReadString(), keyType == Data("ssh-ed25519".utf8) else { return nil }
        guard pReadString() != nil else { return nil } // 32-byte pubkey
        guard let privAndPub = pReadString(), privAndPub.count >= 32 else { return nil }

        let seed = privAndPub.prefix(32)
        return try? Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    }

    private static func formatEd25519PublicKey(
        _ publicKey: Curve25519.Signing.PublicKey,
        comment: String
    ) -> (publicKey: String, fingerprint: String) {
        let keyType = Data("ssh-ed25519".utf8)
        let rawKey = publicKey.rawRepresentation
        var blob = Data()
        blob.appendBigEndianUInt32(UInt32(keyType.count))
        blob.append(keyType)
        blob.appendBigEndianUInt32(UInt32(rawKey.count))
        blob.append(rawKey)

        let base64 = blob.base64EncodedString()
        let digest = SHA256.hash(data: blob)
        let fp = "SHA256:" + Data(digest).base64EncodedString().trimmingCharacters(in: CharacterSet(charactersIn: "="))
        let suffix = comment.isEmpty ? "" : " \(comment)"
        return ("ssh-ed25519 \(base64)\(suffix)", fp)
    }
}

private extension Data {
    mutating func appendBigEndianUInt32(_ value: UInt32) {
        var bigEndian = value.bigEndian
        Swift.withUnsafeBytes(of: &bigEndian) { append(contentsOf: $0) }
    }
}
