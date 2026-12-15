import SwiftUI
import UIKit

struct TmuxControlSheet: View {
    let session: TerminalSession
    @Bindable var store: DeviceStore
    @Environment(\.dismiss) private var dismiss

    @State private var newSessionName: String = ""
    @State private var renamingSessionName: String?
    @State private var renameDraft: String = ""
    @State private var capturedOutput: CapturedPaneText?
    @State private var isCapturing: Bool = false
    @State private var showAddProfile: Bool = false
    @State private var editingProfile: CLIAccountProfile?
    @State private var resettingProfile: CLIAccountProfile?

    private struct CapturedPaneText: Identifiable {
        let id = UUID()
        let title: String
        let text: String
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if store.cliProfiles.isEmpty {
                        Button {
                            showAddProfile = true
                        } label: {
                            Label {
                                Text("Add CLI Account")
                                    .foregroundStyle(.primary)
                            } icon: {
                                Image(systemName: "person.crop.circle.badge.plus")
                                    .foregroundStyle(.tint)
                            }
                        }
                    } else {
                        ForEach(store.cliProfiles) { profile in
                            let isCurrent = session.activeTmuxSessionName == profile.tmuxSessionName
                            let isRunning = session.tmuxSessions.contains { $0.name == profile.tmuxSessionName }

                            Button {
                                Task {
                                    await session.switchToCLIProfile(profile)
                                    dismiss()
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: profile.tool.systemImage)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 24)

                                    Text(profile.displayTitle)
                                        .foregroundStyle(.primary)

                                    Spacer()

                                    if isCurrent {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.tint)
                                            .accessibilityLabel("Current account")
                                    } else if isRunning {
                                        Text("Running")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(!session.state.isConnected || session.isSwitchingProfile)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    store.deleteCLIProfile(profile)
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    resettingProfile = profile
                                } label: {
                                    Label("Reset Login", systemImage: "arrow.counterclockwise")
                                }
                                .tint(.orange)
                                Button {
                                    editingProfile = profile
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                                .tint(.blue)
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("CLI Accounts")
                        Spacer()
                        Button {
                            showAddProfile = true
                        } label: {
                            Label("Add", systemImage: "plus")
                                .font(.caption.weight(.semibold))
                        }
                    }
                } footer: {
                    if session.isSwitchingProfile {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Switching accounts…")
                        }
                    }
                }

                Section("Quick Launch") {
                    ForEach([LaunchPreset.codex, .claude, .agy, .opencode, .tmuxAttachOrNew], id: \.self) { preset in
                        Button {
                            session.launchPreset(preset)
                            dismiss()
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.title)
                                        .foregroundStyle(.primary)
                                    Text(presetSubtitle(preset))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: preset.systemImage)
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }

                Section {
                    if session.isLoadingTmux {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Loading tmux sessions…")
                                .foregroundStyle(.secondary)
                        }
                    } else if session.tmuxSessions.isEmpty {
                        Text("No active tmux sessions detected.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(session.tmuxSessions) { tmux in
                            Button {
                                session.attachTmuxSession(tmux.name)
                                dismiss()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(tmux.name)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text("\(tmux.windowCount) window\(tmux.windowCount == 1 ? "" : "s")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if tmux.isAttached {
                                        Text("Attached")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                    }
                                    Image(systemName: "arrow.up.forward.app")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    Task { await session.killTmuxSession(tmux.name) }
                                } label: {
                                    Label("Kill", systemImage: "trash")
                                }
                                Button {
                                    renamingSessionName = tmux.name
                                    renameDraft = tmux.name
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                                .tint(.blue)
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("New tmux session name", text: $newSessionName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Create") {
                            session.createTmuxSession(newSessionName)
                            newSessionName = ""
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                } header: {
                    HStack {
                        Text("tmux Sessions")
                        Spacer()
                        Button {
                            Task { await session.refreshTmuxSessions() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption)
                        }
                        .disabled(!session.state.isConnected)
                    }
                }

                if !session.tmuxPanes.isEmpty {
                    Section("Windows & Panes") {
                        ForEach(session.tmuxPanes) { pane in
                            HStack(spacing: 10) {
                                Button {
                                    session.selectTmuxPane(pane)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 10) {
                                        Circle()
                                            .fill(pane.isActivePane && pane.isActiveWindow ? Color.green : Color.secondary.opacity(0.35))
                                            .frame(width: 8, height: 8)
                                        VStack(alignment: .leading, spacing: 2) {
                                            HStack(spacing: 6) {
                                                Text("\(pane.sessionName):\(pane.windowIndex).\(pane.paneIndex)")
                                                    .font(.subheadline.monospaced().weight(.semibold))
                                                    .foregroundStyle(.primary)
                                                Text(pane.currentCommand)
                                                    .font(.caption.weight(.medium))
                                                    .foregroundStyle(.tint)
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 2)
                                                    .background(.tint.opacity(0.12), in: .capsule)
                                            }
                                            Text("\(pane.windowName) · \(pane.shortPath)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    Task {
                                        await capturePane(target: pane.paneID, title: "\(pane.sessionName):\(pane.windowIndex).\(pane.paneIndex)")
                                    }
                                } label: {
                                    Image(systemName: "doc.text.magnifyingglass")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 32, height: 32)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Capture Pane Output")
                            }
                        }
                    }
                }

                Section("Pane & Window Shortcuts") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                        tmuxActionButton("Split Right", icon: "rectangle.split.2x1", key: "%")
                        tmuxActionButton("Split Down", icon: "rectangle.split.1x2", key: "\"")
                        tmuxActionButton("New Window", icon: "plus.rectangle", key: "c")
                        tmuxActionButton("Next Window", icon: "chevron.right.square", key: "n")
                        tmuxActionButton("Prev Window", icon: "chevron.left.square", key: "p")
                        tmuxActionButton("Zoom Pane", icon: "arrow.up.left.and.arrow.down.right", key: "z")
                        tmuxActionButton("Scroll Mode", icon: "scroll", key: "[")
                        tmuxActionButton("Detach", icon: "rectangle.portrait.and.arrow.right", key: "d")
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))

                    Button {
                        Task {
                            await capturePane(target: nil, title: "Active Pane Scrollback")
                        }
                    } label: {
                        HStack {
                            Label("Capture & Copy Scrollback", systemImage: "doc.on.doc")
                            Spacer()
                            if isCapturing {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(!session.state.isConnected || isCapturing)

                    Button {
                        Task {
                            await session.toggleSyncPanes()
                            dismiss()
                        }
                    } label: {
                        Label("Toggle Sync Panes", systemImage: "rectangle.2.swap")
                    }
                    .disabled(!session.state.isConnected)
                }

                Section("Saved Snippets") {
                    ForEach(store.snippets) { snippet in
                        Button {
                            if snippet.sendNewline {
                                session.sendCommand(snippet.command)
                            } else {
                                session.sendText(snippet.command)
                            }
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(snippet.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(snippet.command)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
            .navigationTitle("tmux & Tools")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await session.refreshTmuxSessions()
            }
            .alert(
                "Rename tmux Session",
                isPresented: Binding(
                    get: { renamingSessionName != nil },
                    set: { if !$0 { renamingSessionName = nil } }
                )
            ) {
                TextField("Session Name", text: $renameDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Rename") {
                    if let old = renamingSessionName {
                        let newName = renameDraft
                        Task { await session.renameTmuxSession(old, to: newName) }
                    }
                    renamingSessionName = nil
                }
                Button("Cancel", role: .cancel) {
                    renamingSessionName = nil
                }
            }
            .sheet(item: $capturedOutput) { capture in
                CapturedPaneSheet(title: capture.title, text: capture.text) { copied in
                    session.notifyClipboardCopied(copied)
                }
            }
            .sheet(isPresented: $showAddProfile) {
                CLIAccountEditorSheet(store: store, existingProfile: nil) { saved in
                    Task {
                        await session.switchToCLIProfile(saved)
                        dismiss()
                    }
                }
            }
            .sheet(item: $editingProfile) { profile in
                CLIAccountEditorSheet(store: store, existingProfile: profile)
            }
            .alert(
                "Reset Login for \(resettingProfile?.displayTitle ?? "")?",
                isPresented: Binding(
                    get: { resettingProfile != nil },
                    set: { if !$0 { resettingProfile = nil } }
                )
            ) {
                Button("Reset Login", role: .destructive) {
                    if let profile = resettingProfile {
                        Task { await session.resetCLIProfile(profile) }
                    }
                    resettingProfile = nil
                }
                Button("Cancel", role: .cancel) {
                    resettingProfile = nil
                }
            } message: {
                if let profile = resettingProfile {
                    Text("This stops tmux session '\(profile.tmuxSessionName)' and clears ~/\(profile.remoteProfileRelativePath) on \(session.device.name). Other accounts and your default CLI are untouched.")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func capturePane(target: String?, title: String) async {
        isCapturing = true
        defer { isCapturing = false }
        let output = await session.capturePaneOutput(target: target, lines: 500)
        let trimmed = output.trimmingCharacters(in: .newlines)
        capturedOutput = CapturedPaneText(
            title: title,
            text: trimmed.isEmpty ? "No tmux pane output captured. Make sure you're inside a tmux session." : trimmed
        )
    }

    private func tmuxActionButton(_ title: String, icon: String, key: String) -> some View {
        Button {
            session.sendTmuxCommand(key)
            dismiss()
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 12))
    }

    private func presetSubtitle(_ preset: LaunchPreset) -> String {
        switch preset {
        case .codex: "Attach or start codex inside tmux"
        case .claude: "Attach or start claude inside tmux"
        case .agy: "Attach or start agy inside tmux"
        case .opencode: "Attach or start opencode inside tmux"
        case .tmuxAttachOrNew: "Attach or start '\(session.device.defaultTmuxSession)'"
        default: ""
        }
    }
}

private struct CapturedPaneSheet: View {
    let title: String
    let text: String
    let onCopy: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            UIPasteboard.general.string = text
                            onCopy(text)
                            dismiss()
                        } label: {
                            Label("Copy All", systemImage: "doc.on.doc")
                        }
                        Button {
                            let tail = text.split(separator: "\n", omittingEmptySubsequences: false).suffix(40).joined(separator: "\n")
                            UIPasteboard.general.string = tail
                            onCopy(tail)
                            dismiss()
                        } label: {
                            Label("Copy Last 40 Lines", systemImage: "text.line.last.and.arrowtriangle.forward")
                        }
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
