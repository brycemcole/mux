import SwiftUI

struct CLIAccountEditorSheet: View {
    @Bindable var store: DeviceStore
    let existingProfile: CLIAccountProfile?
    var initialTool: CLIToolKind = .claude
    var onSaved: ((CLIAccountProfile) -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var tool: CLIToolKind = .claude
    @State private var name: String = ""
    @State private var customCommand: String = ""
    @State private var customConfigEnvVar: String = ""

    private var isEditing: Bool { existingProfile != nil }

    private var previewSlug: String {
        if let existing = existingProfile {
            return existing.slug
        }
        return CLIAccountProfile.uniqueSlug(
            for: name.isEmpty ? "account" : name,
            tool: tool,
            existing: store.cliProfiles
        )
    }

    private var canSave: Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return false }
        if tool == .custom {
            return !customCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("CLI Tool") {
                    Picker("CLI", selection: $tool) {
                        ForEach(CLIToolKind.allCases) { kind in
                            Label(kind.title, systemImage: kind.systemImage)
                                .tag(kind)
                        }
                    }
                    .disabled(isEditing)

                    TextField("Account Name", text: $name)
                        .autocorrectionDisabled()
                }

                if tool == .custom {
                    Section {
                        TextField("CLI Command", text: $customCommand)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())

                        TextField("Config Variable (Optional)", text: $customConfigEnvVar)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                    } header: {
                        Text("Custom CLI")
                    } footer: {
                        Text("Add a config variable only if your CLI requires one.")
                    }
                }

                Section {
                    DisclosureGroup("Session Details") {
                        LabeledContent("tmux Session") {
                            Text("mux-\(tool.rawValue)-\(previewSlug)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        LabeledContent("Config Folder") {
                            Text("~/.mux/profiles/\(tool.rawValue)/\(previewSlug)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("This account has a separate login and settings.")
                }
            }
            .navigationTitle(isEditing ? "Edit CLI Account" : "New CLI Account")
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
            .onAppear {
                if let existing = existingProfile {
                    tool = existing.tool
                    name = existing.name
                    customCommand = existing.customCommand
                    customConfigEnvVar = existing.customConfigEnvVar
                } else {
                    tool = initialTool
                    let existingCount = store.cliProfiles.filter { $0.tool == initialTool }.count
                    name = "Account \(existingCount + 1)"
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile = CLIAccountProfile(
            id: existingProfile?.id ?? UUID(),
            tool: tool,
            name: trimmedName,
            slug: existingProfile?.slug ?? previewSlug,
            customCommand: customCommand.trimmingCharacters(in: .whitespacesAndNewlines),
            customConfigEnvVar: customConfigEnvVar.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        store.addOrUpdateCLIProfile(profile)
        let saved = store.cliProfiles.first { $0.id == profile.id } ?? profile
        onSaved?(saved)
        dismiss()
    }
}

struct CLIAccountsSettingsView: View {
    @Bindable var store: DeviceStore
    @State private var showAddProfile = false
    @State private var editingProfile: CLIAccountProfile?

    var body: some View {
        List {
            if store.cliProfiles.isEmpty {
                ContentUnavailableView {
                    Label("No CLI Accounts", systemImage: "person.2")
                } description: {
                    Text("Keep separate logins for the same tool.")
                } actions: {
                    Button("Add Account") {
                        showAddProfile = true
                    }
                    .buttonStyle(.borderedProminent)
                }
                .listRowBackground(Color.clear)
            } else {
                ForEach(CLIToolKind.allCases) { kind in
                    let profiles = store.cliProfiles.filter { $0.tool == kind }
                    if !profiles.isEmpty {
                        Section(kind.title) {
                            ForEach(profiles) { profile in
                                Button {
                                    editingProfile = profile
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: profile.tool.systemImage)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.tint)
                                            .frame(width: 32, height: 32)
                                            .background(.tint.opacity(0.12), in: .rect(cornerRadius: 8))

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(profile.name)
                                                .font(.headline)
                                                .foregroundStyle(.primary)
                                            Text(profile.tmuxSessionName)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                    }
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        store.deleteCLIProfile(profile)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("CLI Accounts")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showAddProfile = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add CLI Account")
            }
        }
        .sheet(isPresented: $showAddProfile) {
            CLIAccountEditorSheet(store: store, existingProfile: nil)
        }
        .sheet(item: $editingProfile) { profile in
            CLIAccountEditorSheet(store: store, existingProfile: profile)
        }
    }
}
