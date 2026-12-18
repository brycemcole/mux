import Foundation
import Observation
import SwiftUI
import os

@Observable
final class DeviceStore {
    private let logger = Logger(subsystem: "com.brycecole.mux", category: "DeviceStore")

    var devices: [Device] = []
    var keys: [SSHKeyRecord] = []
    var snippets: [CommandSnippet] = CommandSnippet.defaults
    var cliProfiles: [CLIAccountProfile] = []
    var appearance: AppAppearance = .system {
        didSet { savePreferences() }
    }
    var lightTheme: TerminalTheme = .paper {
        didSet { savePreferences() }
    }
    var darkTheme: TerminalTheme = .obsidian {
        didSet { savePreferences() }
    }
    var fontSize: Double = 13.5 {
        didSet { savePreferences() }
    }
    var hapticsEnabled: Bool = true {
        didSet { savePreferences() }
    }
    var autoReconnect: Bool = true {
        didSet { savePreferences() }
    }
    var verifyHostKeys: Bool = true {
        didSet { savePreferences() }
    }
    var notifyOnAgentReady: Bool = true {
        didSet { savePreferences() }
    }
    var useMetalRenderer: Bool = false {
        didSet { savePreferences() }
    }
    var visualBellEnabled: Bool = true {
        didSet { savePreferences() }
    }

    var onDeviceUpdated: ((Device) -> Void)?

    private var isLoading = false
    private var prefsSaveTask: Task<Void, Never>?
    private let ioQueue = DispatchQueue(label: "com.brycecole.mux.store.io", qos: .utility)

    private let baseURL: URL
    private let devicesURL: URL
    private let keysURL: URL
    private let prefsURL: URL
    private let snippetsURL: URL
    private let cliProfilesURL: URL

    private struct Preferences: Codable {
        var theme: TerminalTheme?
        var appearance: AppAppearance?
        var lightTheme: TerminalTheme?
        var darkTheme: TerminalTheme?
        var fontSize: Double
        var hapticsEnabled: Bool
        var autoReconnect: Bool?
        var verifyHostKeys: Bool?
        var notifyOnAgentReady: Bool?
        var useMetalRenderer: Bool?
        var visualBellEnabled: Bool?
    }

    func theme(for colorScheme: ColorScheme) -> TerminalTheme {
        colorScheme == .light ? lightTheme : darkTheme
    }

    func setTheme(_ theme: TerminalTheme) {
        if theme.isLight {
            lightTheme = theme
        } else {
            darkTheme = theme
        }
    }

    init(storageDirectory: URL? = nil) {
        let dir = storageDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("Mux", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.baseURL = dir
        self.devicesURL = dir.appendingPathComponent("devices.json")
        self.keysURL = dir.appendingPathComponent("keys.json")
        self.prefsURL = dir.appendingPathComponent("preferences.json")
        self.snippetsURL = dir.appendingPathComponent("snippets.json")
        self.cliProfilesURL = dir.appendingPathComponent("cli_profiles.json")
        load()
    }

    func addOrUpdate(_ device: Device, password: String? = nil) {
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            devices[index] = device
        } else {
            devices.insert(device, at: 0)
        }
        if case .sshKey = device.authMethod {
            KeychainStore.delete(for: KeychainStore.passwordAccount(for: device.id))
        } else if let password {
            if password.isEmpty {
                KeychainStore.delete(for: KeychainStore.passwordAccount(for: device.id))
            } else {
                do {
                    try KeychainStore.set(password, for: KeychainStore.passwordAccount(for: device.id))
                } catch {
                    logger.error("Failed to store password in Keychain: \(error.localizedDescription)")
                }
            }
        }
        saveDevices()
        onDeviceUpdated?(device)
    }

    func deleteDevice(_ device: Device) {
        devices.removeAll { $0.id == device.id }
        KeychainStore.delete(for: KeychainStore.passwordAccount(for: device.id))
        saveDevices()
    }

    func markConnected(_ deviceID: UUID) {
        guard let index = devices.firstIndex(where: { $0.id == deviceID }) else { return }
        devices[index].lastConnectedAt = Date()
        saveDevices()
    }

    func savedPassword(for deviceID: UUID) -> String? {
        KeychainStore.get(for: KeychainStore.passwordAccount(for: deviceID))
    }

    func addKey(_ record: SSHKeyRecord, privateKeyPEM: String, passphrase: String?) throws {
        let keyAccount = KeychainStore.privateKeyAccount(for: record.id)
        try KeychainStore.set(privateKeyPEM, for: keyAccount)
        if let passphrase, !passphrase.isEmpty {
            do {
                try KeychainStore.set(passphrase, for: KeychainStore.passphraseAccount(for: record.id))
            } catch {
                KeychainStore.delete(for: keyAccount)
                throw error
            }
        }
        keys.insert(record, at: 0)
        saveKeys()
    }

    func deleteKey(_ record: SSHKeyRecord) {
        keys.removeAll { $0.id == record.id }
        KeychainStore.delete(for: KeychainStore.privateKeyAccount(for: record.id))
        KeychainStore.delete(for: KeychainStore.passphraseAccount(for: record.id))
        for index in devices.indices {
            if case .sshKey(let keyID) = devices[index].authMethod, keyID == record.id {
                devices[index].authMethod = .password
            }
        }
        saveKeys()
        saveDevices()
    }

    func key(for id: UUID) -> SSHKeyRecord? {
        keys.first { $0.id == id }
    }

    func privateKeyMaterial(for keyID: UUID) -> (pem: String, passphrase: String?)? {
        guard let pem = KeychainStore.get(for: KeychainStore.privateKeyAccount(for: keyID)) else {
            return nil
        }
        let pass = KeychainStore.get(for: KeychainStore.passphraseAccount(for: keyID))
        return (pem, pass)
    }

    private func load() {
        isLoading = true
        defer { isLoading = false }
        let decoder = JSONDecoder()
        if let data = try? Data(contentsOf: devicesURL),
           let decoded = try? decoder.decode([Device].self, from: data)
        {
            devices = decoded
        }
        if let data = try? Data(contentsOf: keysURL),
           let decoded = try? decoder.decode([SSHKeyRecord].self, from: data)
        {
            keys = decoded
        }
        if let data = try? Data(contentsOf: prefsURL),
           let prefs = try? decoder.decode(Preferences.self, from: data)
        {
            if let legacy = prefs.theme {
                if legacy.isLight { lightTheme = legacy } else { darkTheme = legacy }
            }
            if let value = prefs.lightTheme { lightTheme = value }
            if let value = prefs.darkTheme { darkTheme = value }
            if let value = prefs.appearance { appearance = value }
            fontSize = prefs.fontSize
            hapticsEnabled = prefs.hapticsEnabled
            if let value = prefs.autoReconnect { autoReconnect = value }
            if let value = prefs.verifyHostKeys { verifyHostKeys = value }
            if let value = prefs.notifyOnAgentReady { notifyOnAgentReady = value }
            if let value = prefs.useMetalRenderer { useMetalRenderer = value }
            if let value = prefs.visualBellEnabled { visualBellEnabled = value }
        }
        if let data = try? Data(contentsOf: snippetsURL),
           let decoded = try? decoder.decode([CommandSnippet].self, from: data)
        {
            snippets = decoded
        }
        if let data = try? Data(contentsOf: cliProfilesURL),
           let decoded = try? decoder.decode([CLIAccountProfile].self, from: data)
        {
            cliProfiles = decoded
        }
    }

    func addOrUpdateCLIProfile(_ profile: CLIAccountProfile) {
        var updated = profile
        if let index = cliProfiles.firstIndex(where: { $0.id == profile.id }) {
            updated.slug = cliProfiles[index].slug
            cliProfiles[index] = updated
        } else {
            updated.slug = CLIAccountProfile.uniqueSlug(
                for: profile.name,
                tool: profile.tool,
                existing: cliProfiles
            )
            cliProfiles.append(updated)
        }
        saveCLIProfiles()
    }

    func deleteCLIProfile(_ profile: CLIAccountProfile) {
        cliProfiles.removeAll { $0.id == profile.id }
        saveCLIProfiles()
    }

    private func saveCLIProfiles() {
        do {
            let data = try JSONEncoder().encode(cliProfiles)
            try data.write(to: cliProfilesURL, options: .atomic)
        } catch {
            logger.error("Failed to save CLI profiles: \(error.localizedDescription)")
        }
    }

    func addOrUpdateSnippet(_ snippet: CommandSnippet) {
        if let index = snippets.firstIndex(where: { $0.id == snippet.id }) {
            snippets[index] = snippet
        } else {
            snippets.insert(snippet, at: 0)
        }
        saveSnippets()
    }

    func deleteSnippet(_ snippet: CommandSnippet) {
        snippets.removeAll { $0.id == snippet.id }
        saveSnippets()
    }

    private func saveSnippets() {
        do {
            let data = try JSONEncoder().encode(snippets)
            try data.write(to: snippetsURL, options: .atomic)
        } catch {
            logger.error("Failed to save snippets: \(error.localizedDescription)")
        }
    }

    private func saveDevices() {
        do {
            let data = try JSONEncoder().encode(devices)
            try data.write(to: devicesURL, options: .atomic)
        } catch {
            logger.error("Failed to save devices: \(error.localizedDescription)")
        }
    }

    private func saveKeys() {
        do {
            let data = try JSONEncoder().encode(keys)
            try data.write(to: keysURL, options: .atomic)
        } catch {
            logger.error("Failed to save keys: \(error.localizedDescription)")
        }
    }

    private func savePreferences() {
        guard !isLoading else { return }
        let prefs = Preferences(
            appearance: appearance,
            lightTheme: lightTheme,
            darkTheme: darkTheme,
            fontSize: fontSize,
            hapticsEnabled: hapticsEnabled,
            autoReconnect: autoReconnect,
            verifyHostKeys: verifyHostKeys,
            notifyOnAgentReady: notifyOnAgentReady,
            useMetalRenderer: useMetalRenderer,
            visualBellEnabled: visualBellEnabled
        )
        let targetURL = prefsURL
        let logger = self.logger
        prefsSaveTask?.cancel()
        prefsSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            do {
                let data = try JSONEncoder().encode(prefs)
                ioQueue.async {
                    do {
                        try data.write(to: targetURL, options: .atomic)
                    } catch {
                        logger.error("Failed to save preferences: \(error.localizedDescription)")
                    }
                }
            } catch {
                logger.error("Failed to encode preferences: \(error.localizedDescription)")
            }
        }
    }
}

enum AppAppearance: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
