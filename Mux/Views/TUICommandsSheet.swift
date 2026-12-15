import SwiftUI
import UIKit

struct TUICommandsSheet: View {
    let session: TerminalSession
    @Environment(\.dismiss) private var dismiss

    @State private var discovery: TUIDiscoveryResult
    @State private var selectedTool: TUIToolKind
    @State private var isDiscovering: Bool = false
    @State private var searchText: String = ""
    @State private var discoveryTask: Task<Void, Never>?
    @State private var recentCommandIDs: [String] = []
    @State private var suppressNextToolChange = false

    init(session: TerminalSession) {
        self.session = session
        let initial = session.lastTUIDiscovery ?? TUIDiscoveryService.quickLocalEstimate(for: session)
        _discovery = State(initialValue: initial)
        _selectedTool = State(initialValue: initial.detectedTool == .unknown ? .claude : initial.detectedTool)
    }

    private var activeTool: TUIToolKind {
        selectedTool
    }

    private var activeModel: TUIModelOption? {
        discovery.activeModelOption()
    }

    private var activeEfforts: [TUIEffortOption] {
        discovery.effectiveEffortOptions(for: activeModel, tool: activeTool)
    }

    private var builtInCommands: [TUISlashCommand] {
        TUICommandCatalog.builtInCommands(for: activeTool)
    }

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredModels: [TUIModelOption] {
        guard !query.isEmpty else { return discovery.models }
        return discovery.models.filter {
            $0.displayName.lowercased().contains(query)
                || $0.id.lowercased().contains(query)
                || ($0.description?.lowercased().contains(query) ?? false)
        }
    }

    private var filteredBuiltInCommands: [TUISlashCommand] {
        guard !query.isEmpty else { return builtInCommands }
        return builtInCommands.filter { matchesQuery($0) }
    }

    private var filteredCustomCommands: [TUISlashCommand] {
        let all = discovery.discoveredCommands + discovery.discoveredSkills
        guard !query.isEmpty else { return all }
        return all.filter { matchesQuery($0) }
    }

    var body: some View {
        NavigationStack {
            List {
                toolPickerSection

                if query.isEmpty, !recentCommands.isEmpty {
                    Section("Recent") {
                        ForEach(recentCommands) { item in
                            commandRow(item)
                        }
                    }
                }

                if !query.isEmpty, !filteredModels.isEmpty {
                    Section("Matching Models") {
                        ForEach(filteredModels.prefix(8)) { model in
                            Button {
                                applyModel(model, effort: nil)
                            } label: {
                                modelRowLabel(model: model, isSelected: isCurrentModel(model))
                            }
                        }
                    }
                }

                ForEach([TUICommandCategory.model, .session, .mode, .tools], id: \.self) { category in
                    let items = filteredBuiltInCommands.filter { $0.category == category }
                    if !items.isEmpty {
                        Section(category.rawValue) {
                            ForEach(items) { item in
                                commandRow(item)
                            }
                        }
                    }
                }

                if !filteredCustomCommands.isEmpty {
                    Section {
                        ForEach(filteredCustomCommands) { item in
                            commandRow(item)
                        }
                    } header: {
                        Text("Commands & Skills")
                    } footer: {
                        Text("Swipe left to insert without sending.")
                    }
                }

                if query.isEmpty {
                    modelAndEffortSection
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search commands, models, skills")
            .navigationTitle("\(activeTool.shortTitle) Commands")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if isDiscovering {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Button {
                            runDiscovery(forcedTool: activeTool)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(!session.state.isConnected)
                        .accessibilityLabel("Refresh Discovery")
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                recentCommandIDs = TUIRecentCommands.load(for: activeTool)
                runDiscovery(forcedTool: nil)
            }
            .onDisappear {
                discoveryTask?.cancel()
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var toolPickerSection: some View {
        Section {
            Picker("TUI", selection: $selectedTool) {
                ForEach(TUIToolKind.selectableCases) { tool in
                    Text(tool.shortTitle).tag(tool)
                }
            }
            .pickerStyle(.segmented)
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            .listRowBackground(Color.clear)
            .onChange(of: selectedTool) { _, newTool in
                recentCommandIDs = TUIRecentCommands.load(for: newTool)
                if suppressNextToolChange {
                    suppressNextToolChange = false
                    return
                }
                discovery = TUIDiscoveryResult(
                    detectedTool: newTool,
                    paneCommand: discovery.paneCommand,
                    panePath: discovery.panePath,
                    currentState: TUICurrentState(),
                    models: TUICommandCatalog.fallbackModels(for: newTool),
                    effortOptions: [],
                    discoveredCommands: [],
                    discoveredSkills: [],
                    sourceSummary: nil
                )
                runDiscovery(forcedTool: newTool)
            }
        } footer: {
            if let summary = statusFooterText {
                Text(summary)
                    .font(.caption2)
            }
        }
    }

    private var statusFooterText: String? {
        var parts: [String] = []
        if discovery.detectedTool != .unknown {
            parts.append("Detected: \(discovery.detectedTool.title)")
        }
        if let source = discovery.sourceSummary, !source.isEmpty {
            parts.append(source)
        }
        if let panePath = discovery.panePath, !panePath.isEmpty {
            let short = (panePath as NSString).abbreviatingWithTildeInPath
            parts.append(short)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var modelAndEffortSection: some View {
        Section {
            if !discovery.models.isEmpty {
                ForEach(inlineModels) { model in
                    Button {
                        applyModel(model, effort: nil)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.displayName)
                                    .foregroundStyle(.primary)
                                if let desc = model.description, !desc.isEmpty {
                                    Text(desc)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if isCurrentModel(model) {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }

                NavigationLink {
                    TUIModelPickerView(
                        tool: activeTool,
                        models: discovery.models,
                        currentModelID: activeModel?.id ?? discovery.currentState.model,
                        currentEffort: discovery.currentState.effort,
                        onApply: { model, effort in
                            applyModel(model, effort: effort)
                        },
                        onOpenTUIPicker: {
                            sendAndDismiss("/model", immediately: true)
                        }
                    )
                } label: {
                    LabeledContent("All Models", value: "\(discovery.models.count)")
                }
            } else {
                Button {
                    sendAndDismiss("/model", immediately: true)
                } label: {
                    LabeledContent("Model") {
                        Text(currentModelLabel)
                            .lineLimit(1)
                    }
                }
                .tint(.primary)
            }

            if !activeEfforts.isEmpty {
                Picker("Effort", selection: effortSelection) {
                    ForEach(activeEfforts) { effort in
                        Text(effort.name).tag(Optional(effort.id.lowercased()))
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            }
        } header: {
            Text("Model · \(currentModelLabel)")
        } footer: {
            if let modeSummary {
                Text(modeSummary)
            }
        }
    }

    private var inlineModels: [TUIModelOption] {
        var list = Array(discovery.models.filter { $0.section == .main }.prefix(6))
        if let current = discovery.models.first(where: isCurrentModel), !list.contains(current) {
            list.insert(current, at: 0)
        }
        return list
    }

    private var effortSelection: Binding<String?> {
        Binding(
            get: { discovery.currentState.effort?.lowercased() },
            set: { newValue in
                guard let newValue, let effort = activeEfforts.first(where: { $0.id.lowercased() == newValue }) else { return }
                applyEffortOnly(effort)
            }
        )
    }

    private var modeSummary: String? {
        let parts = [discovery.currentState.mode, discovery.currentState.approvalPolicy, discovery.currentState.sandboxMode]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var currentModelLabel: String {
        if let activeModel {
            return activeModel.displayName
        }
        if let raw = discovery.currentState.model, !raw.isEmpty {
            return raw
        }
        return "Tap to choose model"
    }

    private var recentCommands: [TUISlashCommand] {
        let all = builtInCommands + discovery.discoveredCommands + discovery.discoveredSkills
        return recentCommandIDs.compactMap { command in
            all.first { $0.command == command }
        }
    }

    private func useCommand(_ item: TUISlashCommand, immediately: Bool) {
        TUIRecentCommands.record(item.command, for: activeTool)
        sendAndDismiss(item.command, immediately: immediately)
    }

    private func commandRow(_ item: TUISlashCommand) -> some View {
        Button {
            useCommand(item, immediately: item.sendsImmediately)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: item.systemImage)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.command)
                        .font(.body.monospaced())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(item.description.isEmpty ? item.title : item.description)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                useCommand(item, immediately: false)
            } label: {
                Label("Insert", systemImage: "text.insert")
            }
            .tint(.accentColor)
        }
        .contextMenu {
            Button {
                useCommand(item, immediately: true)
            } label: {
                Label("Run \(item.command)", systemImage: "play")
            }
            Button {
                useCommand(item, immediately: false)
            } label: {
                Label("Insert Without Sending", systemImage: "text.insert")
            }
            Button {
                UIPasteboard.general.string = item.command
                session.notifyClipboardCopied(item.command)
            } label: {
                Label("Copy Command", systemImage: "doc.on.doc")
            }
        }
    }

    private func modelRowLabel(model: TUIModelOption, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(model.id)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.tint)
            }
        }
    }

    private func isCurrentModel(_ model: TUIModelOption) -> Bool {
        guard let current = discovery.currentState.model?.lowercased() else { return false }
        return model.id.lowercased() == current || model.displayName.lowercased() == current
    }

    private func matchesQuery(_ item: TUISlashCommand) -> Bool {
        item.command.lowercased().contains(query)
            || item.title.lowercased().contains(query)
            || item.description.lowercased().contains(query)
    }

    private func runDiscovery(forcedTool: TUIToolKind?) {
        discoveryTask?.cancel()
        isDiscovering = true
        discoveryTask = Task {
            let result = await TUIDiscoveryService.discover(for: session, forcedTool: forcedTool)
            guard !Task.isCancelled else { return }
            discovery = result
            session.lastTUIDiscovery = result
            if forcedTool == nil, result.detectedTool != .unknown, result.detectedTool != selectedTool {
                suppressNextToolChange = true
                selectedTool = result.detectedTool
            }
            isDiscovering = false
        }
    }

    private func applyModel(_ model: TUIModelOption, effort: TUIEffortOption?) {
        var updated = discovery
        updated.currentState.model = model.id
        if let effort {
            updated.currentState.effort = effort.id
        }
        discovery = updated
        session.lastTUIDiscovery = updated

        switch activeTool {
        case .claude:
            session.sendCommand("/model \(model.id)")
            if let effort {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    session.sendCommand("/effort \(effort.id)")
                }
                session.notifyToast("\(model.displayName) · \(effort.name)")
            } else {
                session.notifyToast("Model: \(model.displayName)")
            }
        case .codex:
            if let effort {
                session.sendCommand("/model \(model.id) \(effort.id)")
                session.notifyToast("\(model.displayName) · \(effort.name)")
            } else {
                session.sendCommand("/model \(model.id)")
                session.notifyToast("Model: \(model.displayName)")
            }
        case .agy, .opencode, .unknown:
            session.sendCommand(activeTool == .opencode ? "/models" : "/model \(model.id)")
            session.notifyToast("Model: \(model.displayName)")
        }
        dismiss()
    }

    private func applyEffortOnly(_ effort: TUIEffortOption) {
        var updated = discovery
        updated.currentState.effort = effort.id
        discovery = updated
        session.lastTUIDiscovery = updated

        switch activeTool {
        case .claude:
            session.sendCommand("/effort \(effort.id)")
            session.notifyToast("Effort: \(effort.name)")
            dismiss()
        case .codex:
            if let currentModel = activeModel?.id ?? discovery.currentState.model, !currentModel.isEmpty {
                session.sendCommand("/model \(currentModel) \(effort.id)")
                session.notifyToast("Effort: \(effort.name)")
            } else {
                session.sendCommand("/model")
                session.notifyToast("Opened /model picker")
            }
            dismiss()
        case .agy, .opencode, .unknown:
            session.sendCommand(activeTool == .opencode ? "/models" : "/model")
            dismiss()
        }
    }

    private func sendAndDismiss(_ command: String, immediately: Bool) {
        if immediately {
            session.sendCommand(command)
        } else {
            session.sendText(command + " ")
        }
        dismiss()
    }
}

private struct TUIModelPickerView: View {
    let tool: TUIToolKind
    let models: [TUIModelOption]
    let currentModelID: String?
    let currentEffort: String?
    let onApply: (TUIModelOption, TUIEffortOption?) -> Void
    let onOpenTUIPicker: () -> Void

    @State private var selectedModelID: String
    @State private var selectedEffortID: String?
    @State private var searchText: String = ""
    @State private var showOverflowModels: Bool = false

    init(
        tool: TUIToolKind,
        models: [TUIModelOption],
        currentModelID: String?,
        currentEffort: String?,
        onApply: @escaping (TUIModelOption, TUIEffortOption?) -> Void,
        onOpenTUIPicker: @escaping () -> Void
    ) {
        self.tool = tool
        self.models = models
        self.currentModelID = currentModelID
        self.currentEffort = currentEffort
        self.onApply = onApply
        self.onOpenTUIPicker = onOpenTUIPicker

        let matched = models.first {
            guard let currentModelID else { return false }
            return $0.id.caseInsensitiveCompare(currentModelID) == .orderedSame
                || $0.displayName.caseInsensitiveCompare(currentModelID) == .orderedSame
        } ?? models.first
        _selectedModelID = State(initialValue: matched?.id ?? "")
        _selectedEffortID = State(initialValue: currentEffort ?? matched?.defaultEffort)
    }

    private var selectedModel: TUIModelOption? {
        models.first { $0.id == selectedModelID }
    }

    private var availableEfforts: [TUIEffortOption] {
        if let model = selectedModel, !model.effortOptions.isEmpty {
            return model.effortOptions
        }
        switch tool {
        case .claude: return TUIEffortOption.defaultClaudeEfforts
        case .codex: return TUIEffortOption.defaultCodexEfforts
        case .agy, .opencode, .unknown: return []
        }
    }

    private var query: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var mainModels: [TUIModelOption] {
        filterModels(models.filter { $0.section == .main })
    }

    private var overflowModels: [TUIModelOption] {
        filterModels(models.filter { $0.section == .overflow })
    }

    private var gatewayModels: [TUIModelOption] {
        filterModels(models.filter { $0.section == .gateway })
    }

    var body: some View {
        List {
            Section {
                Button {
                    onOpenTUIPicker()
                } label: {
                    Label("Open /model Picker in TUI", systemImage: "terminal")
                        .font(.subheadline.weight(.medium))
                }
            }

            if !availableEfforts.isEmpty {
                Section("Reasoning Effort") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(availableEfforts) { effort in
                                let isSelected = selectedEffortID?.lowercased() == effort.id.lowercased()
                                Button {
                                    selectedEffortID = effort.id
                                } label: {
                                    Text(effort.name)
                                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(
                                            isSelected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12),
                                            in: .capsule
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))

                    if let effort = availableEfforts.first(where: { $0.id.lowercased() == selectedEffortID?.lowercased() }),
                       let detail = effort.description ?? effort.badge {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !mainModels.isEmpty {
                Section("Models") {
                    ForEach(mainModels) { model in
                        selectableModelRow(model)
                    }
                }
            }

            if !overflowModels.isEmpty {
                if query.isEmpty && !showOverflowModels {
                    Section {
                        Button {
                            withAnimation(.snappy(duration: 0.22)) {
                                showOverflowModels = true
                            }
                        } label: {
                            HStack {
                                Text("More Models")
                                Spacer()
                                Text("\(overflowModels.count)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    Section("More Models") {
                        ForEach(overflowModels) { model in
                            selectableModelRow(model)
                        }
                    }
                }
            }

            if !gatewayModels.isEmpty {
                Section("Gateway Models") {
                    ForEach(gatewayModels) { model in
                        selectableModelRow(model)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $searchText, prompt: "Filter models")
        .navigationTitle("Choose Model")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") {
                    guard let model = selectedModel else { return }
                    let effort = availableEfforts.first { $0.id.lowercased() == selectedEffortID?.lowercased() }
                    onApply(model, effort)
                }
                .disabled(selectedModel == nil)
            }
        }
    }

    private func selectableModelRow(_ model: TUIModelOption) -> some View {
        let isSelected = model.id == selectedModelID
        return Button {
            selectedModelID = model.id
            if !model.effortOptions.isEmpty {
                if let current = selectedEffortID,
                   model.effortOptions.contains(where: { $0.id.lowercased() == current.lowercased() }) {
                    // Keep user's chosen effort if supported by this model
                } else {
                    selectedEffortID = model.defaultEffort ?? model.effortOptions.first?.id
                }
            }
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(model.id)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                    if let desc = model.description, !desc.isEmpty {
                        Text(desc)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.tint)
                        .padding(.top, 2)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func filterModels(_ list: [TUIModelOption]) -> [TUIModelOption] {
        guard !query.isEmpty else { return list }
        return list.filter {
            $0.displayName.lowercased().contains(query)
                || $0.id.lowercased().contains(query)
                || ($0.description?.lowercased().contains(query) ?? false)
        }
    }
}

enum TUIRecentCommands {
    private static let limit = 5

    private static func key(for tool: TUIToolKind) -> String {
        "tuiRecentCommands.\(tool.rawValue)"
    }

    static func load(for tool: TUIToolKind) -> [String] {
        UserDefaults.standard.stringArray(forKey: key(for: tool)) ?? []
    }

    static func record(_ command: String, for tool: TUIToolKind) {
        var list = load(for: tool).filter { $0 != command }
        list.insert(command, at: 0)
        UserDefaults.standard.set(Array(list.prefix(limit)), forKey: key(for: tool))
    }
}
