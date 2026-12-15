import Foundation

enum NetworkKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case tailscale
    case local
    case remote

    var id: String { rawValue }

    var label: String {
        switch self {
        case .tailscale: "Tailscale"
        case .local: "Local"
        case .remote: "Remote"
        }
    }

    var systemImage: String {
        switch self {
        case .tailscale: "network.badge.shield.half.filled"
        case .local: "wifi"
        case .remote: "globe"
        }
    }

    static func infer(from host: String) -> NetworkKind {
        let lower = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasSuffix(".ts.net") || lower.hasPrefix("100.") {
            return .tailscale
        }
        if lower.hasSuffix(".local")
            || lower.hasPrefix("192.168.")
            || lower.hasPrefix("10.")
            || lower.hasPrefix("172.16.")
            || lower.hasPrefix("172.17.")
            || lower.hasPrefix("172.18.")
            || lower.hasPrefix("172.19.")
            || lower.hasPrefix("172.2")
            || lower.hasPrefix("172.30.")
            || lower.hasPrefix("172.31.")
            || lower == "localhost"
            || lower == "127.0.0.1"
        {
            return .local
        }
        return .remote
    }
}

enum AuthMethod: Codable, Hashable, Sendable {
    case password
    case sshKey(UUID)

    var label: String {
        switch self {
        case .password: "Password"
        case .sshKey: "SSH Key"
        }
    }
}

enum LaunchPreset: Codable, Hashable, Sendable {
    case shell
    case tmuxAttachOrNew
    case codex
    case claude
    case agy
    case opencode
    case custom(String)
    case cliProfile(CLIAccountProfile)

    static var standardCases: [LaunchPreset] {
        [.shell, .tmuxAttachOrNew, .codex, .claude, .agy, .opencode]
    }

    var title: String {
        switch self {
        case .shell: "Shell"
        case .tmuxAttachOrNew: "tmux"
        case .codex: "Codex CLI"
        case .claude: "Claude Code"
        case .agy: "Agy CLI"
        case .opencode: "OpenCode"
        case .custom: "Custom"
        case .cliProfile(let profile): profile.displayTitle
        }
    }

    var shortTitle: String {
        switch self {
        case .shell: "Shell"
        case .tmuxAttachOrNew: "tmux"
        case .codex: "Codex"
        case .claude: "Claude"
        case .agy: "Agy"
        case .opencode: "OpenCode"
        case .custom: "Custom"
        case .cliProfile(let profile): profile.shortTabTitle
        }
    }

    var systemImage: String {
        switch self {
        case .shell: "terminal"
        case .tmuxAttachOrNew: "rectangle.split.2x1"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .claude: "text.bubble"
        case .agy: "command"
        case .opencode: "curlybraces"
        case .custom: "slider.horizontal.3"
        case .cliProfile(let profile): profile.tool.systemImage
        }
    }

    static func shQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static let pathSetup = "for _d in /opt/homebrew/bin /usr/local/bin \"$HOME/.local/bin\" \"$HOME/.opencode/bin\"; do case \":$PATH:\" in *\":$_d:\"*) ;; *) [ -d \"$_d\" ] && PATH=\"${PATH:+$PATH:}$_d\" ;; esac; done; export PATH"
    static let tmuxTitleOptions = "set -gq set-titles on \\; set -gq set-titles-string '#{?#{!=:#{pane_title},#{host}},#{pane_title},#{?pane_start_command,#{?#{m:*sh,#{pane_current_command}},#{session_name},#{pane_current_command}},#{pane_current_command}}}' \\; "
    static let tmuxPrefix = pathSetup + "; tmux start-server \\; set -gq mouse on \\; set -asq terminal-features ',xterm-256color:hyperlinks' \\; " + tmuxTitleOptions

    /// Builds a POSIX sh command string that executes `command` inside the user's
    /// interactive login shell (so `.zprofile`/`.zshrc`/`.bash_profile`/`.bashrc`
    /// PATHs like nvm, fnm, volta, or `.opencodex/bin` are loaded) and falls back
    /// to an interactive login shell when `command` exits.
    static func interactiveShellLauncher(command: String, fishCommand: String? = nil) -> String {
        let innerPosix = "\(pathSetup); \(command); exec \"${SHELL:-/bin/sh}\" -l"
        let fishFallback = "for _d in /opt/homebrew/bin /usr/local/bin \"$HOME/.local/bin\" \"$HOME/.opencode/bin\"; if test -d $_d; and not contains $_d $PATH; set -gx PATH $PATH $_d; end; end"
        let innerFish = "\(fishFallback); \(fishCommand ?? command); exec fish -l"
        let launcher = """
        S="${SHELL:-/bin/sh}"; \
        case "${S##*/}" in \
        zsh|bash) exec "$S" -ilc \(shQuote(innerPosix)) ;; \
        fish) exec "$S" -ic \(shQuote(innerFish)) ;; \
        *) exec "$S" -lc \(shQuote(innerPosix)) ;; \
        esac
        """
        return "/bin/sh -c \(shQuote(launcher))"
    }

    static func resolveFreshSessionName(
        baseName: String,
        preferred: String?,
        existingRemoteSessions: Set<String>
    ) -> String {
        if let preferred, !preferred.isEmpty, !existingRemoteSessions.contains(preferred) {
            return preferred
        }
        if !existingRemoteSessions.contains(baseName) {
            return baseName
        }
        var candidate = "\(baseName)-\(UUID().uuidString.prefix(4).lowercased())"
        while existingRemoteSessions.contains(candidate) {
            candidate = "\(baseName)-\(UUID().uuidString.prefix(4).lowercased())"
        }
        return candidate
    }

    var prefersIsolatedSessionPerTab: Bool {
        switch self {
        case .codex, .claude, .agy, .opencode, .cliProfile:
            true
        case .shell, .tmuxAttachOrNew, .custom:
            false
        }
    }

    func command(tmuxSession: String, sessionNameOverride: String? = nil) -> String? {
        let trimmedSession = tmuxSession.trimmingCharacters(in: .whitespacesAndNewlines)
        let sessionName = trimmedSession.isEmpty ? "main" : trimmedSession
        let trimmedOverride = sessionNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedOverride = (trimmedOverride?.isEmpty == false) ? trimmedOverride : nil
        let targetSession = resolvedOverride ?? sessionName

        switch self {
        case .shell:
            return nil
        case .tmuxAttachOrNew:
            return Self.tmuxPrefix + "new-session -A -s \(Self.shQuote(targetSession))"
        case .codex:
            return Self.cliTmuxCommand(session: resolvedOverride ?? "codex", command: "codex", processPattern: "codex|opencodex")
        case .claude:
            return Self.cliTmuxCommand(session: resolvedOverride ?? "claude", command: "claude", processPattern: "claude")
        case .agy:
            return Self.cliTmuxCommand(session: resolvedOverride ?? "agy", command: "agy", processPattern: "agy|antigravity")
        case .opencode:
            return Self.cliTmuxCommand(session: resolvedOverride ?? "opencode", command: "opencode", processPattern: "opencode")
        case .custom(let cmd):
            let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .cliProfile(let profile):
            return profile.attachOrCreateCommand(tmuxSessionName: resolvedOverride)
        }
    }

    private static func cliTmuxPrepareScript(session: String, command: String, processPattern: String) -> String {
        let quotedSession = shQuote(session)
        let quotedCommand = shQuote(command)
        let setup = "\(tmuxPrefix)has-session -t \(quotedSession) 2>/dev/null"
        let relaunchIfIdle = """
        PANE_CMD="$(tmux display-message -p -t \(quotedSession) '#{pane_current_command}' 2>/dev/null | tr '[:upper:]' '[:lower:]')"; \
        TTY="$(tmux display-message -p -t \(quotedSession) '#{pane_tty}' 2>/dev/null | sed 's|^/dev/||')"; \
        case "$PANE_CMD" in sh|bash|zsh|fish|dash|ash|ksh|tcsh|csh|nu|elvish|"") \
        if [ -n "$TTY" ] && ps -t "$TTY" -o stat=,args= 2>/dev/null | grep -Eq '\\+.*(\(processPattern))'; then :; else tmux send-keys -t \(quotedSession) \(quotedCommand) C-m; fi ;; esac
        """
        let create = "tmux new-session -d -s \(quotedSession) \(shQuote(interactiveShellLauncher(command: command)))"
        return "if \(setup); then \(relaunchIfIdle); else \(create); fi"
    }

    private static func cliTmuxCommand(session: String, command: String, processPattern: String) -> String {
        let quotedSession = shQuote(session)
        let prepare = cliTmuxPrepareScript(session: session, command: command, processPattern: processPattern)
        let attach = "if [ -n \"$TMUX\" ]; then tmux switch-client -t \(quotedSession); else tmux attach-session -t \(quotedSession); fi"
        return "\(prepare) && \(attach)"
    }

    func setupScript(sessionNameOverride: String? = nil) -> String? {
        if case .cliProfile(let profile) = self {
            return profile.ensureSessionScript(tmuxSessionName: sessionNameOverride)
        }
        return nil
    }

    func outOfBandTmuxPrepareScript(defaultTmuxSession: String, sessionNameOverride: String? = nil) -> String? {
        let trimmedDefault = defaultTmuxSession.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackSession = trimmedDefault.isEmpty ? "main" : trimmedDefault
        let trimmedOverride = sessionNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedOverride = (trimmedOverride?.isEmpty == false) ? trimmedOverride : nil
        switch self {
        case .shell, .custom:
            return nil
        case .tmuxAttachOrNew:
            let target = Self.shQuote(resolvedOverride ?? fallbackSession)
            return "\(Self.tmuxPrefix)if ! tmux has-session -t \(target) 2>/dev/null; then tmux new-session -d -s \(target); fi"
        case .codex:
            return Self.cliTmuxPrepareScript(session: resolvedOverride ?? "codex", command: "codex", processPattern: "codex|opencodex")
        case .claude:
            return Self.cliTmuxPrepareScript(session: resolvedOverride ?? "claude", command: "claude", processPattern: "claude")
        case .agy:
            return Self.cliTmuxPrepareScript(session: resolvedOverride ?? "agy", command: "agy", processPattern: "agy|antigravity")
        case .opencode:
            return Self.cliTmuxPrepareScript(session: resolvedOverride ?? "opencode", command: "opencode", processPattern: "opencode")
        case .cliProfile(let profile):
            return profile.ensureSessionScript(tmuxSessionName: resolvedOverride)
        }
    }

    func targetTmuxSessionName(defaultTmuxSession: String) -> String? {
        switch self {
        case .shell, .custom:
            return nil
        case .tmuxAttachOrNew:
            let safe = defaultTmuxSession.trimmingCharacters(in: .whitespacesAndNewlines)
            return safe.isEmpty ? "main" : safe
        case .codex:
            return "codex"
        case .claude:
            return "claude"
        case .agy:
            return "agy"
        case .opencode:
            return "opencode"
        case .cliProfile(let profile):
            return profile.tmuxSessionName
        }
    }
}

struct Device: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var host: String
    var port: Int
    var username: String
    var networkKind: NetworkKind
    var icon: String
    var authMethod: AuthMethod
    var defaultPreset: LaunchPreset
    var defaultTmuxSession: String
    var lastConnectedAt: Date?

    init(
        id: UUID = UUID(),
        name: String,
        host: String,
        port: Int = 22,
        username: String,
        networkKind: NetworkKind? = nil,
        icon: String = "server.rack",
        authMethod: AuthMethod = .password,
        defaultPreset: LaunchPreset = .tmuxAttachOrNew,
        defaultTmuxSession: String = "main",
        lastConnectedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.networkKind = networkKind ?? NetworkKind.infer(from: host)
        self.icon = icon
        self.authMethod = authMethod
        self.defaultPreset = defaultPreset
        self.defaultTmuxSession = defaultTmuxSession
        self.lastConnectedAt = lastConnectedAt
    }

    var addressSummary: String {
        port == 22 ? "\(username)@\(host)" : "\(username)@\(host):\(port)"
    }

    static let availableIcons: [String] = [
        "cpu",
        "server.rack",
        "desktopcomputer",
        "laptopcomputer",
        "macmini",
        "terminal",
        "iphone",
        "externaldrive.connected.to.line.below"
    ]
}

struct CommandSnippet: Identifiable, Codable, Hashable, Sendable {
    var id: UUID = UUID()
    var title: String
    var command: String
    var sendNewline: Bool = true

    static let defaults: [CommandSnippet] = [
        CommandSnippet(title: "Git Status", command: "git status -sb"),
        CommandSnippet(title: "Git Diff", command: "git diff --stat"),
        CommandSnippet(title: "Unlock Keychain", command: "security unlock-keychain ~/Library/Keychains/login.keychain-db"),
        CommandSnippet(title: "Tailscale Status", command: "tailscale status"),
        CommandSnippet(title: "Disk & Memory", command: "df -h && free -h 2>/dev/null || vm_stat | head -n 8")
    ]
}
