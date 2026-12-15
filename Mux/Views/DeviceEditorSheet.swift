import SwiftUI

struct DeviceEditorSheet: View {
    @Bindable var store: DeviceStore
    let existingDevice: Device?
    let prefillHost: DiscoveredHost?

    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var host: String = ""
    @State private var portText: String = "22"
    @State private var username: String = ""
    @State private var networkKind: NetworkKind = .tailscale
    @State private var didManuallyChooseNetwork = false
    @State private var icon: String = "cpu"
    @State private var authSelection: AuthSelection = .password
    @State private var password: String = ""
    @State private var selectedKeyID: UUID?
    @State private var presetSelection: PresetSelection = .tmux
    @State private var preservedCLIProfile: CLIAccountProfile?
    @State private var customCommand: String = ""
    @State private var defaultTmuxSession: String = "main"

    private enum AuthSelection: String, CaseIterable {
        case password = "Password"
        case sshKey = "SSH Key"
    }

    private enum PresetSelection: Hashable {
        case shell
        case tmux
        case codex
        case claude
        case agy
        case opencode
        case custom
        case cliProfile(UUID)
    }

    private var parsedPort: Int? {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Int(trimmed), (1...65535).contains(value) else {
            return nil
        }
        return value
    }

    private var canSave: Bool {
        !host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && parsedPort != nil
            && (authSelection == .password || selectedKeyID != nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Connection") {
                    TextField("Name (e.g. Raspberry Pi)", text: $name)
                    TextField("Host or Tailscale IP (e.g. pi.ts.net, 100.x.y.z)", text: $host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .onChange(of: host) { _, newValue in
                            if !didManuallyChooseNetwork {
                                networkKind = NetworkKind.infer(from: newValue)
                            }
                        }

                    HStack {
                        TextField("Username (e.g. root, ubuntu)", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Divider()
                        TextField("Port", text: $portText)
                            .keyboardType(.numberPad)
                            .frame(width: 64)
                            .multilineTextAlignment(.trailing)
                    }

                    if parsedPort == nil {
                        Text("Port must be a number from 1 to 65535.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    Picker("Network", selection: $networkKind) {
                        ForEach(NetworkKind.allCases) { kind in
                            Label(kind.label, systemImage: kind.systemImage).tag(kind)
                        }
                    }
                    .onChange(of: networkKind) { _, _ in
                        didManuallyChooseNetwork = true
                    }
                }

                Section("Authentication") {
                    Picker("Method", selection: $authSelection) {
                        ForEach(AuthSelection.allCases, id: \.self) { method in
                            Text(method.rawValue).tag(method)
                        }
                    }
                    .pickerStyle(.segmented)

                    if authSelection == .password {
                        SecureField("Password (optional — stored in Keychain)", text: $password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else if store.keys.isEmpty {
                        Text("No SSH keys yet. Add or generate one in the Keys tab.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Picker("SSH Key", selection: $selectedKeyID) {
                            ForEach(store.keys) { key in
                                Text("\(key.label) (\(key.algorithm))").tag(Optional(key.id))
                            }
                        }
                    }
                }

                Section("On Connect") {
                    Picker("Launch Preset", selection: $presetSelection) {
                        Text("Shell").tag(PresetSelection.shell)
                        Text("tmux").tag(PresetSelection.tmux)
                        Text("Codex CLI").tag(PresetSelection.codex)
                        Text("Claude Code").tag(PresetSelection.claude)
                        Text("Agy CLI").tag(PresetSelection.agy)
                        Text("OpenCode").tag(PresetSelection.opencode)
                        if !store.cliProfiles.isEmpty {
                            ForEach(store.cliProfiles) { profile in
                                Text(profile.displayTitle).tag(PresetSelection.cliProfile(profile.id))
                            }
                        }
                        if let preservedCLIProfile,
                           !store.cliProfiles.contains(where: { $0.id == preservedCLIProfile.id })
                        {
                            Text(preservedCLIProfile.displayTitle).tag(PresetSelection.cliProfile(preservedCLIProfile.id))
                        }
                        Text("Custom").tag(PresetSelection.custom)
                    }

                    if presetSelection == .tmux {
                        TextField("tmux Session Name", text: $defaultTmuxSession)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    if presetSelection == .custom {
                        TextField("Command (e.g. tmux attach || zsh)", text: $customCommand)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                Section("Icon") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                        ForEach(Device.availableIcons, id: \.self) { symbol in
                            Button {
                                icon = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .font(.title3)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 42)
                                    .foregroundStyle(icon == symbol ? Color.accentColor : Color.primary)
                            }
                            .buttonStyle(.plain)
                            .glassEffect(
                                icon == symbol ? .regular.tint(.accentColor.opacity(0.25)) : .regular,
                                in: .rect(cornerRadius: 12)
                            )
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle(existingDevice == nil ? "Add Device" : "Edit Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(!canSave)
                }
            }
            .onAppear(perform: loadInitialState)
        }
    }

    private func loadInitialState() {
        if let device = existingDevice {
            name = device.name
            host = device.host
            portText = String(device.port)
            username = device.username
            networkKind = device.networkKind
            didManuallyChooseNetwork = true
            icon = device.icon
            defaultTmuxSession = device.defaultTmuxSession
            switch device.authMethod {
            case .password:
                authSelection = .password
                password = store.savedPassword(for: device.id) ?? ""
            case .sshKey(let keyID):
                authSelection = .sshKey
                selectedKeyID = keyID
            }
            switch device.defaultPreset {
            case .shell: presetSelection = .shell
            case .tmuxAttachOrNew: presetSelection = .tmux
            case .codex: presetSelection = .codex
            case .claude: presetSelection = .claude
            case .agy: presetSelection = .agy
            case .opencode: presetSelection = .opencode
            case .custom(let cmd):
                presetSelection = .custom
                customCommand = cmd
            case .cliProfile(let profile):
                preservedCLIProfile = profile
                presetSelection = .cliProfile(profile.id)
            }
        } else if let prefill = prefillHost {
            name = prefill.name
            host = prefill.suggestedHostname
            portText = String(prefill.port)
            networkKind = .local
            icon = prefill.name.lowercased().contains("pi") ? "cpu" : "server.rack"
            selectedKeyID = store.keys.first?.id
        } else {
            selectedKeyID = store.keys.first?.id
            if !store.keys.isEmpty {
                authSelection = .sshKey
            }
        }
    }

    private func save() {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = parsedPort ?? 22

        let auth: AuthMethod
        if authSelection == .sshKey, let keyID = selectedKeyID {
            auth = .sshKey(keyID)
        } else {
            auth = .password
        }

        let preset: LaunchPreset
        switch presetSelection {
        case .shell:
            preset = .shell
        case .tmux:
            preset = .tmuxAttachOrNew
        case .codex:
            preset = .codex
        case .claude:
            preset = .claude
        case .agy:
            preset = .agy
        case .opencode:
            preset = .opencode
        case .custom:
            preset = .custom(customCommand)
        case .cliProfile(let profileID):
            if let profile = store.cliProfiles.first(where: { $0.id == profileID }) ?? preservedCLIProfile {
                preset = .cliProfile(profile)
            } else {
                preset = .tmuxAttachOrNew
            }
        }

        let device = Device(
            id: existingDevice?.id ?? UUID(),
            name: trimmedName.isEmpty ? trimmedHost : trimmedName,
            host: trimmedHost,
            port: port,
            username: trimmedUser,
            networkKind: networkKind,
            icon: icon,
            authMethod: auth,
            defaultPreset: preset,
            defaultTmuxSession: defaultTmuxSession.isEmpty ? "main" : defaultTmuxSession,
            lastConnectedAt: existingDevice?.lastConnectedAt
        )

        store.addOrUpdate(device, password: authSelection == .password ? password : nil)
        dismiss()
    }
}
