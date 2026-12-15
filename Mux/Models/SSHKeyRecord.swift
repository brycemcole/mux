import Foundation

struct SSHKeyRecord: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var label: String
    var algorithm: String
    var publicKey: String
    var fingerprint: String
    var hasPassphrase: Bool
    var createdAt: Date

    init(
        id: UUID = UUID(),
        label: String,
        algorithm: String,
        publicKey: String,
        fingerprint: String,
        hasPassphrase: Bool = false,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.label = label
        self.algorithm = algorithm
        self.publicKey = publicKey
        self.fingerprint = fingerprint
        self.hasPassphrase = hasPassphrase
        self.createdAt = createdAt
    }

    var installCommand: String {
        let escaped = publicKey.replacingOccurrences(of: "'", with: "'\\''")
        return "mkdir -p ~/.ssh && chmod 700 ~/.ssh && echo '\(escaped)' >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
    }
}
