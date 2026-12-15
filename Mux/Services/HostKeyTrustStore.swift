import CryptoKit
import Foundation
import NIO
@preconcurrency import NIOSSH
import Observation

struct HostKeyChallenge: Identifiable, Sendable {
    let id = UUID()
    let hostKeyID: String
    let host: String
    let port: Int
    let fingerprint: String
    let keyType: String
    let openSSHPublicKey: String
    let previousFingerprint: String?

    var isMismatch: Bool { previousFingerprint != nil }
}

nonisolated struct TrustedHostKeyRecord: Codable, Sendable {
    let openSSHPublicKey: String
    let fingerprint: String
    let keyType: String
    let trustedAt: Date
}

enum HostKeyTrustStore {
    private static func account(for host: String, port: Int) -> String {
        "hostkey.\(host.lowercased()):\(port)"
    }

    nonisolated static func hostKeyID(host: String, port: Int) -> String {
        "\(host.lowercased()):\(port)"
    }

    nonisolated static func fingerprint(for publicKey: NIOSSHPublicKey) -> (fingerprint: String, keyType: String, openSSH: String) {
        let openSSH = String(openSSHPublicKey: publicKey)
        let parts = openSSH.split(separator: " ", maxSplits: 2)
        let keyType = parts.first.map(String.init) ?? "ssh"
        let rawData = parts.dropFirst().first.flatMap { Data(base64Encoded: String($0)) } ?? Data(openSSH.utf8)
        let digest = SHA256.hash(data: rawData)
        let b64 = Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return ("SHA256:\(b64)", keyType, openSSH)
    }

    static func record(for host: String, port: Int) -> TrustedHostKeyRecord? {
        guard let json = KeychainStore.get(for: account(for: host, port: port)),
              let data = json.data(using: .utf8)
        else { return nil }
        return try? JSONDecoder().decode(TrustedHostKeyRecord.self, from: data)
    }

    static func save(_ record: TrustedHostKeyRecord, for host: String, port: Int) {
        guard let data = try? JSONEncoder().encode(record),
              let json = String(data: data, encoding: .utf8)
        else { return }
        try? KeychainStore.set(json, for: account(for: host, port: port))
    }

    static func clear(for host: String, port: Int) {
        KeychainStore.delete(for: account(for: host, port: port))
    }
}

@Observable
final class HostKeyPromptCoordinator {
    static let shared = HostKeyPromptCoordinator()

    var pendingChallenge: HostKeyChallenge?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var queue: [(HostKeyChallenge, CheckedContinuation<Bool, Never>)] = []
    private var resolutionWaiters: [String: [CheckedContinuation<Bool, Never>]] = [:]

    func hasChallenge(host: String, port: Int) -> Bool {
        let keyID = HostKeyTrustStore.hostKeyID(host: host, port: port)
        if pendingChallenge?.hostKeyID == keyID {
            return true
        }
        return queue.contains { $0.0.hostKeyID == keyID }
    }

    func awaitResolution(host: String, port: Int) async -> Bool {
        let keyID = HostKeyTrustStore.hostKeyID(host: host, port: port)
        guard hasChallenge(host: host, port: port) else { return false }
        return await withCheckedContinuation { cont in
            resolutionWaiters[keyID, default: []].append(cont)
        }
    }

    func requestApproval(for challenge: HostKeyChallenge) async -> Bool {
        await withCheckedContinuation { cont in
            if pendingChallenge == nil {
                pendingChallenge = challenge
                continuation = cont
            } else {
                queue.append((challenge, cont))
            }
        }
    }

    func resolve(trusted: Bool) {
        let resolvedChallenge = pendingChallenge
        let current = continuation
        continuation = nil
        pendingChallenge = nil
        current?.resume(returning: trusted)

        if let keyID = resolvedChallenge?.hostKeyID,
           let waiters = resolutionWaiters.removeValue(forKey: keyID)
        {
            for waiter in waiters {
                waiter.resume(returning: trusted)
            }
        }

        if !queue.isEmpty {
            let next = queue.removeFirst()
            pendingChallenge = next.0
            continuation = next.1
        }
    }

    func cancelChallenges(forHost host: String, port: Int) {
        let keyID = HostKeyTrustStore.hostKeyID(host: host, port: port)
        let matchingQueued = queue.filter { $0.0.hostKeyID == keyID }
        queue.removeAll { $0.0.hostKeyID == keyID }
        for (_, cont) in matchingQueued {
            cont.resume(returning: false)
        }
        if let waiters = resolutionWaiters.removeValue(forKey: keyID) {
            for waiter in waiters {
                waiter.resume(returning: false)
            }
        }
        if pendingChallenge?.hostKeyID == keyID {
            resolve(trusted: false)
        }
    }
}

nonisolated final class TOFUHostKeyValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let host: String
    private let port: Int
    private let enforceVerification: Bool

    init(host: String, port: Int, enforceVerification: Bool) {
        self.host = host
        self.port = port
        self.enforceVerification = enforceVerification
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let info = HostKeyTrustStore.fingerprint(for: hostKey)
        let host = self.host
        let port = self.port
        let enforce = self.enforceVerification

        Task { @MainActor in
            let existing = HostKeyTrustStore.record(for: host, port: port)
            if let existing, existing.openSSHPublicKey == info.openSSH {
                validationCompletePromise.succeed(())
                return
            }

            if !enforce {
                Self.saveRecord(info: info, host: host, port: port)
                validationCompletePromise.succeed(())
                return
            }

            let challenge = HostKeyChallenge(
                hostKeyID: HostKeyTrustStore.hostKeyID(host: host, port: port),
                host: host,
                port: port,
                fingerprint: info.fingerprint,
                keyType: info.keyType,
                openSSHPublicKey: info.openSSH,
                previousFingerprint: existing?.fingerprint
            )
            let approved = await HostKeyPromptCoordinator.shared.requestApproval(for: challenge)
            if approved {
                Self.saveRecord(info: info, host: host, port: port)
                validationCompletePromise.succeed(())
            } else {
                validationCompletePromise.fail(HostKeyValidationError.rejected)
            }
        }
    }

    @MainActor
    private static func saveRecord(
        info: (fingerprint: String, keyType: String, openSSH: String),
        host: String,
        port: Int
    ) {
        let record = TrustedHostKeyRecord(
            openSSHPublicKey: info.openSSH,
            fingerprint: info.fingerprint,
            keyType: info.keyType,
            trustedAt: Date()
        )
        HostKeyTrustStore.save(record, for: host, port: port)
    }
}

nonisolated enum HostKeyValidationError: LocalizedError {
    case rejected

    var errorDescription: String? {
        "SSH host key was not trusted."
    }
}
