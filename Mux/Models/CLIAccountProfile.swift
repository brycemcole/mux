import Foundation

enum CLIToolKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude
    case codex
    case agy
    case opencode
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex CLI"
        case .agy: "Agy CLI"
        case .opencode: "OpenCode"
        case .custom: "Custom CLI"
        }
    }

    var shortTitle: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .agy: "Agy"
        case .opencode: "OpenCode"
        case .custom: "Custom"
        }
    }

    var systemImage: String {
        switch self {
        case .claude: "text.bubble"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .agy: "command"
        case .opencode: "curlybraces"
        case .custom: "terminal"
        }
    }

    var defaultBinary: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .agy: "agy"
        case .opencode: "opencode"
        case .custom: ""
        }
    }

    var isolationSummary: String {
        switch self {
        case .claude:
            "Isolated CLAUDE_CONFIG_DIR & scrubbed API keys per tmux session"
        case .codex:
            "Isolated CODEX_HOME with file-backed credentials per tmux session"
        case .agy:
            "Isolated HOME & XDG directories per tmux session"
        case .opencode:
            "Isolated XDG config & data directories per tmux session"
        case .custom:
            "Isolated HOME & XDG directories per tmux session"
        }
    }
}

struct CLIAccountProfile: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var tool: CLIToolKind
    var name: String
    var slug: String
    var customCommand: String
    var customConfigEnvVar: String

    init(
        id: UUID = UUID(),
        tool: CLIToolKind,
        name: String,
        slug: String? = nil,
        customCommand: String = "",
        customConfigEnvVar: String = ""
    ) {
        self.id = id
        self.tool = tool
        self.name = name
        self.slug = Self.sanitizeSlug(slug ?? name, fallbackID: id)
        self.customCommand = customCommand
        self.customConfigEnvVar = customConfigEnvVar
    }

    var displayTitle: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = tool == .custom ? effectiveBinaryName : tool.shortTitle
        if trimmed.isEmpty {
            return prefix
        }
        return "\(prefix) · \(trimmed)"
    }

    var shortTabTitle: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = tool == .custom ? effectiveBinaryName : tool.shortTitle
        return trimmed.isEmpty ? prefix : "\(prefix): \(trimmed)"
    }

    var effectiveCommand: String {
        let trimmed = customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if tool == .custom {
            return trimmed.isEmpty ? "${SHELL:-/bin/sh} -l" : trimmed
        }
        return trimmed.isEmpty ? tool.defaultBinary : trimmed
    }

    var effectiveBinaryName: String {
        let firstToken = effectiveCommand
            .split(whereSeparator: \.isWhitespace)
            .first
            .map(String.init) ?? "CLI"
        return (firstToken as NSString).lastPathComponent
    }

    var tmuxSessionName: String {
        "mux-\(tool.rawValue)-\(slug)"
    }

    var remoteProfileRelativePath: String {
        ".mux/profiles/\(tool.rawValue)/\(slug)"
    }

    static func sanitizeSlug(_ raw: String, fallbackID: UUID = UUID()) -> String {
        let lowered = raw.lowercased()
        var result = ""
        var lastWasDash = false
        for ch in lowered {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                result.append(ch)
                lastWasDash = false
            } else if !lastWasDash && !result.isEmpty {
                result.append("-")
                lastWasDash = true
            }
        }
        while result.last == "-" {
            result.removeLast()
        }
        if result.isEmpty {
            return String(fallbackID.uuidString.prefix(8)).lowercased()
        }
        return String(result.prefix(24))
    }

    static func uniqueSlug(for name: String, tool: CLIToolKind, existing: [CLIAccountProfile], excludingID: UUID? = nil) -> String {
        let base = sanitizeSlug(name)
        let taken = Set(
            existing
                .filter { $0.tool == tool && $0.id != excludingID }
                .map(\.slug)
        )
        if !taken.contains(base) {
            return base
        }
        var suffix = 2
        while taken.contains("\(base)-\(suffix)") {
            suffix += 1
        }
        return "\(base)-\(suffix)"
    }

    /// Shell-escapes a string inside single quotes for POSIX sh.
    private static func shQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Builds a single-line POSIX sh script that prepares the isolated profile directory,
    /// writes a private 0700 launcher script, and ensures the dedicated tmux session exists
    /// with strictly session-scoped environment variables (never touching the tmux global
    /// environment or the default CLI config).
    func ensureSessionScript(tmuxSessionName overrideSessionName: String? = nil) -> String {
        let session = Self.shQuote(overrideSessionName ?? tmuxSessionName)
        let relPath = Self.shQuote(remoteProfileRelativePath)
        let cliCmd = effectiveCommand

        var parts: [String] = [
            LaunchPreset.pathSetup,
            "REAL_HOME=\"$HOME\"",
            "P=\"$REAL_HOME/\"\(relPath)",
            "mkdir -p \"$P\" && chmod 700 \"$REAL_HOME/.mux\" \"$REAL_HOME/.mux/profiles\" \"$REAL_HOME/.mux/profiles/\(tool.rawValue)\" \"$P\" 2>/dev/null || true",
            "tmux start-server \\; set -gq mouse on \\; set -asq terminal-features ',xterm-256color:hyperlinks' 2>/dev/null || true"
        ]

        var unsetVars: [String] = []
        var setVars: [(String, String)] = []
        let launchScriptLines: [String]
        let launchArgs: String

        let appendRealFallbackPath = "REAL_PATH=\"$LOGIN_PATH\"; for _d in /opt/homebrew/bin /usr/local/bin \"$REAL_HOME/.local/bin\" \"$REAL_HOME/.opencode/bin\"; do case \":$REAL_PATH:\" in *\":$_d:\"*) ;; *) [ -d \"$_d\" ] && REAL_PATH=\"${REAL_PATH:+$REAL_PATH:}$_d\" ;; esac; done"

        switch tool {
        case .claude:
            unsetVars = ["ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN"]
            setVars = [("CLAUDE_CONFIG_DIR", "\"$P\"")]
            let inner = "unset ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN; export CLAUDE_CONFIG_DIR=\"$MUX_PROFILE_DIR\"; \(cliCmd)"
            let fishInner = "set -e ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN; set -gx CLAUDE_CONFIG_DIR \"$MUX_PROFILE_DIR\"; \(cliCmd)"
            launchScriptLines = [
                "#!/bin/sh",
                "export MUX_PROFILE_DIR=\"$1\"",
                LaunchPreset.interactiveShellLauncher(command: inner, fishCommand: fishInner)
            ]
            launchArgs = "\\\"$P\\\""

        case .codex:
            parts.append("[ -f \"$P/config.toml\" ] || printf 'cli_auth_credentials_store = \"file\"\\n' > \"$P/config.toml\"")
            parts.append("chmod 600 \"$P/config.toml\" 2>/dev/null || true")
            unsetVars = ["OPENAI_API_KEY", "CODEX_API_KEY"]
            setVars = [("CODEX_HOME", "\"$P\"")]
            let inner = "unset OPENAI_API_KEY CODEX_API_KEY; export CODEX_HOME=\"$MUX_PROFILE_DIR\"; \(cliCmd)"
            let fishInner = "set -e OPENAI_API_KEY CODEX_API_KEY; set -gx CODEX_HOME \"$MUX_PROFILE_DIR\"; \(cliCmd)"
            launchScriptLines = [
                "#!/bin/sh",
                "export MUX_PROFILE_DIR=\"$1\"",
                LaunchPreset.interactiveShellLauncher(command: inner, fishCommand: fishInner)
            ]
            launchArgs = "\\\"$P\\\""

        case .agy:
            parts.append("H=\"$P/home\"; mkdir -p \"$H\" \"$P/xdg/config\" \"$P/xdg/data\" \"$P/xdg/state\" \"$P/xdg/cache\" && chmod 700 \"$H\" \"$P/xdg\" 2>/dev/null || true")
            parts.append("[ -e \"$H/.gitconfig\" ] || [ ! -e \"$REAL_HOME/.gitconfig\" ] || ln -s \"$REAL_HOME/.gitconfig\" \"$H/.gitconfig\" 2>/dev/null || true")
            parts.append("[ -e \"$H/.ssh\" ] || [ ! -e \"$REAL_HOME/.ssh\" ] || ln -s \"$REAL_HOME/.ssh\" \"$H/.ssh\" 2>/dev/null || true")
            parts.append("LOGIN_PATH=\"$(${SHELL:-/bin/sh} -lc 'printf %s \"$PATH\"' 2>/dev/null || printf %s \"$PATH\")\"")
            parts.append(appendRealFallbackPath)
            unsetVars = ["GEMINI_API_KEY", "GOOGLE_API_KEY"]
            setVars = [
                ("HOME", "\"$H\""),
                ("PATH", "\"$REAL_PATH\""),
                ("XDG_CONFIG_HOME", "\"$P/xdg/config\""),
                ("XDG_DATA_HOME", "\"$P/xdg/data\""),
                ("XDG_STATE_HOME", "\"$P/xdg/state\""),
                ("XDG_CACHE_HOME", "\"$P/xdg/cache\"")
            ]
            launchScriptLines = [
                "#!/bin/sh",
                "unset GEMINI_API_KEY GOOGLE_API_KEY",
                "export HOME=\"$1/home\"",
                "export PATH=\"$2\"",
                "export XDG_CONFIG_HOME=\"$1/xdg/config\"",
                "export XDG_DATA_HOME=\"$1/xdg/data\"",
                "export XDG_STATE_HOME=\"$1/xdg/state\"",
                "export XDG_CACHE_HOME=\"$1/xdg/cache\"",
                cliCmd,
                "exec \"${SHELL:-/bin/sh}\" -l"
            ]
            launchArgs = "\\\"$P\\\" \\\"$REAL_PATH\\\""

        case .opencode:
            parts.append("H=\"$P/home\"; mkdir -p \"$H\" \"$P/xdg/config\" \"$P/xdg/data\" \"$P/xdg/state\" \"$P/xdg/cache\" && chmod 700 \"$H\" \"$P/xdg\" 2>/dev/null || true")
            parts.append("[ -e \"$H/.gitconfig\" ] || [ ! -e \"$REAL_HOME/.gitconfig\" ] || ln -s \"$REAL_HOME/.gitconfig\" \"$H/.gitconfig\" 2>/dev/null || true")
            parts.append("[ -e \"$H/.ssh\" ] || [ ! -e \"$REAL_HOME/.ssh\" ] || ln -s \"$REAL_HOME/.ssh\" \"$H/.ssh\" 2>/dev/null || true")
            parts.append("LOGIN_PATH=\"$(${SHELL:-/bin/sh} -lc 'printf %s \"$PATH\"' 2>/dev/null || printf %s \"$PATH\")\"")
            parts.append(appendRealFallbackPath)
            setVars = [
                ("HOME", "\"$H\""),
                ("PATH", "\"$REAL_PATH\""),
                ("XDG_CONFIG_HOME", "\"$P/xdg/config\""),
                ("XDG_DATA_HOME", "\"$P/xdg/data\""),
                ("XDG_STATE_HOME", "\"$P/xdg/state\""),
                ("XDG_CACHE_HOME", "\"$P/xdg/cache\"")
            ]
            launchScriptLines = [
                "#!/bin/sh",
                "export HOME=\"$1/home\"",
                "export PATH=\"$2\"",
                "export XDG_CONFIG_HOME=\"$1/xdg/config\"",
                "export XDG_DATA_HOME=\"$1/xdg/data\"",
                "export XDG_STATE_HOME=\"$1/xdg/state\"",
                "export XDG_CACHE_HOME=\"$1/xdg/cache\"",
                cliCmd,
                "exec \"${SHELL:-/bin/sh}\" -l"
            ]
            launchArgs = "\\\"$P\\\" \\\"$REAL_PATH\\\""

        case .custom:
            parts.append("H=\"$P/home\"; mkdir -p \"$H\" \"$P/xdg/config\" \"$P/xdg/data\" \"$P/xdg/state\" \"$P/xdg/cache\" && chmod 700 \"$H\" \"$P/xdg\" 2>/dev/null || true")
            parts.append("[ -e \"$H/.gitconfig\" ] || [ ! -e \"$REAL_HOME/.gitconfig\" ] || ln -s \"$REAL_HOME/.gitconfig\" \"$H/.gitconfig\" 2>/dev/null || true")
            parts.append("[ -e \"$H/.ssh\" ] || [ ! -e \"$REAL_HOME/.ssh\" ] || ln -s \"$REAL_HOME/.ssh\" \"$H/.ssh\" 2>/dev/null || true")
            parts.append("LOGIN_PATH=\"$(${SHELL:-/bin/sh} -lc 'printf %s \"$PATH\"' 2>/dev/null || printf %s \"$PATH\")\"")
            parts.append(appendRealFallbackPath)
            setVars = [
                ("HOME", "\"$H\""),
                ("PATH", "\"$REAL_PATH\""),
                ("XDG_CONFIG_HOME", "\"$P/xdg/config\""),
                ("XDG_DATA_HOME", "\"$P/xdg/data\""),
                ("XDG_STATE_HOME", "\"$P/xdg/state\""),
                ("XDG_CACHE_HOME", "\"$P/xdg/cache\"")
            ]
            var customLines = [
                "#!/bin/sh",
                "export HOME=\"$1/home\"",
                "export PATH=\"$2\"",
                "export XDG_CONFIG_HOME=\"$1/xdg/config\"",
                "export XDG_DATA_HOME=\"$1/xdg/data\"",
                "export XDG_STATE_HOME=\"$1/xdg/state\"",
                "export XDG_CACHE_HOME=\"$1/xdg/cache\""
            ]
            let customVar = customConfigEnvVar
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
            if !customVar.isEmpty {
                setVars.append((customVar, "\"$P\""))
                customLines.append("export \(customVar)=\"$1\"")
            }
            customLines.append(cliCmd)
            customLines.append("exec \"${SHELL:-/bin/sh}\" -l")
            launchScriptLines = customLines
            launchArgs = "\\\"$P\\\" \\\"$REAL_PATH\\\""
        }

        let quotedLines = launchScriptLines.map(Self.shQuote).joined(separator: " ")
        parts.append("printf '%s\\n' \(quotedLines) > \"$P/.mux-launch.sh\" && chmod 700 \"$P/.mux-launch.sh\"")

        parts.append("if ! tmux has-session -t \(session) 2>/dev/null; then tmux new-session -d -s \(session) -c \"$REAL_HOME\" \"\\\"$P/.mux-launch.sh\\\" \(launchArgs)\"; fi")

        for v in unsetVars {
            parts.append("tmux set-environment -t \(session) -u \(v) 2>/dev/null || true")
        }
        for (k, v) in setVars {
            parts.append("tmux set-environment -t \(session) \(k) \(v) 2>/dev/null || true")
        }

        return parts.joined(separator: "; ")
    }

    func attachOrCreateCommand(tmuxSessionName overrideSessionName: String? = nil) -> String {
        let session = Self.shQuote(overrideSessionName ?? tmuxSessionName)
        return "\(LaunchPreset.pathSetup); if [ -n \"$TMUX\" ]; then tmux switch-client -t \(session); else tmux attach-session -t \(session); fi"
    }

    /// Command that kills the profile's tmux sessions and wipes its isolated profile directory
    /// so the user can sign into a fresh account without affecting any other profile.
    func resetProfileScript() -> String {
        let baseName = tmuxSessionName
        let session = Self.shQuote(baseName)
        let relPath = Self.shQuote(remoteProfileRelativePath)
        return """
        \(LaunchPreset.pathSetup)
        tmux list-sessions -F '#{session_name}' 2>/dev/null | awk -v base=\(session) '$0 == base || index($0, base "-") == 1' | while IFS= read -r s; do tmux kill-session -t "$s" 2>/dev/null || true; done
        rm -rf "$HOME/"\(relPath)
        """
    }
}
