import SwiftUI

struct SettingsView: View {
    @Bindable var store: DeviceStore

    var body: some View {
        List {
            Section {
                NavigationLink {
                    KeysView(store: store)
                } label: {
                    SettingsRow("SSH Keys", systemImage: "key.fill", tint: .gray, value: store.keys.count)
                }
                NavigationLink {
                    CLIAccountsSettingsView(store: store)
                } label: {
                    SettingsRow("CLI Accounts", systemImage: "person.2.fill", tint: .orange, value: store.cliProfiles.count)
                }
                NavigationLink {
                    SnippetsSettingsView(store: store)
                } label: {
                    SettingsRow("Snippets", systemImage: "text.quote", tint: .purple, value: store.snippets.count)
                }
            }

            Section {
                NavigationLink {
                    DisplaySettingsView(store: store)
                } label: {
                    SettingsRow("Display & Text", systemImage: "textformat.size", tint: .blue)
                }
                NavigationLink {
                    TerminalSettingsView(store: store)
                } label: {
                    SettingsRow("Terminal", systemImage: "apple.terminal.fill", tint: .indigo)
                }
                NavigationLink {
                    ConnectionSettingsView(store: store)
                } label: {
                    SettingsRow("Connections", systemImage: "network", tint: .green)
                }
                NavigationLink {
                    NotificationSettingsView(store: store)
                } label: {
                    SettingsRow("Notifications", systemImage: "bell.badge.fill", tint: .red)
                }
            }

            Section {
                LabeledContent("Version", value: Self.versionString)
            }
        }
        .navigationTitle("Settings")
    }

    private static var versionString: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

private struct SettingsRow: View {
    let title: String
    let systemImage: String
    let tint: Color
    let value: Int?

    init(_ title: String, systemImage: String, tint: Color, value: Int? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.value = value
    }

    var body: some View {
        LabeledContent {
            if let value {
                Text("\(value)")
                    .monospacedDigit()
            }
        } label: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 29, height: 29)
                    .background(tint.gradient, in: .rect(cornerRadius: 7))
            }
        }
    }
}

private struct DisplaySettingsView: View {
    @Bindable var store: DeviceStore

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $store.appearance) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
            } footer: {
                Text("Automatic follows the system setting and switches terminal themes with it.")
            }

            Section("Terminal Theme") {
                NavigationLink {
                    ThemePickerView(
                        title: "Light Mode",
                        themes: TerminalTheme.lightThemes,
                        selection: $store.lightTheme,
                        fontSize: store.fontSize
                    )
                } label: {
                    ThemeRowLabel(title: "Light Mode", systemImage: "sun.max.fill", theme: store.lightTheme)
                }

                NavigationLink {
                    ThemePickerView(
                        title: "Dark Mode",
                        themes: TerminalTheme.darkThemes,
                        selection: $store.darkTheme,
                        fontSize: store.fontSize
                    )
                } label: {
                    ThemeRowLabel(title: "Dark Mode", systemImage: "moon.fill", theme: store.darkTheme)
                }
            }

            Section {
                LabeledContent("Font Size") {
                    Text("\(store.fontSize, specifier: "%g") pt")
                        .monospacedDigit()
                }
                Slider(value: $store.fontSize, in: 9...24, step: 0.5) {
                    Text("Font Size")
                } minimumValueLabel: {
                    Image(systemName: "textformat.size.smaller")
                } maximumValueLabel: {
                    Image(systemName: "textformat.size.larger")
                }
            } header: {
                Text("Text")
            } footer: {
                Text("You can also pinch the terminal to resize text.")
            }
        }
        .navigationTitle("Display & Text")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TerminalSettingsView: View {
    @Bindable var store: DeviceStore

    var body: some View {
        Form {
            Section {
                Toggle("Key Haptics", isOn: $store.hapticsEnabled)
                Toggle("Visual Bell", isOn: $store.visualBellEnabled)
            } footer: {
                Text("Visual Bell flashes the screen when a program rings the terminal bell.")
            }

            Section {
                Toggle("Metal Renderer", isOn: $store.useMetalRenderer)
            } footer: {
                Text("Draws the terminal on the GPU for smoother scrolling.")
            }
        }
        .navigationTitle("Terminal")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ConnectionSettingsView: View {
    @Bindable var store: DeviceStore

    var body: some View {
        Form {
            Section {
                Toggle("Auto-Reconnect", isOn: $store.autoReconnect)
            } footer: {
                Text("Reconnects automatically when the network drops or changes.")
            }

            Section {
                Toggle("Verify Host Keys", isOn: $store.verifyHostKeys)
            } footer: {
                Text("Asks you to trust a host the first time you connect and warns if its key changes later.")
            }
        }
        .navigationTitle("Connections")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct NotificationSettingsView: View {
    @Bindable var store: DeviceStore

    var body: some View {
        Form {
            Section {
                Toggle("Agent Finished", isOn: $store.notifyOnAgentReady)
                    .onChange(of: store.notifyOnAgentReady) { _, enabled in
                        guard enabled else { return }
                        Task {
                            let granted = await NotificationService.requestAuthorizationIfNeeded()
                            if !granted {
                                store.notifyOnAgentReady = false
                            }
                        }
                    }
            } footer: {
                Text("Notifies you when a coding agent finishes and is waiting for input in a session you aren't looking at.")
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ThemeRowLabel: View {
    let title: String
    let systemImage: String
    let theme: TerminalTheme

    var body: some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            Text(theme.name)
                .foregroundStyle(.secondary)
            ThemeSwatch(theme: theme)
        }
    }
}

private struct ThemeSwatch: View {
    let theme: TerminalTheme

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(Color(theme.backgroundColor))
            .overlay(alignment: .bottomLeading) {
                Capsule()
                    .fill(Color(theme.cursorColor))
                    .frame(width: 8, height: 3)
                    .padding(4)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(.primary.opacity(0.15), lineWidth: 0.5)
            }
            .frame(width: 26, height: 18)
    }
}

private struct ThemePickerView: View {
    let title: String
    let themes: [TerminalTheme]
    @Binding var selection: TerminalTheme
    let fontSize: Double

    var body: some View {
        List {
            Section {
                ForEach(themes) { theme in
                    Button {
                        selection = theme
                    } label: {
                        HStack(spacing: 14) {
                            ThemePreview(theme: theme, fontSize: fontSize)
                            Text(theme.name)
                                .foregroundStyle(.primary)
                            Spacer()
                            if selection == theme {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: selection)
    }
}

private struct ThemePreview: View {
    let theme: TerminalTheme
    let fontSize: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Text("~ ")
                    .foregroundStyle(Color(theme.cursorColor))
                Text("claude")
                    .foregroundStyle(Color(theme.foregroundColor))
            }
            HStack(spacing: 0) {
                Text("> ")
                    .foregroundStyle(Color(theme.foregroundColor).opacity(0.6))
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(theme.cursorColor))
                    .frame(width: 6, height: 11)
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .padding(.horizontal, 8)
        .frame(width: 96, height: 44, alignment: .leading)
        .background(Color(theme.backgroundColor), in: .rect(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
        }
    }
}

private struct SnippetsSettingsView: View {
    @Bindable var store: DeviceStore
    @State private var showAddSheet = false
    @State private var titleDraft = ""
    @State private var commandDraft = ""
    @State private var sendNewlineDraft = true

    var body: some View {
        List {
            ForEach(store.snippets) { snippet in
                VStack(alignment: .leading, spacing: 3) {
                    Text(snippet.title)
                        .font(.headline)
                    Text(snippet.command)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        store.deleteSnippet(snippet)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
        .navigationTitle("Snippets")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    titleDraft = ""
                    commandDraft = ""
                    sendNewlineDraft = true
                    showAddSheet = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            NavigationStack {
                Form {
                    TextField("Title (e.g. Tail Logs)", text: $titleDraft)
                    TextField("Command", text: $commandDraft, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                    Toggle("Press Enter After Sending", isOn: $sendNewlineDraft)
                }
                .navigationTitle("New Snippet")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showAddSheet = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            let snippet = CommandSnippet(
                                title: titleDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                                command: commandDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                                sendNewline: sendNewlineDraft
                            )
                            store.addOrUpdateSnippet(snippet)
                            showAddSheet = false
                        }
                        .disabled(
                            titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || commandDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        )
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }
}
