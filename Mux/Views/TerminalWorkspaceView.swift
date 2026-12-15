import SwiftUI
import UIKit

struct TerminalWorkspaceView: View {
    @Bindable var sessionManager: SessionManager
    @Bindable var store: DeviceStore

    @State private var ctrlActive = false
    @State private var optActive = false
    @State private var selectionMode = false
    @State private var showTmuxSheet = false
    @State private var showCommandsSheet = false
    @State private var showingCommandPills = false
    @State private var showLinksSheet = false
    @State private var showComposerSheet = false
    @State private var showImageUploadSheet = false
    @State private var showSearchBar = false
    @State private var searchQuery = ""
    @State private var searchSummary: (index: Int, total: Int) = (0, 0)
    @State private var activeBrowserURL: URL?
    @State private var showChrome = true
    @State private var hostKeyCoordinator = HostKeyPromptCoordinator.shared
    @State private var newAccountToolRequest: CLIToolKind?
    @State private var lastDiscoveryRefresh = Date.distantPast
    @State private var measuredChromeHeight: CGFloat = 0
    @State private var searchSummaryTask: Task<Void, Never>?
    @FocusState private var isSearchFocused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var theme: TerminalTheme { store.theme(for: colorScheme) }

    var body: some View {
        ZStack(alignment: .top) {
            Color(theme.backgroundColor)
                .ignoresSafeArea()

            if let session = sessionManager.activeSession {
                let hostTabs = sessionManager.tabs(for: session.device.id)
                let showTabStrip = showChrome && hostTabs.count > 1

                GeometryReader { proxy in
                    let topClearanceBase = showChrome ? 60.0 : 12.0
                    let tabStripExtra = showTabStrip ? 44.0 : 0.0
                    let searchExtra = showSearchBar ? 54.0 : 0.0
                    let fallbackHeight = proxy.safeAreaInsets.top + topClearanceBase + tabStripExtra + searchExtra
                    let chromeHeight = measuredChromeHeight > 1 ? (proxy.safeAreaInsets.top + measuredChromeHeight + 8) : fallbackHeight

                    SwiftTermContainerView(
                        session: session,
                        theme: theme,
                        fontSize: store.fontSize,
                        useMetalRenderer: store.useMetalRenderer,
                        topInset: chromeHeight,
                        leadingSafeInset: proxy.safeAreaInsets.leading,
                        trailingSafeInset: proxy.safeAreaInsets.trailing,
                        ctrlActive: $ctrlActive,
                        optActive: $optActive,
                        onFontSizeChange: { newSize in
                            store.fontSize = newSize
                        },
                        onOpenURL: { url in
                            activeBrowserURL = url
                        },
                        onShortcut: { action in
                            handleShortcut(action, session: session)
                        }
                    )
                    .id(session.id)
                    .ignoresSafeArea(.container, edges: [.top, .horizontal])
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(.ultraThinMaterial)
                            .overlay(Color(theme.backgroundColor).opacity(0.22))
                            .mask {
                                LinearGradient(
                                    stops: [
                                        .init(color: .black, location: 0),
                                        .init(color: .black, location: 0.72),
                                        .init(color: .clear, location: 1)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            }
                            .frame(height: chromeHeight + 24)
                            .ignoresSafeArea(.container, edges: .top)
                            .allowsHitTesting(false)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: chromeHeight)
                    }
                    .overlay(alignment: .top) {
                        VStack(spacing: 8) {
                            if showChrome {
                                topGlassBar(for: session)
                                if showTabStrip {
                                    hostTabStrip(tabs: hostTabs, activeSession: session)
                                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                                }
                            } else {
                                collapsedRevealPill
                            }
                            if showSearchBar {
                                searchOverlayBar(for: session)
                                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { geo in
                            geo.size.height
                        } action: { newHeight in
                            measuredChromeHeight = newHeight
                        }
                        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: showTabStrip)
                    }
                    .overlay {
                        if showingCommandPills {
                            Color.clear
                                .contentShape(.rect)
                                .ignoresSafeArea()
                                .onTapGesture {
                                    withAnimation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.1)) {
                                        showingCommandPills = false
                                    }
                                }
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        if showingCommandPills {
                            TerminalCommandPills(
                                isPresented: $showingCommandPills,
                                hapticsEnabled: store.hapticsEnabled,
                                commands: menuCommands(for: session),
                                optionsFor: { item in
                                    commandOptions(for: item, session: session)
                                },
                                onRunCommand: { item in
                                    TUIRecentCommands.record(item.command, for: commandTool(for: session))
                                    if item.sendsImmediately {
                                        session.sendCommand(item.command)
                                    } else {
                                        session.sendText(item.command + " ")
                                    }
                                },
                                onSelectOption: { option in
                                    applyCommandOption(option, session: session)
                                },
                                onOpenCommands: {
                                    showCommandsSheet = true
                                }
                            )
                            .padding(.leading, 12)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12)))
                        }
                    }
                    .overlay(alignment: .bottom) {
                        VStack(spacing: 6) {
                            if let toast = session.clipboardToast {
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.on.clipboard.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.green)
                                    Text(toast)
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .glassEffect(.regular, in: .capsule)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                            }

                            if let banner = session.latestLinkBanner {
                                HStack(spacing: 8) {
                                    Button {
                                        session.dismissLinkBanner()
                                        activeBrowserURL = banner.url
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: "safari")
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.tint)
                                            Text("Open \(banner.hostLabel)")
                                                .font(.subheadline.weight(.semibold))
                                                .lineLimit(1)
                                        }
                                        .padding(.leading, 14)
                                        .padding(.trailing, 8)
                                        .frame(height: 38)
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        UIPasteboard.general.string = banner.url.absoluteString
                                        session.notifyClipboardCopied(banner.url.absoluteString)
                                        session.dismissLinkBanner()
                                    } label: {
                                        Image(systemName: "doc.on.doc")
                                            .font(.caption.weight(.semibold))
                                            .frame(width: 32, height: 32)
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        session.dismissLinkBanner()
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 30, height: 32)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.trailing, 4)
                                }
                                .glassEffect(.regular.interactive(), in: .capsule)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                            }

                            if selectionMode && !session.hasActiveTextSelection {
                                TerminalSelectionActionBar(
                                    hasSelection: false,
                                    hapticsEnabled: store.hapticsEnabled,
                                    onCopy: {
                                        if let copied = session.terminalView.copyCurrentSelection() {
                                            session.notifyClipboardCopied(copied)
                                        }
                                        selectionMode = false
                                        session.terminalView.isSelectionMode = false
                                    },
                                    onSelectAll: {
                                        session.terminalView.selectAllText()
                                    },
                                    onDone: {
                                        selectionMode = false
                                        session.terminalView.isSelectionMode = false
                                        session.terminalView.clearTextSelection()
                                    }
                                )
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                            } else if !session.hasActiveTextSelection,
                                      let completion = session.cliCompletionContext,
                                      !completion.suggestions.isEmpty {
                                CLISuggestionBar(
                                    context: completion,
                                    hapticsEnabled: store.hapticsEnabled,
                                    onSelect: { item in
                                        session.applyCLISuggestion(item)
                                    },
                                    onDismiss: {
                                        session.dismissCLICompletions()
                                    }
                                )
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                        }
                        .padding(.bottom, 6)
                        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: session.clipboardToast)
                        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: session.latestLinkBanner?.id)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: session.cliCompletionContext)
                        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: session.hasActiveTextSelection)
                        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: selectionMode)
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    TerminalAccessoryBar(
                        ctrlActive: $ctrlActive,
                        optActive: $optActive,
                        showingCommands: $showingCommandPills,
                        selectionMode: $selectionMode,
                        hapticsEnabled: store.hapticsEnabled,
                        isUploadingImage: session.isUploadingImage,
                        onSendBytes: { bytes in
                            session.prefersKeyboardHidden = false
                            sendWithModifiers(bytes, to: session)
                        },
                        onPaste: {
                            session.pasteFromClipboard()
                        },
                        onCommandsMenuOpen: {
                            refreshDiscoveryIfStale(session)
                        },
                        onOpenComposer: {
                            showComposerSheet = true
                        },
                        onOpenImageUpload: {
                            showImageUploadSheet = true
                        },
                        onDismissKeyboard: {
                            session.prefersKeyboardHidden = true
                            session.terminalView.flushMarkedTextIfNeeded()
                            _ = session.terminalView.resignFirstResponder()
                            session.terminalView.window?.endEditing(true)
                            UIApplication.shared.sendAction(
                                #selector(UIResponder.resignFirstResponder),
                                to: nil,
                                from: nil,
                                for: nil
                            )
                        }
                    )
                }
                .onChange(of: selectionMode) { _, newValue in
                    session.terminalView.isSelectionMode = newValue
                }
                .onChange(of: session.hasActiveTextSelection) { wasActive, isActive in
                    if wasActive && !isActive && selectionMode {
                        selectionMode = false
                    }
                }
                .onChange(of: session.id) { oldID, _ in
                    ctrlActive = false
                    optActive = false
                    selectionMode = false
                    showingCommandPills = false
                    sessionManager.sessions.first { $0.id == oldID }?.clearBufferSearch()
                    if showSearchBar {
                        showSearchBar = false
                        searchQuery = ""
                        searchSummary = (0, 0)
                        searchSummaryTask?.cancel()
                    }
                }
                .task(id: "\(session.id)-\(session.state.isConnected)") {
                    await session.refreshTmuxSessions()
                    guard session.state.isConnected, session.lastTUIDiscovery == nil else { return }
                    session.lastTUIDiscovery = await TUIDiscoveryService.discover(for: session, forcedTool: nil)
                }
                .sheet(isPresented: $showTmuxSheet) {
                    TmuxControlSheet(session: session, store: store)
                        .scrollEdgeEffectStyle(.soft, for: .all)
                }
                .sheet(isPresented: $showCommandsSheet) {
                    TUICommandsSheet(session: session)
                }
                .sheet(isPresented: $showComposerSheet) {
                    PromptComposerSheet(session: session)
                        .scrollEdgeEffectStyle(.soft, for: .all)
                }
                .sheet(isPresented: $showImageUploadSheet) {
                    ImageUploadSheet(session: session)
                        .scrollEdgeEffectStyle(.soft, for: .all)
                }
                .sheet(isPresented: $showLinksSheet) {
                    LinksSheetView(links: session.detectedLinks) { url in
                        activeBrowserURL = url
                    }
                    .scrollEdgeEffectStyle(.soft, for: .all)
                }
                .sheet(item: $activeBrowserURL) { url in
                    SafariSheetView(url: url)
                        .ignoresSafeArea()
                }
                .sheet(item: $newAccountToolRequest) { tool in
                    CLIAccountEditorSheet(
                        store: store,
                        existingProfile: nil,
                        initialTool: tool
                    ) { saved in
                        sessionManager.openTab(
                            for: session.device,
                            preset: .cliProfile(saved),
                            store: store
                        )
                    }
                }
                .onChange(of: store.useMetalRenderer) { _, newValue in
                    session.terminalView.useMetalPreferred = newValue
                }
                .onChange(of: store.visualBellEnabled) { _, newValue in
                    session.visualBellEnabled = newValue
                    session.terminalView.bellStyle = newValue ? .soundAndVisual : .sound
                }
            } else {
                ContentUnavailableView(
                    "No Active Session",
                    systemImage: "terminal",
                    description: Text("Select a device to start an SSH session.")
                )
            }
        }
        .preferredColorScheme(store.appearance.colorScheme)
        .alert(
            hostKeyCoordinator.pendingChallenge?.isMismatch == true
                ? "Host Key Changed!"
                : "Verify SSH Host Key",
            isPresented: Binding(
                get: { sessionManager.isPresentingTerminal && hostKeyCoordinator.pendingChallenge != nil },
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

    private func topGlassBar(for session: TerminalSession) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    sessionManager.isPresentingTerminal = false
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Back to Devices")

                Menu {
                    Section("Open Sessions") {
                        ForEach(orderedSessions(for: session)) { openSession in
                            Button {
                                sessionManager.focus(openSession)
                            } label: {
                                Label(
                                    "\(openSession.device.name) · \(openSession.tabTitle)",
                                    systemImage: openSession.id == session.id ? "checkmark.circle.fill" : openSession.device.icon
                                )
                            }
                        }
                    }

                    Divider()

                    Section("New Tab on \(session.device.name)") {
                        newTabMenuButtons(for: session.device)
                    }

                    Divider()

                    Button(role: .destructive) {
                        sessionManager.close(session)
                    } label: {
                        Label("Close Tab", systemImage: "xmark.circle")
                    }
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusColor(for: session.state))
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(session.device.name)
                                .font(.system(size: 15, weight: .semibold))
                                .lineLimit(1)
                            Text(session.terminalTitle != session.device.name ? session.terminalTitle : session.device.addressSummary)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if sessionManager.sessions.count > 1 {
                            Text("\(sessionManager.sessions.count)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.primary.opacity(0.14), in: .capsule)
                        }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)

                Spacer(minLength: 4)

                if case .disconnected = session.state {
                    Button {
                        session.reconnect()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(.accentColor.opacity(0.25)).interactive(), in: .circle)
                    .accessibilityLabel("Reconnect")
                }

                Menu {
                    newTabMenuButtons(for: session.device)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("New Tab")

                Menu {
                    paneMenuContent(for: session)
                } label: {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Panes")

                Menu {
                    Button {
                        showCommandsSheet = true
                    } label: {
                        Label("TUI Commands", systemImage: "command")
                    }

                    Button {
                        showComposerSheet = true
                    } label: {
                        Label("Compose Prompt", systemImage: "square.and.pencil")
                    }

                    Button {
                        showImageUploadSheet = true
                    } label: {
                        Label("Upload Image", systemImage: "photo.badge.plus")
                    }

                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                            showSearchBar.toggle()
                            if showSearchBar {
                                isSearchFocused = true
                            } else {
                                clearBufferSearch(session: session)
                            }
                        }
                    } label: {
                        Label("Find in Buffer", systemImage: "magnifyingglass")
                    }

                    Button {
                        showLinksSheet = true
                    } label: {
                        Label(
                            session.detectedLinks.isEmpty ? "Links" : "Links (\(session.detectedLinks.count))",
                            systemImage: "link"
                        )
                    }

                    Divider()

                    Section("Font Size (\(Int(store.fontSize)) pt)") {
                        Button {
                            store.fontSize = min(store.fontSize + 1, 24)
                        } label: {
                            Label("Larger Text", systemImage: "textformat.size.larger")
                        }
                        Button {
                            store.fontSize = max(store.fontSize - 1, 9)
                        } label: {
                            Label("Smaller Text", systemImage: "textformat.size.smaller")
                        }
                    }

                    Section(colorScheme == .light ? "Light Mode Theme" : "Dark Mode Theme") {
                        ForEach(colorScheme == .light ? TerminalTheme.lightThemes : TerminalTheme.darkThemes) { option in
                            Button {
                                store.setTheme(option)
                            } label: {
                                Label(
                                    option.name,
                                    systemImage: theme == option ? "checkmark" : "circle"
                                )
                            }
                        }
                    }

                    Divider()

                    Button {
                        session.terminalView.clearScrollback()
                        session.notifyToast("Cleared scrollback")
                    } label: {
                        Label("Clear Scrollback", systemImage: "eraser")
                    }

                    Button {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                            showChrome = false
                        }
                    } label: {
                        Label("Hide Top Bar", systemImage: "arrow.up.to.line")
                    }

                    Button {
                        session.reconnect()
                    } label: {
                        Label("Reconnect", systemImage: "arrow.clockwise")
                    }

                    Button(role: .destructive) {
                        sessionManager.close(session)
                    } label: {
                        Label("Disconnect & Close", systemImage: "xmark.circle")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Terminal Options")
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
        }
    }

    private func searchOverlayBar(for session: TerminalSession) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField("Find in terminal…", text: $searchQuery)
                .focused($isSearchFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.subheadline)
                .onSubmit {
                    runSearch(forward: false, session: session)
                }
                .onChange(of: searchQuery) { _, newValue in
                    searchSummaryTask?.cancel()
                    if newValue.isEmpty {
                        session.clearBufferSearch()
                        searchSummary = (0, 0)
                    } else {
                        _ = session.findPreviousInBuffer(newValue)
                        searchSummaryTask = Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(120))
                            guard !Task.isCancelled else { return }
                            searchSummary = session.searchMatchSummaryInBuffer(newValue)
                        }
                    }
                }

            if !searchQuery.isEmpty {
                Text(searchSummary.total > 0 ? "\(searchSummary.index)/\(searchSummary.total)" : "0/0")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Button {
                runSearch(forward: false, session: session)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .disabled(searchQuery.isEmpty)

            Button {
                runSearch(forward: true, session: session)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .disabled(searchQuery.isEmpty)

            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                    showSearchBar = false
                    clearBufferSearch(session: session)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.horizontal, 14)
    }

    private func runSearch(forward: Bool, session: TerminalSession) {
        guard !searchQuery.isEmpty else { return }
        if forward {
            _ = session.findNextInBuffer(searchQuery)
        } else {
            _ = session.findPreviousInBuffer(searchQuery)
        }
        searchSummary = session.searchMatchSummaryInBuffer(searchQuery)
    }

    private func clearBufferSearch(session: TerminalSession) {
        searchQuery = ""
        searchSummary = (0, 0)
        session.clearBufferSearch()
        _ = session.terminalView.becomeFirstResponder()
    }

    @ViewBuilder
    private func newTabMenuButtons(for device: Device) -> some View {
        cliToolSubmenu(for: device, tool: .agy, defaultPreset: .agy)
        cliToolSubmenu(for: device, tool: .claude, defaultPreset: .claude)
        cliToolSubmenu(for: device, tool: .codex, defaultPreset: .codex)
        cliToolSubmenu(for: device, tool: .opencode, defaultPreset: .opencode)

        let customProfiles = store.cliProfiles.filter { $0.tool == .custom }
        if !customProfiles.isEmpty {
            Menu {
                ForEach(customProfiles) { profile in
                    Button {
                        sessionManager.openTab(for: device, preset: .cliProfile(profile), store: store)
                    } label: {
                        Label(profile.displayTitle, systemImage: profile.tool.systemImage)
                    }
                }
                Divider()
                Button {
                    newAccountToolRequest = .custom
                } label: {
                    Label("New Custom Account…", systemImage: "person.crop.circle.badge.plus")
                }
            } label: {
                Label("Custom CLIs", systemImage: CLIToolKind.custom.systemImage)
            }
        } else {
            Button {
                newAccountToolRequest = .custom
            } label: {
                Label("New Custom CLI Account…", systemImage: "person.crop.circle.badge.plus")
            }
        }

        Divider()
        Button {
            sessionManager.openTab(for: device, preset: .tmuxAttachOrNew, store: store)
        } label: {
            Label("tmux", systemImage: LaunchPreset.tmuxAttachOrNew.systemImage)
        }
        Button {
            sessionManager.openTab(for: device, preset: .shell, store: store)
        } label: {
            Label("Shell", systemImage: LaunchPreset.shell.systemImage)
        }
    }

    private func cliToolSubmenu(
        for device: Device,
        tool: CLIToolKind,
        defaultPreset: LaunchPreset
    ) -> some View {
        let profiles = store.cliProfiles.filter { $0.tool == tool }
        return Menu {
            Button {
                sessionManager.openTab(for: device, preset: defaultPreset, store: store)
            } label: {
                Label("Default \(tool.shortTitle)", systemImage: tool.systemImage)
            }

            if !profiles.isEmpty {
                Divider()
                ForEach(profiles) { profile in
                    Button {
                        sessionManager.openTab(for: device, preset: .cliProfile(profile), store: store)
                    } label: {
                        Label(profile.name, systemImage: "person.crop.circle")
                    }
                }
            }

            Divider()
            Button {
                newAccountToolRequest = tool
            } label: {
                Label("New \(tool.shortTitle) Account…", systemImage: "person.crop.circle.badge.plus")
            }
        } label: {
            Label(tool.title, systemImage: tool.systemImage)
        }
    }

    private func hostTabStrip(tabs: [TerminalSession], activeSession: TerminalSession) -> some View {
        ScrollViewReader { scrollProxy in
            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                            let isActive = tab.id == activeSession.id
                            let duplicateCount = tabs.filter { $0.tabTitle == tab.tabTitle }.count
                            let sameTitleIndex = tabs.prefix(index + 1).filter { $0.tabTitle == tab.tabTitle }.count
                            let displayTitle = duplicateCount > 1 ? "\(tab.tabTitle) \(sameTitleIndex)" : tab.tabTitle

                            HStack(spacing: 6) {
                                Button {
                                    sessionManager.focus(tab)
                                } label: {
                                    HStack(spacing: 6) {
                                        Circle()
                                            .fill(statusColor(for: tab.state))
                                            .frame(width: 6, height: 6)
                                        Image(systemName: tab.activePreset.systemImage)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                                        Text(displayTitle)
                                            .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                                            .foregroundStyle(isActive ? Color.primary : Color.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                            .frame(maxWidth: 150, alignment: .leading)
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                    .padding(.leading, 12)
                                    .padding(.trailing, isActive ? 4 : 12)
                                    .frame(height: 34)
                                }
                                .buttonStyle(.plain)

                                if isActive, tab.currentWindowPanes.count > 1 {
                                    Menu {
                                        paneMenuContent(for: tab)
                                    } label: {
                                        HStack(spacing: 3) {
                                            Image(systemName: "rectangle.split.2x1")
                                                .font(.system(size: 10, weight: .semibold))
                                            Text("\(tab.currentWindowPanes.count)")
                                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                        }
                                        .padding(.horizontal, 7)
                                        .frame(height: 22)
                                        .background(.primary.opacity(0.12), in: .capsule)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("\(tab.currentWindowPanes.count) Panes")
                                }

                                if isActive {
                                    Button {
                                        sessionManager.close(tab)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 24, height: 34)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.trailing, 4)
                                    .accessibilityLabel("Close \(displayTitle) Tab")
                                }
                            }
                            .glassEffect(
                                isActive ? .regular.tint(.accentColor.opacity(0.24)).interactive() : .regular.interactive(),
                                in: .capsule
                            )
                            .id(tab.id)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
            .onAppear {
                scrollProxy.scrollTo(activeSession.id)
            }
            .onChange(of: activeSession.id) { _, newID in
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.25)) {
                    scrollProxy.scrollTo(newID)
                }
            }
        }
    }

    private func refreshDiscoveryIfStale(_ session: TerminalSession) {
        guard session.state.isConnected, Date().timeIntervalSince(lastDiscoveryRefresh) > 20 else { return }
        lastDiscoveryRefresh = Date()
        Task {
            session.lastTUIDiscovery = await TUIDiscoveryService.discover(for: session, forcedTool: nil)
        }
    }

    private func commandTool(for session: TerminalSession) -> TUIToolKind {
        if let detected = session.lastTUIDiscovery?.detectedTool, detected != .unknown {
            return detected
        }
        switch session.activePreset {
        case .codex: return .codex
        case .agy: return .agy
        case .opencode: return .opencode
        case .cliProfile(let profile):
            switch profile.tool {
            case .codex: return .codex
            case .agy: return .agy
            case .opencode: return .opencode
            default: return .claude
            }
        default: return .claude
        }
    }

    private func menuCommands(for session: TerminalSession) -> [TUISlashCommand] {
        let tool = commandTool(for: session)
        let discovered = session.lastTUIDiscovery.map { $0.discoveredCommands + $0.discoveredSkills } ?? []
        var seen = Set<String>()
        let all = (TUICommandCatalog.builtInCommands(for: tool) + discovered)
            .filter { seen.insert($0.command.lowercased()).inserted }
        let recent = TUIRecentCommands.load(for: tool).compactMap { command in
            all.first { $0.command == command }
        }
        let recentSet = Set(recent.map(\.command))
        let rest = all
            .filter { !recentSet.contains($0.command) }
            .sorted {
                $0.command.trimmingCharacters(in: CharacterSet(charactersIn: "/$")).localizedCaseInsensitiveCompare(
                    $1.command.trimmingCharacters(in: CharacterSet(charactersIn: "/$"))
                ) == .orderedAscending
            }
        return recent + rest
    }

    private func commandOptions(for item: TUISlashCommand, session: TerminalSession) -> [TUICommandOption] {
        let tool = commandTool(for: session)
        let discovery = session.lastTUIDiscovery
        let name = item.command.lowercased()
        let models = discovery?.models.isEmpty == false ? discovery!.models : TUICommandCatalog.fallbackModels(for: tool)
        let currentModelRaw = discovery?.currentState.model?.lowercased()
        let currentModel = discovery?.activeModelOption()
            ?? currentModelRaw.flatMap { raw in models.first { $0.id.lowercased() == raw || $0.displayName.lowercased() == raw } }

        switch name {
        case "/model":
            guard !models.isEmpty else { return [] }
            var ordered = models.filter { $0.section == .main }
            if let currentModel, !ordered.contains(currentModel) { ordered.insert(currentModel, at: 0) }
            ordered += models.filter { !ordered.contains($0) }
            return ordered.map { model in
                TUICommandOption(
                    id: model.id,
                    title: model.displayName,
                    subtitle: model.description,
                    isCurrent: model == currentModel,
                    commands: ["/model \(model.id)"],
                    toast: "Model: \(model.displayName)"
                )
            }
        case "/effort":
            let efforts = discovery?.effectiveEffortOptions(for: currentModel, tool: tool)
                ?? (tool == .codex ? TUIEffortOption.defaultCodexEfforts : TUIEffortOption.defaultClaudeEfforts)
            let currentEffort = discovery?.currentState.effort?.lowercased()
            return efforts.map { effort in
                let command: String
                if tool == .codex, let modelID = currentModel?.id ?? discovery?.currentState.model {
                    command = "/model \(modelID) \(effort.id)"
                } else {
                    command = "/effort \(effort.id)"
                }
                return TUICommandOption(
                    id: effort.id,
                    title: effort.name,
                    subtitle: effort.description,
                    isCurrent: effort.id.lowercased() == currentEffort,
                    commands: [command],
                    toast: "Effort: \(effort.name)"
                )
            }
        default:
            return []
        }
    }

    private func applyCommandOption(_ option: TUICommandOption, session: TerminalSession) {
        Task { @MainActor in
            for (index, command) in option.commands.enumerated() {
                if index > 0 { try? await Task.sleep(for: .milliseconds(250)) }
                session.sendCommand(command)
            }
            if var updated = session.lastTUIDiscovery {
                if option.commands.first?.hasPrefix("/model ") == true, option.commands.first?.split(separator: " ").count == 2 {
                    updated.currentState.model = option.id
                } else {
                    updated.currentState.effort = option.id
                }
                session.lastTUIDiscovery = updated
            }
            session.notifyToast(option.toast)
        }
    }

    @ViewBuilder
    private func paneMenuContent(for session: TerminalSession) -> some View {
        let panes = session.currentWindowPanes
        if panes.count > 1 {
            Section("Panes") {
                ForEach(panes) { pane in
                    Button {
                        Task { await session.performPaneAction(.focus(pane)) }
                    } label: {
                        Label(
                            "\(pane.paneIndex + 1). \(pane.currentCommand)",
                            systemImage: pane.isActivePane ? "checkmark" : "rectangle"
                        )
                    }
                }
            }
        }

        Section {
            Button {
                Task { await session.performPaneAction(.splitRight) }
            } label: {
                Label("Split Right", systemImage: "rectangle.split.2x1")
            }
            Button {
                Task { await session.performPaneAction(.splitDown) }
            } label: {
                Label("Split Down", systemImage: "rectangle.split.1x2")
            }
            if panes.count > 1 {
                Button {
                    Task { await session.performPaneAction(.zoom) }
                } label: {
                    Label("Zoom Pane", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                if let active = panes.first(where: \.isActivePane) {
                    Button(role: .destructive) {
                        Task { await session.performPaneAction(.close(active)) }
                    } label: {
                        Label("Close Current Pane", systemImage: "xmark.rectangle")
                    }
                }
            }
        }
        .disabled(!session.state.isConnected)

        Section {
            Button {
                showTmuxSheet = true
            } label: {
                Label("tmux & Accounts…", systemImage: "terminal")
            }
        }
    }

    private var collapsedRevealPill: some View {
        HStack {
            Spacer()
            Button {
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                    showChrome = true
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 34)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            Spacer()
        }
        .padding(.top, 4)
    }

    private func handleShortcut(_ action: TerminalShortcutAction, session: TerminalSession) {
        switch action {
        case .find:
            withAnimation(.snappy(duration: 0.22)) {
                showSearchBar = true
                isSearchFocused = true
            }
        case .clearScrollback:
            session.terminalView.clearScrollback()
            session.notifyToast("Cleared scrollback")
        case .openComposer:
            showComposerSheet = true
        case .openCommands:
            showCommandsSheet = true
        case .uploadImage:
            showImageUploadSheet = true
        case .closeSession:
            sessionManager.close(session)
        case .switchSession(let idx):
            let ordered = orderedSessions(for: session)
            if ordered.indices.contains(idx) {
                sessionManager.focus(ordered[idx])
            }
        }
    }

    private func orderedSessions(for activeSession: TerminalSession) -> [TerminalSession] {
        let hostTabs = sessionManager.tabs(for: activeSession.device.id)
        let otherTabs = sessionManager.sessions.filter { $0.device.id != activeSession.device.id }
        return hostTabs + otherTabs
    }

    private func sendWithModifiers(_ bytes: [UInt8], to session: TerminalSession) {
        if ctrlActive, bytes.count == 1 {
            ctrlActive = false
            session.sendUserBytes([bytes[0] & 0x1F])
        } else if optActive, bytes.count == 1 {
            optActive = false
            session.sendUserBytes([0x1B, bytes[0]])
        } else {
            session.sendUserBytes(bytes)
        }
    }

    private func statusColor(for state: SessionState) -> Color {
        switch state {
        case .connected: .green
        case .connecting: .orange
        case .disconnected: .red
        case .idle: .secondary
        }
    }
}
