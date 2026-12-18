import Foundation
import Network
import Observation
import SwiftUI
import UIKit

@Observable
final class SessionManager {
    var sessions: [TerminalSession] = []
    var activeSessionID: UUID? {
        didSet { syncVisibleSession() }
    }
    var isPresentingTerminal: Bool = false {
        didSet { syncVisibleSession() }
    }

    private static let lastActiveSessionKey = "mux.lastActiveSessionID"
    private static let terminalWasOpenKey = "mux.terminalWasOpen"

    private func syncVisibleSession() {
        NotificationService.visibleSessionID = isPresentingTerminal ? activeSessionID : nil
        guard didRestoreSessions else { return }
        let defaults = UserDefaults.standard
        defaults.set(activeSessionID?.uuidString, forKey: Self.lastActiveSessionKey)
        defaults.set(isPresentingTerminal && activeSessionID != nil, forKey: Self.terminalWasOpenKey)
    }

    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private let pathMonitor = NWPathMonitor()
    private let pathQueue = DispatchQueue(label: "com.brycecole.mux.netpath", qos: .utility)
    private var lastPathSignature: String?
    private weak var boundStore: DeviceStore?
    private var didRestoreSessions = false

    private struct SavedSessionRecord: Codable {
        let id: UUID?
        let deviceID: UUID
        let preset: LaunchPreset
        let createdAt: Date
        let tmuxSessionName: String?
    }

    private var savedSessionsURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("Mux", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("open_sessions.json")
    }

    init() {
        startPathMonitoring()
    }

    func restoreSessionsIfNeeded(store: DeviceStore) {
        bindStore(store)
        guard !didRestoreSessions else { return }
        let defaults = UserDefaults.standard
        let savedActiveID = defaults.string(forKey: Self.lastActiveSessionKey).flatMap(UUID.init(uuidString:))
        let terminalWasOpen = defaults.bool(forKey: Self.terminalWasOpenKey)

        defer {
            didRestoreSessions = true
            if let active = activeSession, terminalWasOpen {
                focus(active)
            }
        }
        defer {
            SessionLiveActivityController.cleanupOrphanedActivities(
                activeSessionIDs: Set(sessions.map(\.id))
            )
        }

        guard let data = try? Data(contentsOf: savedSessionsURL),
              let records = try? JSONDecoder().decode([SavedSessionRecord].self, from: data),
              !records.isEmpty
        else { return }

        var restored: [TerminalSession] = []
        for record in records {
            guard let device = store.devices.first(where: { $0.id == record.deviceID }) else { continue }
            let session = TerminalSession(
                id: record.id ?? UUID(),
                device: device,
                preset: record.preset,
                createdAt: record.createdAt,
                tmuxSessionNameOverride: record.tmuxSessionName
            )
            session.onPresetChanged = { [weak self] in
                self?.persistSessions()
            }
            session.applyPreferences(from: store)
            session.ensureCredentials(from: store)
            restored.append(session)
        }
        if !restored.isEmpty {
            sessions = restored
            activeSessionID = restored.first { $0.id == savedActiveID }?.id ?? restored.first?.id
        }
    }

    private func bindStore(_ store: DeviceStore) {
        boundStore = store
        store.onDeviceUpdated = { [weak self] updatedDevice in
            self?.syncUpdatedDevice(updatedDevice, store: store)
        }
    }

    private func syncUpdatedDevice(_ updated: Device, store: DeviceStore) {
        for session in sessions where session.device.id == updated.id {
            session.device = updated
            session.applyPreferences(from: store)
            session.ensureCredentials(from: store)
        }
    }

    private func persistSessions() {
        let records = sessions.map {
            SavedSessionRecord(
                id: $0.id,
                deviceID: $0.device.id,
                preset: $0.activePreset,
                createdAt: $0.createdAt,
                tmuxSessionName: $0.activeTmuxSessionName
            )
        }
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: savedSessionsURL, options: .atomic)
        }
    }

    deinit {
        pathMonitor.cancel()
    }

    var activeSession: TerminalSession? {
        sessions.first { $0.id == activeSessionID }
    }

    func existingSession(for deviceID: UUID) -> TerminalSession? {
        sessions.first { $0.device.id == deviceID }
    }

    func tabs(for deviceID: UUID) -> [TerminalSession] {
        sessions
            .filter { $0.device.id == deviceID }
            .sorted { $0.createdAt < $1.createdAt }
    }

    @discardableResult
    func openTab(
        for device: Device,
        preset: LaunchPreset,
        store: DeviceStore
    ) -> TerminalSession {
        openSession(
            for: device,
            preset: preset,
            reuseExisting: false,
            store: store
        )
    }

    func openSession(
        for device: Device,
        preset: LaunchPreset? = nil,
        passwordOverride: String? = nil,
        reuseExisting: Bool = false,
        store: DeviceStore
    ) -> TerminalSession {
        if reuseExisting, preset == nil, let existing = existingSession(for: device.id) {
            existing.applyPreferences(from: store)
            focus(existing)
            existing.verifyAliveOrReconnect(isAutomatic: false)
            return existing
        }

        let chosenPreset = preset ?? device.defaultPreset
        let sessionNameOverride = uniqueTmuxSessionName(for: device, preset: chosenPreset)
        let session = TerminalSession(
            device: device,
            preset: chosenPreset,
            tmuxSessionNameOverride: sessionNameOverride,
            ensureFreshTmuxSession: chosenPreset.prefersIsolatedSessionPerTab
        )
        session.onPresetChanged = { [weak self] in
            self?.persistSessions()
        }
        session.applyPreferences(from: store)

        let password: String?
        let keyMaterial: (pem: String, passphrase: String?)?

        switch device.authMethod {
        case .password:
            password = passwordOverride ?? store.savedPassword(for: device.id)
            keyMaterial = nil
        case .sshKey(let keyID):
            password = nil
            keyMaterial = store.privateKeyMaterial(for: keyID)
        }

        bindStore(store)
        sessions.insert(session, at: 0)
        activeSessionID = session.id
        isPresentingTerminal = true
        store.markConnected(device.id)
        persistSessions()
        session.connect(password: password, keyMaterial: keyMaterial)
        return session
    }

    func uniqueTmuxSessionName(for device: Device, preset: LaunchPreset) -> String? {
        guard preset.prefersIsolatedSessionPerTab,
              let baseName = preset.targetTmuxSessionName(defaultTmuxSession: device.defaultTmuxSession)
        else {
            return nil
        }
        let openTabs = tabs(for: device.id)
        var usedNames = Set(openTabs.compactMap(\.activeTmuxSessionName))
        usedNames.formUnion(openTabs.flatMap { $0.tmuxSessions.map(\.name) })
        return LaunchPreset.resolveFreshSessionName(
            baseName: baseName,
            preferred: baseName,
            existingRemoteSessions: usedNames
        )
    }

    func focus(_ session: TerminalSession) {
        activeSessionID = session.id
        isPresentingTerminal = true
        if let store = boundStore {
            session.connectIfIdle(store: store)
        }
    }

    func focus(sessionID: UUID) {
        guard let target = sessions.first(where: { $0.id == sessionID }) else { return }
        focus(target)
    }

    func close(_ session: TerminalSession) {
        let deviceID = session.device.id
        session.disconnect(keepBufferMessage: false)
        sessions.removeAll { $0.id == session.id }
        persistSessions()
        if activeSessionID == session.id {
            if let sibling = tabs(for: deviceID).last {
                activeSessionID = sibling.id
            } else {
                activeSessionID = sessions.first?.id
            }
            if activeSessionID == nil {
                isPresentingTerminal = false
            }
        }
    }

    func closeAll() {
        for session in sessions {
            session.disconnect(keepBufferMessage: false)
        }
        sessions.removeAll()
        persistSessions()
        activeSessionID = nil
        isPresentingTerminal = false
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .background:
            guard !sessions.isEmpty else { return }
            for session in sessions {
                session.didEnterBackground()
            }
            endBackgroundTaskIfNeeded()
            backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "MuxSSHKeepAlive") { [weak self] in
                Task { @MainActor in
                    if let self {
                        for session in self.sessions {
                            session.didSuspendInBackground()
                        }
                    }
                    self?.endBackgroundTaskIfNeeded()
                }
            }
        case .active:
            endBackgroundTaskIfNeeded()
            for session in sessions {
                session.verifyAliveOrReconnect(isAutomatic: true)
            }
        default:
            break
        }
    }

    private func startPathMonitoring() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let types = path.availableInterfaces.map { "\($0.type)" }.sorted().joined(separator: ",")
            let signature = "\(path.status)-\(types)"
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changed = self.lastPathSignature != nil && self.lastPathSignature != signature
                self.lastPathSignature = signature
                guard changed, path.status == .satisfied else { return }
                for session in self.sessions {
                    session.verifyAliveOrReconnect(isAutomatic: true)
                }
            }
        }
        pathMonitor.start(queue: pathQueue)
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }
}
