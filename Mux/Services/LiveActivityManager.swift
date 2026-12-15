@preconcurrency import ActivityKit
import Foundation
import os

private actor LiveActivityBox {
    private var activity: Activity<TerminalActivityAttributes>?

    func startOrUpdate(
        attributes: TerminalActivityAttributes,
        state: TerminalActivityAttributes.ContentState,
        staleDate: Date? = nil
    ) async throws {
        let content = ActivityContent(state: state, staleDate: staleDate)
        if let existing = activity {
            if existing.activityState == .active || existing.activityState == .stale {
                await existing.update(content)
                return
            }
            activity = nil
        }
        if let adopted = Activity<TerminalActivityAttributes>.activities.first(where: {
            $0.attributes.sessionID == attributes.sessionID &&
                ($0.activityState == .active || $0.activityState == .stale)
        }) {
            activity = adopted
            await adopted.update(content)
            return
        }
        activity = try Activity.request(
            attributes: attributes,
            content: content,
            pushType: nil
        )
    }

    func update(_ state: TerminalActivityAttributes.ContentState, staleDate: Date? = nil) async {
        await activity?.update(ActivityContent(state: state, staleDate: staleDate))
    }

    func end(_ state: TerminalActivityAttributes.ContentState) async {
        guard let current = activity else { return }
        activity = nil
        await current.end(
            ActivityContent(state: state, staleDate: nil),
            dismissalPolicy: .immediate
        )
    }

    static func cleanupOrphanedActivities(keeping sessionIDs: Set<String>) async {
        for existing in Activity<TerminalActivityAttributes>.activities {
            if !sessionIDs.contains(existing.attributes.sessionID) {
                let final = TerminalActivityAttributes.ContentState(
                    phase: .disconnected,
                    agentName: nil,
                    headline: "Session closed",
                    detail: existing.attributes.deviceName,
                    phaseStartedAt: Date()
                )
                await existing.end(ActivityContent(state: final, staleDate: nil), dismissalPolicy: .immediate)
            }
        }
    }
}

nonisolated struct RemoteForegroundProcess: Equatable, Sendable {
    let commandLine: String?
    let isShellIdle: Bool
    let agentName: String?
    let isAgentBusy: Bool
    let activeStepLine: String?

    static func parse(
        probeOutput: String,
        expectedAgentName: String? = nil,
        expectedAgentBinary: String? = nil
    ) -> RemoteForegroundProcess? {
        let sections = probeOutput.components(separatedBy: "===SCREEN===")
        let procSection = sections.first ?? ""
        let screenSection = sections.count > 1 ? sections[1] : ""

        let rawLines = procSection
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let header = rawLines.first, header.hasPrefix("PANE|") else {
            return nil
        }

        let headerParts = header.split(separator: "|", omittingEmptySubsequences: false)
        guard headerParts.count >= 3 else { return nil }
        let panePID = Int(headerParts[1]) ?? -1
        let paneCurrentCommand = String(headerParts[2]).trimmingCharacters(in: .whitespaces)

        struct ProcRow {
            let pid: Int
            let ppid: Int
            let stat: String
            let args: String
            let executableName: String
            var isForeground: Bool { stat.contains("+") }
        }

        var rows: [ProcRow] = []
        for line in rawLines.dropFirst() {
            let parts = line.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 4,
                  let pid = Int(parts[0]),
                  let ppid = Int(parts[1])
            else { continue }
            let stat = String(parts[2])
            let args = String(parts[3]).trimmingCharacters(in: .whitespaces)
            guard !args.isEmpty else { continue }
            let firstToken = String(args.split(maxSplits: 1, whereSeparator: \.isWhitespace).first ?? "")
            let exe = Self.executableBasename(firstToken)
            rows.append(ProcRow(pid: pid, ppid: ppid, stat: stat, args: args, executableName: exe))
        }

        let foregroundRows = rows.filter(\.isForeground)
        let candidates = foregroundRows.isEmpty ? rows : foregroundRows

        // Detect interactive agents across ALL foreground rows (including wrapper scripts like `sh .../codex`)
        // Exclude the pane wrapper shell (`zsh -c claude; exec ...`) unless it's not a shell.
        let nonPaneShellRows = candidates.filter { row in
            !(row.pid == panePID && Self.shellExecutables.contains(row.executableName))
        }

        if let agentMatch = nonPaneShellRows.compactMap({ row -> (ProcRow, String)? in
            guard let agent = Self.detectAgent(
                in: row.args,
                expectedAgentName: expectedAgentName,
                expectedAgentBinary: expectedAgentBinary
            ) else { return nil }
            return (row, agent)
        }).first {
            let (agentRow, agentName) = agentMatch
            let formattedAgentCmd = Self.formatAgentCommand(agentRow.args, agentName: agentName)
            let screenLines = screenSection
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let (busy, stepLine) = Self.analyzeAgentScreen(screenLines)
            return RemoteForegroundProcess(
                commandLine: formattedAgentCmd,
                isShellIdle: false,
                agentName: agentName,
                isAgentBusy: busy,
                activeStepLine: stepLine
            )
        }

        let nonShell = nonPaneShellRows.filter { !Self.shellExecutables.contains($0.executableName) }

        if nonShell.isEmpty {
            let paneBase = Self.executableBasename(paneCurrentCommand)
            if paneBase.isEmpty || Self.shellExecutables.contains(paneBase) {
                return RemoteForegroundProcess(
                    commandLine: nil,
                    isShellIdle: true,
                    agentName: nil,
                    isAgentBusy: false,
                    activeStepLine: nil
                )
            }
            if let agent = Self.detectAgent(
                in: paneCurrentCommand,
                expectedAgentName: expectedAgentName,
                expectedAgentBinary: expectedAgentBinary
            ) {
                let screenLines = screenSection
                    .components(separatedBy: .newlines)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let (busy, stepLine) = Self.analyzeAgentScreen(screenLines)
                return RemoteForegroundProcess(
                    commandLine: paneCurrentCommand,
                    isShellIdle: false,
                    agentName: agent,
                    isAgentBusy: busy,
                    activeStepLine: stepLine
                )
            }
            return RemoteForegroundProcess(
                commandLine: paneCurrentCommand,
                isShellIdle: false,
                agentName: nil,
                isAgentBusy: false,
                activeStepLine: nil
            )
        }

        // Prefer direct foreground children of the pane shell (the exact command the user launched)
        let directChildren = nonShell.filter { $0.ppid == panePID }
        let primaryRows = directChildren.isEmpty ? [nonShell.last!] : directChildren

        let formattedPrimary = primaryRows
            .map { Self.formatCommandLine($0.args) }
            .joined(separator: " | ")

        return RemoteForegroundProcess(
            commandLine: formattedPrimary,
            isShellIdle: false,
            agentName: nil,
            isAgentBusy: false,
            activeStepLine: nil
        )
    }

    private static let shellExecutables: Set<String> = [
        "sh", "bash", "zsh", "fish", "dash", "ash", "ksh", "tcsh", "csh", "nu", "elvish", "login"
    ]

    private static let brailleSpinners = CharacterSet(charactersIn: "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏")

    private static func executableBasename(_ token: String) -> String {
        let trimmed = token.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return (trimmed as NSString).lastPathComponent.lowercased()
    }

    private static func detectAgent(
        in commandLine: String,
        expectedAgentName: String? = nil,
        expectedAgentBinary: String? = nil
    ) -> String? {
        let lower = commandLine.lowercased()
        if lower.contains("/.local/share/claude/") || lower.contains("/claude-code/") {
            return "Claude"
        }
        if lower.contains("/.opencodex/") || lower.contains("/@openai/codex") || lower.contains("/opencodex/") {
            return "Codex"
        }
        if lower.contains("/.opencode/") || lower.contains("/opencode/") {
            return "OpenCode"
        }
        if lower.contains("/antigravity/") {
            return "Agy"
        }
        let expectedBinaryLower = expectedAgentBinary?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let tokens = commandLine.split(whereSeparator: \.isWhitespace).map(String.init)
        for token in tokens.prefix(4) {
            let base = executableBasename(token)
            if base == "claude" || base.hasPrefix("claude-") {
                return "Claude"
            }
            if base == "codex" || base.hasPrefix("codex-") {
                return "Codex"
            }
            if base == "agy" || base.hasPrefix("agy-") || base == "antigravity" || base.hasPrefix("antigravity-") {
                return "Agy"
            }
            if base == "opencode" || base.hasPrefix("opencode-") {
                return "OpenCode"
            }
            if let expectedBinaryLower, !expectedBinaryLower.isEmpty,
               (base == expectedBinaryLower || base.hasPrefix("\(expectedBinaryLower)-"))
            {
                return expectedAgentName ?? expectedBinaryLower
            }
        }
        return nil
    }

    private static func formatAgentCommand(_ raw: String, agentName: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("/.local/share/claude/versions/") {
            return "claude"
        }
        if lower.contains("/.opencodex/") || lower.contains("/@openai/codex") || lower.contains("/opencodex/") {
            return "codex"
        }
        if lower.contains("/.opencode/") || lower.contains("/opencode/") {
            return "opencode"
        }
        var parts = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !parts.isEmpty else { return agentName.lowercased() }
        let firstBase = executableBasename(parts[0])
        if (firstBase == "sh" || firstBase == "bash" || firstBase == "node" || firstBase == "env"), parts.count >= 2 {
            parts.removeFirst()
        }
        if parts[0].contains("/") {
            parts[0] = (parts[0] as NSString).lastPathComponent
        }
        return String(parts.joined(separator: " ").prefix(120))
    }

    private static func hasLeadingBrailleSpinner(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "│┃║| \t"))
        guard let first = trimmed.unicodeScalars.first else { return false }
        return brailleSpinners.contains(first)
    }

    private static func analyzeAgentScreen(_ lines: [String]) -> (isBusy: Bool, stepLine: String?) {
        guard !lines.isEmpty else { return (false, nil) }
        let tail = lines.suffix(12)
        let activeFooter = lines.suffix(6)
        let footerLower = activeFooter.joined(separator: "\n").lowercased()

        let hasInterruptHint = footerLower.contains("esc to interrupt")
            || footerLower.contains("esc to cancel")
            || footerLower.contains("ctrl+c to interrupt")
        let spinnerLine = activeFooter.last { line in
            hasLeadingBrailleSpinner(line)
        }

        let isBusy = hasInterruptHint || spinnerLine != nil
        guard isBusy else { return (false, nil) }

        // Look for an explicit running command / tool call line in the recent screen output
        for line in tail.reversed() {
            let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "│┃║⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏✳✻✽✶✢●○•▸▹ "))
            let low = trimmed.lowercased()
            if trimmed.isEmpty
                || low.contains("esc to interrupt")
                || low.contains("esc to cancel")
                || low.contains("ctrl+c to interrupt")
                || low.contains("shift+tab")
                || low.contains("? for shortcuts")
                || low.contains("tip:")
            {
                continue
            }
            if low.hasPrefix("bash(")
                || low.hasPrefix("running ")
                || low.hasPrefix("running(")
                || low.hasPrefix("ran ")
                || low.hasPrefix("read(")
                || low.hasPrefix("edit(")
                || low.hasPrefix("update(")
                || low.hasPrefix("write(")
                || low.hasPrefix("search(")
                || low.hasPrefix("grep(")
                || low.hasPrefix("glob(")
                || low.hasPrefix("working")
                || (trimmed.contains("…") && (line.hasPrefix("✽") || line.hasPrefix("✻") || line.hasPrefix("✳") || line.hasPrefix("✢") || line.hasPrefix("✶")))
            {
                let cleaned = trimmed.replacingOccurrences(of: "(ctrl+o to expand)", with: "")
                    .trimmingCharacters(in: .whitespaces)
                if !cleaned.isEmpty {
                    return (true, String(cleaned.prefix(96)))
                }
            }
        }

        if let spinnerLine {
            let cleaned = spinnerLine.trimmingCharacters(in: CharacterSet(charactersIn: "│┃║⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏●○•▸▹ "))
            if !cleaned.isEmpty {
                return (true, String(cleaned.prefix(96)))
            }
        }

        return (true, nil)
    }

    private static func formatCommandLine(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }
        var parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !parts.isEmpty else { return trimmed }

        // Simplify full binary path on token 0 (e.g. /opt/homebrew/bin/git -> git)
        if parts[0].contains("/") {
            parts[0] = (parts[0] as NSString).lastPathComponent
        }
        // Unwrap `env <cmd> ...` or `node /path/to/<cli> ...`
        if parts.count >= 2 {
            let first = parts[0].lowercased()
            if first == "env" {
                parts.removeFirst()
                if !parts.isEmpty && parts[0].contains("/") {
                    parts[0] = (parts[0] as NSString).lastPathComponent
                }
            } else if (first == "node" || first == "python" || first == "python3") && parts[1].contains("/") {
                let scriptBase = (parts[1] as NSString).lastPathComponent
                if ["claude", "codex", "agy", "npm", "npx", "pnpm", "yarn", "tsx", "vite"].contains(scriptBase.lowercased()) {
                    parts.removeFirst()
                    parts[0] = scriptBase
                }
            }
        }

        let joined = parts.joined(separator: " ")
        return String(joined.prefix(120))
    }
}

final class SessionLiveActivityController {
    private let logger = Logger(subsystem: "com.brycecole.mux", category: "LiveActivity")
    private let sessionID: String
    private let device: Device

    private let activityBox = LiveActivityBox()
    private var isStarted = false
    private(set) var currentPhase: TerminalActivityPhase = .connecting
    private var currentAgent: String?
    private var expectedAgentName: String?
    private var expectedAgentBinary: String?
    private var currentCommand: String?
    private var lastMeaningfulLine: String = ""
    private var phaseStartedAt: Date = Date()
    private var lastPushAt: Date = .distantPast
    private var lastPushedPhase: TerminalActivityPhase?
    private var lastPushedHeadline: String?
    private var lastAuthoritativeProbeAt: Date?

    private var hasRecentAuthoritativeProbe: Bool {
        guard let lastAuthoritativeProbeAt else { return false }
        return Date().timeIntervalSince(lastAuthoritativeProbeAt) < 12
    }

    var expectedAgentHint: (name: String, binary: String)? {
        guard let name = expectedAgentName, let binary = expectedAgentBinary, !binary.isEmpty else {
            return nil
        }
        return (name, binary)
    }

    private enum EscapeParseState {
        case none
        case escape
        case csi
        case osc
        case oscEscape
    }

    private var inputLineBuffer: String = ""
    private var escapeParseState: EscapeParseState = .none
    private var idleTimerTask: Task<Void, Never>?
    var onPhaseTransition: ((TerminalActivityPhase, TerminalActivityPhase, String?, String) -> Void)?
    private(set) var awaitingAgentReply = false

    func consumeAwaitingAgentReply() -> Bool {
        defer { awaitingAgentReply = false }
        return awaitingAgentReply
    }
    var onCommandActivity: (() -> Void)?

    init(sessionID: UUID, device: Device, initialPreset: LaunchPreset) {
        self.sessionID = sessionID.uuidString
        self.device = device
        self.currentAgent = Self.agentName(from: initialPreset)
        self.expectedAgentName = Self.agentName(from: initialPreset)
        self.expectedAgentBinary = Self.agentBinary(from: initialPreset)
    }

    static func cleanupOrphanedActivities(activeSessionIDs: Set<UUID>) {
        let kept = Set(activeSessionIDs.map(\.uuidString))
        Task {
            await LiveActivityBox.cleanupOrphanedActivities(keeping: kept)
        }
    }

    func startConnecting() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        lastAuthoritativeProbeAt = nil
        lastPushedPhase = nil
        lastPushedHeadline = nil
        currentPhase = .connecting
        phaseStartedAt = Date()

        let attributes = TerminalActivityAttributes(
            sessionID: sessionID,
            deviceName: device.name,
            host: device.host,
            deviceIcon: device.icon
        )
        let state = makeState(headline: "Connecting to \(device.name)…", detail: device.addressSummary)
        isStarted = true
        lastPushAt = Date()
        let box = activityBox
        let logger = self.logger
        Task {
            do {
                try await box.startOrUpdate(attributes: attributes, state: state, staleDate: nil)
            } catch {
                logger.debug("Live Activity request failed: \(error.localizedDescription)")
            }
        }
    }

    func willReconnect() {
        idleTimerTask?.cancel()
        idleTimerTask = nil
        lastAuthoritativeProbeAt = nil
        currentCommand = nil
        if isStarted {
            transition(
                to: .connecting,
                headline: "Reconnecting to \(device.name)…",
                detail: device.addressSummary,
                force: true
            )
        } else {
            startConnecting()
        }
    }

    func didConnect() {
        idleTimerTask?.cancel()
        idleTimerTask = nil
        transition(
            to: .readyForInput,
            headline: currentAgent != nil ? readyHeadline() : "Connected to \(device.name)",
            detail: device.addressSummary,
            force: true
        )
    }

    func didDisconnect(reason: String?) {
        idleTimerTask?.cancel()
        idleTimerTask = nil
        lastAuthoritativeProbeAt = nil
        currentCommand = nil
        transition(
            to: .disconnected,
            headline: "Disconnected from \(device.name)",
            detail: reason ?? "Connection closed",
            force: true
        )
    }

    func didEnterBackground() {
        guard isStarted, currentPhase == .waitingForAgent || currentPhase == .runningCommand else { return }
        let state = makeState(
            headline: lastPushedHeadline ?? (currentAgent.map { "\($0) working…" } ?? "Running command…"),
            detail: lastMeaningfulLine.isEmpty ? device.addressSummary : lastMeaningfulLine
        )
        let box = activityBox
        let staleDate = Date().addingTimeInterval(35)
        Task {
            await box.update(state, staleDate: staleDate)
        }
    }

    func didSuspendInBackground() {
        guard isStarted, currentPhase == .waitingForAgent || currentPhase == .runningCommand else { return }
        let state = makeState(
            headline: lastPushedHeadline ?? (currentAgent.map { "\($0) working…" } ?? "Running command…"),
            detail: "Open Mux to refresh"
        )
        let box = activityBox
        let now = Date()
        Task {
            await box.update(state, staleDate: now)
        }
    }

    func end() {
        idleTimerTask?.cancel()
        idleTimerTask = nil
        guard isStarted else { return }
        isStarted = false
        let finalState = makeState(headline: "Session closed", detail: device.name)
        let box = activityBox
        Task {
            await box.end(finalState)
        }
    }

    func didSelectPreset(_ preset: LaunchPreset) {
        if let detected = Self.agentName(from: preset) {
            currentAgent = detected
            expectedAgentName = detected
            expectedAgentBinary = Self.agentBinary(from: preset)
            idleTimerTask?.cancel()
            idleTimerTask = nil
            transition(
                to: .readyForInput,
                headline: readyHeadline(),
                detail: "Inside tmux",
                force: true
            )
        }
    }

    func didUpdateTitle(_ title: String) {
        guard !hasRecentAuthoritativeProbe else { return }
        let lower = title.lowercased()
        if lower.contains("claude") {
            currentAgent = "Claude"
        } else if lower.contains("codex") {
            currentAgent = "Codex"
        } else if lower.contains("agy") || lower.contains("antigravity") {
            currentAgent = "Agy"
        } else if lower.contains("opencode") {
            currentAgent = "OpenCode"
        } else if currentAgent != nil {
            currentAgent = nil
        }
    }

    func didObserveRemoteProcess(_ process: RemoteForegroundProcess) {
        lastAuthoritativeProbeAt = Date()

        if process.isShellIdle {
            currentAgent = nil
            currentCommand = nil
            idleTimerTask?.cancel()
            idleTimerTask = nil
            transition(
                to: .readyForInput,
                headline: readyHeadline(),
                detail: lastMeaningfulLine.isEmpty ? device.addressSummary : lastMeaningfulLine,
                force: false
            )
            return
        }

        if let agent = process.agentName {
            currentAgent = agent
            currentCommand = process.commandLine

            if process.isAgentBusy {
                idleTimerTask?.cancel()
                idleTimerTask = nil
                let headline = process.activeStepLine ?? process.commandLine ?? "\(agent) working…"
                transition(
                    to: .waitingForAgent,
                    headline: headline,
                    detail: lastMeaningfulLine.isEmpty ? device.addressSummary : lastMeaningfulLine,
                    force: false
                )
            } else {
                idleTimerTask?.cancel()
                idleTimerTask = nil
                transition(
                    to: .readyForInput,
                    headline: readyHeadline(),
                    detail: process.commandLine ?? device.addressSummary,
                    force: false
                )
            }
            return
        }

        // A non-agent foreground command is actively running in the pane
        if let cmd = process.commandLine {
            currentAgent = nil
            currentCommand = cmd
            idleTimerTask?.cancel()
            idleTimerTask = nil
            transition(
                to: .runningCommand,
                headline: cmd,
                detail: lastMeaningfulLine.isEmpty ? device.addressSummary : lastMeaningfulLine,
                force: false
            )
        }
    }

    func didSendInput(_ bytes: [UInt8]) {
        guard let text = String(bytes: bytes, encoding: .utf8) else { return }

        if bytes.contains(0x04) {
            // Ctrl+D (EOF) exits interactive CLIs like claude/codex/agy
            awaitingAgentReply = false
            inputLineBuffer = ""
            escapeParseState = .none
            currentAgent = nil
            currentCommand = nil
            idleTimerTask?.cancel()
            transition(
                to: .readyForInput,
                headline: readyHeadline(),
                detail: device.addressSummary,
                force: true
            )
            onCommandActivity?()
            return
        }

        if bytes.contains(0x03) {
            // Ctrl+C interrupts active command/agent
            awaitingAgentReply = false
            inputLineBuffer = ""
            escapeParseState = .none
            currentCommand = nil
            idleTimerTask?.cancel()
            transition(
                to: .readyForInput,
                headline: readyHeadline(),
                detail: "Interrupted (^C)",
                force: true
            )
            onCommandActivity?()
            return
        }

        for scalar in text.unicodeScalars {
            switch escapeParseState {
            case .escape:
                if scalar == "[" {
                    escapeParseState = .csi
                } else if scalar == "]" {
                    escapeParseState = .osc
                } else {
                    // Single-character ESC sequence (e.g. Opt+key or SS3/O)
                    escapeParseState = scalar == "O" ? .csi : .none
                }
                continue
            case .csi:
                if scalar.value >= 0x40 && scalar.value <= 0x7E {
                    escapeParseState = .none
                }
                continue
            case .osc:
                if scalar == "\u{07}" {
                    escapeParseState = .none
                } else if scalar == "\u{1B}" {
                    escapeParseState = .oscEscape
                }
                continue
            case .oscEscape:
                escapeParseState = .none
                continue
            case .none:
                break
            }

            if scalar == "\u{1B}" {
                escapeParseState = .escape
                continue
            }
            if scalar == "\r" || scalar == "\n" {
                let submitted = inputLineBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                inputLineBuffer = ""
                handleSubmittedLine(submitted)
                onCommandActivity?()
            } else if scalar == "\u{7F}" || scalar == "\u{08}" {
                if !inputLineBuffer.isEmpty {
                    inputLineBuffer.removeLast()
                }
            } else if scalar.value >= 32 {
                if inputLineBuffer.count < 200 {
                    inputLineBuffer.unicodeScalars.append(scalar)
                }
            }
        }
    }

    func didReceiveOutput(_ bytes: [UInt8]) {
        guard !bytes.isEmpty,
              let raw = String(bytes: bytes, encoding: .utf8)
        else { return }

        let cleaned = Self.stripANSI(raw)
        let lines = cleaned
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if let latest = lines.last(where: { Self.isMeaningfulOutputLine($0) }) {
            lastMeaningfulLine = String(Self.cleanDisplayLine(latest).prefix(96))
        }

        let lower = cleaned.lowercased()
        let hasSpinnerOrThinking = Self.containsBusyIndicator(lines: lines, lower: lower)
        let hasFullShellPrompt = Self.looksLikeFullShellPrompt(lines: lines)
        let hasShellPrompt = Self.containsShellPrompt(lines: lines)
        let hasAgentFooter = Self.containsAgentPrompt(lower: lower)
        let probeAuthoritative = hasRecentAuthoritativeProbe

        if hasFullShellPrompt && !hasAgentFooter {
            currentAgent = nil
            currentCommand = nil
            idleTimerTask?.cancel()
            transition(to: .readyForInput, headline: readyHeadline(), detail: lastMeaningfulLine, force: false)
        } else if !probeAuthoritative && hasShellPrompt && !hasAgentFooter && currentAgent == nil {
            currentCommand = nil
            idleTimerTask?.cancel()
            transition(to: .readyForInput, headline: readyHeadline(), detail: lastMeaningfulLine, force: false)
        } else if !probeAuthoritative && currentAgent != nil && hasAgentFooter && !hasSpinnerOrThinking {
            // Only fall back to output heuristics when no recent tmux process probe is available, and wait briefly
            // so partial screen chunks redrawing the static footer mid-turn don't flap to ready.
            scheduleIdleCheck(delay: .seconds(2.0))
        } else if hasSpinnerOrThinking {
            let phase: TerminalActivityPhase = currentAgent != nil ? .waitingForAgent : .runningCommand
            let headline = Self.stepHeadline(agent: currentAgent, command: currentCommand, lines: lines, lower: lower)
            transition(to: phase, headline: headline, detail: lastMeaningfulLine, force: false)
            if !probeAuthoritative {
                scheduleIdleCheck(delay: currentAgent != nil ? .seconds(6.0) : .seconds(5.0))
            }
        } else if currentPhase == .waitingForAgent && !lines.isEmpty {
            let headline = Self.stepHeadline(agent: currentAgent, command: currentCommand, lines: lines, lower: lower)
            transition(to: .waitingForAgent, headline: headline, detail: lastMeaningfulLine, force: false)
            if !probeAuthoritative {
                scheduleIdleCheck(delay: .seconds(5.0))
            }
        } else if currentPhase == .runningCommand && !probeAuthoritative && !lines.isEmpty {
            scheduleIdleCheck(delay: .seconds(5.0))
        }
    }

    private func handleSubmittedLine(_ line: String) {
        guard !line.isEmpty else { return }
        let trimmed = String(line.prefix(120))
        let lower = trimmed.lowercased()
        let tokens = lower.split(whereSeparator: \.isWhitespace).map(String.init)
        let firstToken = tokens.first ?? ""
        let effectiveCommand = firstToken == "sudo" ? (tokens.dropFirst().first ?? "sudo") : firstToken

        if effectiveCommand == "claude" {
            currentAgent = "Claude"
            expectedAgentName = "Claude"
            expectedAgentBinary = "claude"
            currentCommand = trimmed
            idleTimerTask?.cancel()
            transition(to: .readyForInput, headline: readyHeadline(), detail: device.addressSummary, force: true)
            return
        }
        if effectiveCommand == "codex" {
            currentAgent = "Codex"
            expectedAgentName = "Codex"
            expectedAgentBinary = "codex"
            currentCommand = trimmed
            idleTimerTask?.cancel()
            transition(to: .readyForInput, headline: readyHeadline(), detail: device.addressSummary, force: true)
            return
        }
        if effectiveCommand == "agy" {
            currentAgent = "Agy"
            expectedAgentName = "Agy"
            expectedAgentBinary = "agy"
            currentCommand = trimmed
            idleTimerTask?.cancel()
            transition(to: .readyForInput, headline: readyHeadline(), detail: device.addressSummary, force: true)
            return
        }
        if effectiveCommand == "opencode" {
            currentAgent = "OpenCode"
            expectedAgentName = "OpenCode"
            expectedAgentBinary = "opencode"
            currentCommand = trimmed
            idleTimerTask?.cancel()
            transition(to: .readyForInput, headline: readyHeadline(), detail: device.addressSummary, force: true)
            return
        }
        if let expectedBinary = expectedAgentBinary?.lowercased(), !expectedBinary.isEmpty,
           effectiveCommand == expectedBinary
        {
            currentAgent = expectedAgentName ?? expectedBinary
            currentCommand = trimmed
            idleTimerTask?.cancel()
            transition(to: .readyForInput, headline: readyHeadline(), detail: device.addressSummary, force: true)
            return
        }
        if firstToken == "exit" || firstToken == "/exit" || firstToken == "/quit" {
            awaitingAgentReply = false
            currentAgent = nil
            currentCommand = nil
            idleTimerTask?.cancel()
            transition(to: .readyForInput, headline: readyHeadline(), detail: device.addressSummary, force: true)
            return
        }

        if Self.knownShellCommands.contains(effectiveCommand) {
            currentAgent = nil
        }

        if let agent = currentAgent {
            if !trimmed.hasPrefix("/") && !firstToken.contains("=") && !lower.contains("tmux ") {
                awaitingAgentReply = true
            }
            transition(
                to: .waitingForAgent,
                headline: currentCommand ?? "\(agent) working…",
                detail: String(trimmed.prefix(80)),
                force: true
            )
            scheduleIdleCheck(delay: .seconds(6.0))
        } else {
            currentCommand = trimmed
            transition(
                to: .runningCommand,
                headline: trimmed,
                detail: device.addressSummary,
                force: true
            )
            if !hasRecentAuthoritativeProbe {
                scheduleIdleCheck(delay: .seconds(5.0))
            }
        }
    }

    private func scheduleIdleCheck(delay: Duration) {
        idleTimerTask?.cancel()
        idleTimerTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            if self.currentPhase == .waitingForAgent || (self.currentPhase == .runningCommand && !self.hasRecentAuthoritativeProbe) {
                if self.currentAgent == nil {
                    self.currentCommand = nil
                }
                self.transition(
                    to: .readyForInput,
                    headline: self.readyHeadline(),
                    detail: self.lastMeaningfulLine.isEmpty ? self.device.addressSummary : self.lastMeaningfulLine,
                    force: true
                )
            }
        }
    }

    private func transition(
        to phase: TerminalActivityPhase,
        headline: String,
        detail: String,
        force: Bool
    ) {
        let previousPhase = currentPhase
        let phaseChanged = phase != currentPhase
        let now = Date()

        if phaseChanged {
            currentPhase = phase
            phaseStartedAt = now
            onPhaseTransition?(previousPhase, phase, currentAgent, detail)
        }

        guard isStarted else { return }

        let isTimedPhase = phase == .waitingForAgent || phase == .runningCommand
        let needsStaleRefresh = isTimedPhase && now.timeIntervalSince(lastPushAt) >= 45

        if !phaseChanged && !needsStaleRefresh && headline == lastPushedHeadline && phase == lastPushedPhase {
            return
        }

        if !force && !phaseChanged && !needsStaleRefresh && now.timeIntervalSince(lastPushAt) < 1.2 {
            return
        }

        lastPushAt = now
        lastPushedPhase = phase
        lastPushedHeadline = headline

        let state = makeState(headline: headline, detail: detail)
        let staleDate: Date? = isTimedPhase ? now.addingTimeInterval(90) : nil
        let box = activityBox
        Task {
            await box.update(state, staleDate: staleDate)
        }
    }

    private func makeState(headline: String, detail: String) -> TerminalActivityAttributes.ContentState {
        TerminalActivityAttributes.ContentState(
            phase: currentPhase,
            agentName: currentAgent,
            headline: headline,
            detail: detail,
            phaseStartedAt: phaseStartedAt
        )
    }

    private func readyHeadline() -> String {
        if let agent = currentAgent {
            return "\(agent) ready for input"
        }
        return "Ready on \(device.name)"
    }

    private static func agentName(from preset: LaunchPreset) -> String? {
        switch preset {
        case .claude: "Claude"
        case .codex: "Codex"
        case .agy: "Agy"
        case .opencode: "OpenCode"
        case .cliProfile(let profile): profile.displayTitle
        default: nil
        }
    }

    private static func agentBinary(from preset: LaunchPreset) -> String? {
        switch preset {
        case .claude:
            return "claude"
        case .codex:
            return "codex"
        case .agy:
            return "agy"
        case .opencode:
            return "opencode"
        case .cliProfile(let profile):
            let binary = profile.effectiveBinaryName.trimmingCharacters(in: .whitespacesAndNewlines)
            return binary.isEmpty ? nil : binary
        default:
            return nil
        }
    }

    private static func containsBusyIndicator(lines: [String], lower: String) -> Bool {
        let spinners = CharacterSet(charactersIn: "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏")
        let borderAndSpace = CharacterSet(charactersIn: "│┃║| \t")
        if lines.contains(where: { line in
            let trimmed = line.trimmingCharacters(in: borderAndSpace)
            guard let first = trimmed.unicodeScalars.first else { return false }
            return spinners.contains(first)
        }) {
            return true
        }
        return lower.contains("esc to interrupt")
            || lower.contains("esc to cancel")
            || lower.contains("ctrl+c to interrupt")
    }

    private static let knownShellCommands: Set<String> = [
        "sudo", "dnf", "apt", "apt-get", "yum", "pacman", "brew", "pip", "pip3",
        "npm", "npx", "pnpm", "yarn", "bun", "cargo", "go", "git", "docker",
        "podman", "kubectl", "systemctl", "journalctl", "ssh", "scp", "rsync",
        "curl", "wget", "tar", "unzip", "make", "cmake", "ninja", "xcodebuild",
        "swift", "python", "python3", "node", "ls", "cd", "pwd", "cat", "less",
        "grep", "rg", "find", "chmod", "chown", "cp", "mv", "rm", "mkdir",
        "vi", "vim", "nvim", "nano", "top", "htop", "btop", "tmux", "tailscale"
    ]

    private static func containsAgentPrompt(lower: String) -> Bool {
        lower.contains("? for shortcuts")
            || lower.contains("shift+tab to cycle")
            || lower.contains("← for agents")
            || lower.contains("ask codex")
            || lower.contains("ask anything")
            || lower.contains("type a message")
    }

    private static func containsShellPrompt(lines: [String]) -> Bool {
        guard let last = lines.last else { return false }
        if last.hasSuffix("$") || last.hasSuffix("%") || last.hasSuffix("#") || last.hasSuffix("❯") {
            return true
        }
        return false
    }

    private static func looksLikeFullShellPrompt(lines: [String]) -> Bool {
        guard let last = lines.last else { return false }
        return (last.contains("@") && (last.hasSuffix("$") || last.hasSuffix("%") || last.hasSuffix("#")))
            || (last.hasPrefix("[") && last.contains("]") && (last.hasSuffix("$") || last.hasSuffix("#")))
    }

    private static func isMeaningfulOutputLine(_ line: String) -> Bool {
        guard line.count >= 2, !isPureBoxDrawing(line) else { return false }
        let lower = line.lowercased()
        let ignoredChrome = [
            "? for shortcuts",
            "shift+tab",
            "esc to interrupt",
            "ctrl+c to interrupt",
            "ctrl+o to expand",
            "ask anything",
            "type a message",
            "bypass permissions"
        ]
        if ignoredChrome.contains(where: { lower.contains($0) }) {
            return false
        }
        return true
    }

    private static func cleanDisplayLine(_ line: String) -> String {
        let trimSet = CharacterSet(charactersIn: "│┃║⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏✳✻✽✶✢•●▸▹ ")
        return line.trimmingCharacters(in: trimSet)
    }

    private static func stepHeadline(
        agent: String?,
        command: String?,
        lines: [String],
        lower: String
    ) -> String {
        if let command, !command.isEmpty {
            return command
        }
        guard let agent else {
            return "Running command…"
        }
        if lower.contains("thinking") || lower.contains("reasoning") || lower.contains("planning") {
            return "\(agent) · Thinking…"
        }
        if lower.contains("reading") || lower.contains("read(") || lower.contains("read_file") {
            return "\(agent) · Reading…"
        }
        if lower.contains("editing") || lower.contains("edit(") || lower.contains("edit_file") || lower.contains("writing") || lower.contains("write_file") {
            return "\(agent) · Editing…"
        }
        if lower.contains("searching") || lower.contains("grep") || lower.contains("glob") || lower.contains("find") {
            return "\(agent) · Searching…"
        }
        if lower.contains("building") || lower.contains("xcodebuild") || lower.contains("compiling") {
            return "\(agent) · Building…"
        }
        if lower.contains("testing") || lower.contains("running") || lower.contains("bash(") || lower.contains("run_command") {
            return "\(agent) · Running command…"
        }
        if lower.contains("installing") || lower.contains("deploying") {
            return "\(agent) · Installing…"
        }
        if let step = lines.last(where: { isMeaningfulOutputLine($0) }) {
            let clean = cleanDisplayLine(step)
            if !clean.isEmpty, clean.count <= 26 {
                return "\(agent) · \(clean)"
            }
        }
        return "\(agent) working…"
    }

    private static func isPureBoxDrawing(_ line: String) -> Bool {
        let boxChars = CharacterSet(charactersIn: "─━│┃┌┐└┘├┤┬┴┼╭╮╯╰═║╔╗╚╝▀▄█▌▐░▒▓-_= ")
        return line.unicodeScalars.allSatisfy { boxChars.contains($0) }
    }

    private static let oscStripRegex = try? NSRegularExpression(pattern: #"\u{1B}\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\)"#)
    private static let csiStripRegex = try? NSRegularExpression(pattern: #"\u{1B}\[[0-9;?]*[ -/]*[@-~]"#)
    private static let escStripRegex = try? NSRegularExpression(pattern: #"\u{1B}[@-Z\\-_]"#)

    private static func stripANSI(_ input: String) -> String {
        var result = input
        for regex in [oscStripRegex, csiStripRegex, escStripRegex].compactMap({ $0 }) {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        return result
    }
}
