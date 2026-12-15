import SwiftUI

struct RootView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var store = DeviceStore()
    @State private var sessionManager = SessionManager()
    @State private var discovery = BonjourDiscoveryService()
    @State private var hostKeyCoordinator = HostKeyPromptCoordinator.shared

    var body: some View {
        DevicesView(
            store: store,
            sessionManager: sessionManager,
            discovery: discovery
        )
        .scrollEdgeEffectStyle(.soft, for: .all)
        .preferredColorScheme(store.appearance.colorScheme)
        .fullScreenCover(isPresented: $sessionManager.isPresentingTerminal) {
            TerminalWorkspaceView(
                sessionManager: sessionManager,
                store: store
            )
        }
        .onAppear {
            sessionManager.restoreSessionsIfNeeded(store: store)
            updateDiscoveryLifecycle()
            NotificationService.removeLegacyInbox()
            if store.notifyOnAgentReady {
                Task {
                    _ = await NotificationService.requestAuthorizationIfNeeded()
                }
            }
        }
        .onDisappear {
            discovery.stop()
        }
        .onChange(of: scenePhase) { _, newPhase in
            sessionManager.handleScenePhaseChange(newPhase)
            updateDiscoveryLifecycle()
        }
        .onChange(of: sessionManager.isPresentingTerminal) { _, _ in
            updateDiscoveryLifecycle()
        }
        .onOpenURL { url in
            handleIncomingURL(url)
        }
        .onReceive(NotificationCenter.default.publisher(for: .muxFocusSession)) { notification in
            if let uuid = notification.object as? UUID {
                sessionManager.restoreSessionsIfNeeded(store: store)
                sessionManager.focus(sessionID: uuid)
            }
        }
        .alert(
            hostKeyCoordinator.pendingChallenge?.isMismatch == true
                ? "Host Key Changed!"
                : "Verify SSH Host Key",
            isPresented: Binding(
                get: { !sessionManager.isPresentingTerminal && hostKeyCoordinator.pendingChallenge != nil },
                set: { if !$0 { hostKeyCoordinator.resolve(trusted: false) } }
            ),
            presenting: hostKeyCoordinator.pendingChallenge
        ) { _ in
            Button("Trust & Connect") {
                hostKeyCoordinator.resolve(trusted: true)
            }
            Button("Cancel", role: .cancel) {
                hostKeyCoordinator.resolve(trusted: false)
            }
        } message: { challenge in
            if let previous = challenge.previousFingerprint {
                Text(
                    "Warning: The \(challenge.keyType) host key for \(challenge.host):\(challenge.port) has changed.\n\nNew: \(challenge.fingerprint)\nPrevious: \(previous)"
                )
            } else {
                Text(
                    "First connection to \(challenge.host):\(challenge.port).\n\n\(challenge.keyType) fingerprint:\n\(challenge.fingerprint)"
                )
            }
        }
    }

    private func updateDiscoveryLifecycle() {
        if scenePhase == .active && !sessionManager.isPresentingTerminal {
            discovery.start()
        } else {
            discovery.stop()
        }
    }

    private func handleIncomingURL(_ url: URL) {
        guard url.scheme == "mux",
              url.host == "session",
              let idString = url.pathComponents.dropFirst().first,
              let uuid = UUID(uuidString: idString)
        else { return }
        sessionManager.restoreSessionsIfNeeded(store: store)
        sessionManager.focus(sessionID: uuid)
    }
}
