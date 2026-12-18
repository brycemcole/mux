import SwiftUI

struct DevicesView: View {
    @Bindable var store: DeviceStore
    @Bindable var sessionManager: SessionManager
    @Bindable var discovery: BonjourDiscoveryService

    @State private var showAddDevice = false
    @State private var editingDevice: Device?
    @State private var prefillHost: DiscoveredHost?
    @State private var passwordPromptDevice: Device?
    @State private var passwordPromptPreset: LaunchPreset?
    @State private var passwordPromptExistingSession: TerminalSession?
    @State private var enteredPassword: String = ""
    @State private var reachability = HostReachabilityService()
    @Environment(\.scenePhase) private var scenePhase

    private var unaddedDiscoveredHosts: [DiscoveredHost] {
        let configuredHosts = Set(store.devices.map { $0.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return discovery.discoveredHosts.filter { host in
            !configuredHosts.contains(host.suggestedHostname.lowercased())
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !sessionManager.sessions.isEmpty {
                    Section("Open Sessions") {
                        ForEach(sessionManager.sessions) { session in
                            Button {
                                sessionManager.focus(session)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: session.activePreset.systemImage)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.tint)
                                        .frame(width: 38, height: 38)
                                        .background(.tint.opacity(0.14), in: .rect(cornerRadius: 10))

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(session.device.name)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(session.activePreset.shortTitle)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }

                                    Spacer()

                                    switch session.state {
                                    case .connecting:
                                        Text("Connecting…")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    case .disconnected:
                                        Text("Disconnected")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    case .connected, .idle:
                                        EmptyView()
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 2)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    sessionManager.close(session)
                                } label: {
                                    Label("Close", systemImage: "xmark")
                                }
                            }
                        }
                    }
                }

                Section("Devices") {
                    if store.devices.isEmpty {
                        ContentUnavailableView {
                            Label("No Devices", systemImage: "server.rack")
                        } description: {
                            Text("Add a device to connect over SSH.")
                        } actions: {
                            Button("Add Device") {
                                showAddDevice = true
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .listRowBackground(Color.clear)
                    } else {
                        ForEach(store.devices) { device in
                            deviceRow(device)
                        }
                    }
                }

                Section {
                    if unaddedDiscoveredHosts.isEmpty {
                        Text(discovery.discoveredHosts.isEmpty ? "No nearby devices found yet." : "All nearby devices are already added.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(unaddedDiscoveredHosts) { host in
                            HStack(spacing: 12) {
                                Image(systemName: host.hasSSH ? "terminal" : "wifi")
                                    .foregroundStyle(.tint)
                                    .frame(width: 30, height: 30)
                                    .background(.tint.opacity(0.12), in: .rect(cornerRadius: 8))

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(host.name)
                                        .font(.subheadline.weight(.semibold))
                                    Text(host.suggestedHostname)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                    if !host.hasSSH {
                                        Text("SSH not advertised")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                Spacer()

                                Button("Add") {
                                    prefillHost = host
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("Local Network")
                        Spacer()
                        Button {
                            discovery.restart()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption)
                        }
                        .accessibilityLabel("Refresh nearby devices")
                    }
                }
            }
            .navigationTitle("Mux")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showAddDevice = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Device")

                    NavigationLink {
                        SettingsView(store: store)
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .refreshable {
                reachability.refresh(devices: store.devices)
                discovery.restart()
            }
            .task(id: store.devices.map { "\($0.id.uuidString)-\($0.host)-\($0.port)" }) {
                reachability.refresh(devices: store.devices)
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    reachability.refresh(devices: store.devices)
                }
            }
            .sheet(isPresented: $showAddDevice) {
                DeviceEditorSheet(store: store, existingDevice: nil, prefillHost: nil)
            }
            .sheet(item: $editingDevice) { device in
                DeviceEditorSheet(store: store, existingDevice: device, prefillHost: nil)
            }
            .sheet(item: $prefillHost) { host in
                DeviceEditorSheet(store: store, existingDevice: nil, prefillHost: host)
            }
            .alert(
                "Password for \(passwordPromptDevice?.name ?? "")",
                isPresented: Binding(
                    get: { passwordPromptDevice != nil },
                    set: {
                        if !$0 {
                            passwordPromptDevice = nil
                            passwordPromptExistingSession = nil
                        }
                    }
                )
            ) {
                SecureField("SSH Password", text: $enteredPassword)
                Button("Connect & Save") {
                    if let device = passwordPromptDevice {
                        store.addOrUpdate(device, password: enteredPassword)
                        if let existing = passwordPromptExistingSession {
                            sessionManager.focus(existing)
                            existing.connect(password: enteredPassword, keyMaterial: nil)
                        } else {
                            _ = sessionManager.openSession(
                                for: device,
                                preset: passwordPromptPreset,
                                passwordOverride: enteredPassword,
                                store: store
                            )
                        }
                    }
                    enteredPassword = ""
                    passwordPromptDevice = nil
                    passwordPromptExistingSession = nil
                }
                Button("Connect Once") {
                    if let device = passwordPromptDevice {
                        if let existing = passwordPromptExistingSession {
                            sessionManager.focus(existing)
                            existing.connect(password: enteredPassword, keyMaterial: nil)
                        } else {
                            _ = sessionManager.openSession(
                                for: device,
                                preset: passwordPromptPreset,
                                passwordOverride: enteredPassword,
                                store: store
                            )
                        }
                    }
                    enteredPassword = ""
                    passwordPromptDevice = nil
                    passwordPromptExistingSession = nil
                }
                Button("Cancel", role: .cancel) {
                    enteredPassword = ""
                    passwordPromptDevice = nil
                    passwordPromptExistingSession = nil
                }
            } message: {
                Text("Enter the SSH password for \(passwordPromptDevice?.addressSummary ?? "").")
            }
        }
    }

    private func deviceRow(_ device: Device) -> some View {
        Button {
            connect(device, preset: nil)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: device.icon)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 38, height: 38)
                    .background(.tint.opacity(0.14), in: .rect(cornerRadius: 10))

                VStack(alignment: .leading, spacing: 3) {
                    Text(device.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(device.addressSummary)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    Group {
                        if case .unreachable = reachability.statusByDeviceID[device.id] {
                            Text("\(device.networkKind.label) · Not reachable")
                        } else {
                            Text(device.networkKind.label)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Spacer()

                if device.defaultPreset != .shell {
                    Label(device.defaultPreset.shortTitle, systemImage: device.defaultPreset.systemImage)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
        .contextMenu {
            Button {
                connect(device, preset: .shell)
            } label: {
                Label("Connect Shell", systemImage: "terminal")
            }
            Button {
                connect(device, preset: .tmuxAttachOrNew)
            } label: {
                Label("Connect tmux", systemImage: "rectangle.split.2x1")
            }
            Divider()
            Button {
                connect(device, preset: .codex)
            } label: {
                Label("Launch Codex CLI", systemImage: "chevron.left.forwardslash.chevron.right")
            }
            Button {
                connect(device, preset: .claude)
            } label: {
                Label("Launch Claude Code", systemImage: "text.bubble")
            }
            Button {
                connect(device, preset: .agy)
            } label: {
                Label("Launch Agy CLI", systemImage: "command")
            }
            Button {
                connect(device, preset: .opencode)
            } label: {
                Label("Launch OpenCode", systemImage: "curlybraces")
            }
            if !store.cliProfiles.isEmpty {
                Menu {
                    ForEach(store.cliProfiles) { profile in
                        Button {
                            connect(device, preset: .cliProfile(profile))
                        } label: {
                            Label(profile.displayTitle, systemImage: profile.tool.systemImage)
                        }
                    }
                } label: {
                    Label("CLI Accounts", systemImage: "person.2")
                }
            }
            Divider()
            Button {
                editingDevice = device
            } label: {
                Label("Edit Device", systemImage: "pencil")
            }
            Button(role: .destructive) {
                store.deleteDevice(device)
            } label: {
                Label("Delete Device", systemImage: "trash")
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                store.deleteDevice(device)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            Button {
                editingDevice = device
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(.blue)
        }
    }

    private func connect(_ device: Device, preset: LaunchPreset?) {
        if preset == nil, let existing = sessionManager.existingSession(for: device.id) {
            if case .disconnected(let reason) = existing.state,
               case .password = device.authMethod,
               store.savedPassword(for: device.id) == nil,
               reason?.lowercased().contains("authentication") == true
            {
                passwordPromptDevice = device
                passwordPromptPreset = nil
                passwordPromptExistingSession = existing
                return
            }
            sessionManager.focus(existing)
            existing.verifyAliveOrReconnect(isAutomatic: false)
            return
        }
        if case .password = device.authMethod, store.savedPassword(for: device.id) == nil {
            passwordPromptDevice = device
            passwordPromptPreset = preset
            passwordPromptExistingSession = nil
            return
        }
        _ = sessionManager.openSession(for: device, preset: preset, store: store)
    }
}
