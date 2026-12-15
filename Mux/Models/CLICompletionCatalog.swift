import Foundation

enum CLICompletionKind: String, Hashable, Sendable {
    case flag
    case subcommand
    case value
}

struct CLICompletionItem: Identifiable, Hashable, Sendable {
    let id: String
    let insertText: String
    let shortFlag: String?
    let summary: String
    let kind: CLICompletionKind
    let takesValue: Bool
    let valueChoices: [String]
    let keywords: [String]
    let priority: Int
    let repeatable: Bool

    init(
        insertText: String,
        shortFlag: String? = nil,
        summary: String,
        kind: CLICompletionKind = .flag,
        takesValue: Bool = false,
        valueChoices: [String] = [],
        keywords: [String] = [],
        priority: Int = 50,
        repeatable: Bool = false
    ) {
        self.id = "\(kind.rawValue):\(insertText)"
        self.insertText = insertText
        self.shortFlag = shortFlag
        self.summary = summary
        self.kind = kind
        self.takesValue = takesValue
        self.valueChoices = valueChoices
        self.keywords = keywords
        self.priority = priority
        self.repeatable = repeatable
    }
}

struct CLICompletionContext: Equatable, Sendable {
    let command: String
    let typedToken: String
    let previousToken: String?
    let suggestions: [CLICompletionItem]
}

struct ParsedShellInput: Equatable, Sendable {
    let command: String
    let typedToken: String
    let previousToken: String?
    let usedTokens: Set<String>
    let tokenIndex: Int
}

enum CLICompletionCatalog {
    static func builtInItems(for command: String) -> [CLICompletionItem] {
        switch command.lowercased() {
        case "agy": agyItems
        case "claude": claudeItems
        case "codex": codexItems
        case "opencode": opencodeItems
        case "git": gitItems
        case "tmux": tmuxItems
        case "gh": ghItems
        case "docker": dockerItems
        case "ssh": sshItems
        case "rg": rgItems
        default: []
        }
    }

    static func hasBuiltInCatalog(for command: String) -> Bool {
        !builtInItems(for: command).isEmpty
    }

    static func parseCommandLine(_ rawLineBeforeCursor: String) -> ParsedShellInput? {
        guard let commandSlice = extractCommandAfterPrompt(rawLineBeforeCursor) else { return nil }
        let trailingSpace = commandSlice.last?.isWhitespace == true
        let trimmedStart = commandSlice.drop(while: \.isWhitespace)
        guard !trimmedStart.isEmpty else { return nil }

        // Split on shell command separators so chained commands like `cd foo && agy --byp` work.
        let activeSegment = lastShellSegment(String(trimmedStart))
        let trimmedSegment = activeSegment.drop(while: \.isWhitespace)
        guard !trimmedSegment.isEmpty else { return nil }

        let rawTokens = tokenizeSimple(String(trimmedSegment))
        guard !rawTokens.isEmpty else { return nil }

        // Skip leading env assignments (FOO=bar) and wrappers (sudo, env, command, time, npx, uvx).
        let wrappers: Set<String> = ["sudo", "env", "command", "time", "nohup"]
        var cmdIndex = 0
        while cmdIndex < rawTokens.count {
            let tok = rawTokens[cmdIndex]
            if tok.contains("=") && !tok.hasPrefix("-") {
                cmdIndex += 1
            } else if wrappers.contains(tok) {
                cmdIndex += 1
            } else {
                break
            }
        }
        guard cmdIndex < rawTokens.count else { return nil }

        let rawCommand = rawTokens[cmdIndex]
        let command = (rawCommand as NSString).lastPathComponent
        guard isPlausibleCommandName(command) else { return nil }

        let argTokens = Array(rawTokens[(cmdIndex + 1)...])
        if argTokens.isEmpty && !trailingSpace {
            // Still typing the command name itself, not arguments/flags.
            return nil
        }

        let typedToken: String
        let previousToken: String?
        let usedTokens: Set<String>
        let tokenIndex: Int

        if trailingSpace {
            typedToken = ""
            previousToken = argTokens.last
            usedTokens = Set(argTokens)
            tokenIndex = argTokens.count
        } else {
            typedToken = argTokens.last ?? ""
            previousToken = argTokens.count >= 2 ? argTokens[argTokens.count - 2] : nil
            usedTokens = Set(argTokens.dropLast())
            tokenIndex = max(argTokens.count - 1, 0)
        }

        return ParsedShellInput(
            command: command,
            typedToken: typedToken,
            previousToken: previousToken,
            usedTokens: usedTokens,
            tokenIndex: tokenIndex
        )
    }

    static func suggestions(
        for parsed: ParsedShellInput,
        dynamicItems: [CLICompletionItem] = [],
        limit: Int = 10
    ) -> [CLICompletionItem] {
        let merged = mergeItems(builtIn: builtInItems(for: parsed.command), dynamic: dynamicItems)
        guard !merged.isEmpty else { return [] }

        // 1. If the previous token is a flag with known value choices (e.g. `agy --effort ` or `agy --effort h`)
        if let prev = parsed.previousToken,
           !parsed.typedToken.hasPrefix("-"),
           let prevItem = merged.first(where: { $0.insertText == prev || $0.shortFlag == prev }),
           !prevItem.valueChoices.isEmpty
        {
            let query = parsed.typedToken.lowercased()
            let matchingValues = prevItem.valueChoices.compactMap { choice -> (CLICompletionItem, Int)? in
                let lower = choice.lowercased()
                let score: Int
                if query.isEmpty {
                    score = 100
                } else if lower.hasPrefix(query) {
                    score = 200 - choice.count
                } else if lower.contains(query) {
                    score = 120 - choice.count
                } else {
                    return nil
                }
                let item = CLICompletionItem(
                    insertText: choice,
                    summary: "\(prevItem.insertText) value",
                    kind: .value
                )
                return (item, score)
            }
            return matchingValues
                .sorted { $0.1 > $1.1 }
                .prefix(limit)
                .map(\.0)
        }

        // 2. Typing a flag (`-`, `--`, `--byp`, `-c`, etc.)
        if parsed.typedToken.hasPrefix("-") {
            let flags = merged.filter { $0.kind == .flag }
            let rawQuery = parsed.typedToken.lowercased()
            let strippedQuery = rawQuery.drop(while: { $0 == "-" })
            let query = String(strippedQuery)

            let scored: [(CLICompletionItem, Int)] = flags.compactMap { item in
                let alreadyUsed = !item.repeatable
                    && (parsed.usedTokens.contains(item.insertText)
                        || (item.shortFlag.map { parsed.usedTokens.contains($0) } ?? false))

                if query.isEmpty {
                    // User typed `-` or `--`: show highest-priority flags first.
                    if rawQuery == "--" && !item.insertText.hasPrefix("--") {
                        return nil
                    }
                    let base = item.priority * 10 - (alreadyUsed ? 400 : 0)
                    return (item, base)
                }

                guard let matchScore = scoreFlag(item: item, rawQuery: rawQuery, query: query) else {
                    return nil
                }
                let total = matchScore + item.priority - (alreadyUsed ? 500 : 0)
                return (item, total)
            }

            return scored
                .sorted { lhs, rhs in
                    if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                    return lhs.0.insertText.count < rhs.0.insertText.count
                }
                .prefix(limit)
                .map(\.0)
        }

        // 3. Typing a subcommand right after the CLI name (e.g. `agy mo` -> `models`, `git ch` -> `checkout`)
        if parsed.tokenIndex == 0 && !parsed.typedToken.isEmpty {
            let subcommands = merged.filter { $0.kind == .subcommand }
            let query = parsed.typedToken.lowercased()
            let scored: [(CLICompletionItem, Int)] = subcommands.compactMap { item in
                let name = item.insertText.lowercased()
                if name == query { return nil }
                if name.hasPrefix(query) {
                    return (item, 400 + item.priority - name.count)
                }
                if item.keywords.contains(where: { $0.lowercased().hasPrefix(query) }) {
                    return (item, 300 + item.priority)
                }
                if name.contains(query) {
                    return (item, 200 + item.priority)
                }
                return nil
            }
            return scored
                .sorted { $0.1 > $1.1 }
                .prefix(limit)
                .map(\.0)
        }

        return []
    }

    static func parseHelpOutput(_ output: String, for command: String) -> [CLICompletionItem] {
        var results: [CLICompletionItem] = []
        var seen = Set<String>()

        let pattern = #"^\s*(?:(-[A-Za-z0-9]),?\s+)?(--[A-Za-z0-9][A-Za-z0-9_-]*)(?:[=\s]+(<[^>]+>|\[[^\]]+\]|[A-Z_]{2,}))?(?:\s{2,}(.+))?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let range = NSRange(line.startIndex..., in: line)
            guard let match = regex.firstMatch(in: line, range: range),
                  let longRange = Range(match.range(at: 2), in: line)
            else { continue }

            let longFlag = String(line[longRange])
            guard seen.insert(longFlag).inserted else { continue }

            let shortFlag: String? = Range(match.range(at: 1), in: line).map { String(line[$0]) }
            let valueHint: String? = Range(match.range(at: 3), in: line).map { String(line[$0]) }
            let rawDesc: String = Range(match.range(at: 4), in: line)
                .map { String(line[$0]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            let summary = rawDesc.isEmpty ? "\(command) option" : String(rawDesc.prefix(64))

            results.append(
                CLICompletionItem(
                    insertText: longFlag,
                    shortFlag: shortFlag,
                    summary: summary,
                    kind: .flag,
                    takesValue: valueHint != nil,
                    priority: 40
                )
            )
            if results.count >= 80 { break }
        }

        return results
    }

    private static func mergeItems(
        builtIn: [CLICompletionItem],
        dynamic: [CLICompletionItem]
    ) -> [CLICompletionItem] {
        guard !dynamic.isEmpty else { return builtIn }
        var seen = Set(builtIn.map(\.id))
        var merged = builtIn
        for item in dynamic where seen.insert(item.id).inserted {
            merged.append(item)
        }
        return merged
    }

    private static func scoreFlag(item: CLICompletionItem, rawQuery: String, query: String) -> Int? {
        let longLower = item.insertText.lowercased()
        let longBody = String(longLower.drop(while: { $0 == "-" }))
        let shortLower = item.shortFlag?.lowercased()

        // Exact match already typed — don't clutter with exact duplicate unless it's the only thing.
        if longLower == rawQuery || shortLower == rawQuery {
            return nil
        }

        if let shortLower, shortLower == rawQuery || (rawQuery.count == 2 && shortLower.hasPrefix(rawQuery)) {
            return 900
        }

        // 1. Prefix of the flag body (`--mod` -> `--model`, `--dang` -> `--dangerously-skip-permissions`)
        if longBody.hasPrefix(query) {
            return 850 - longBody.count
        }

        // 2. Prefix of any hyphen-separated segment (`--skip` or `--perm` -> `--dangerously-skip-permissions`)
        let segments = longBody.split(separator: "-")
        if segments.contains(where: { $0.hasPrefix(query) }) {
            return 760 - longBody.count
        }

        // 3. Prefix of any semantic keyword (`--byp` -> keyword "bypass" -> `--dangerously-skip-permissions`)
        if item.keywords.contains(where: { $0.lowercased().hasPrefix(query) }) {
            return 740 - longBody.count
        }

        // 4. Substring in flag body or keywords
        if longBody.contains(query) {
            return 620 - longBody.count
        }
        if item.keywords.contains(where: { $0.lowercased().contains(query) }) {
            return 580 - longBody.count
        }

        // 5. Substring in summary description (only for queries >= 3 chars to avoid noise)
        if query.count >= 3 && item.summary.lowercased().contains(query) {
            return 460 - longBody.count
        }

        // 6. Fuzzy subsequence in flag body (e.g. `dsp` -> `dangerously-skip-permissions`)
        if query.count >= 2 && isSubsequence(query, of: longBody) {
            return 360 - longBody.count
        }

        return nil
    }

    private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
        var idx = needle.startIndex
        for ch in haystack {
            if ch == needle[idx] {
                idx = needle.index(after: idx)
                if idx == needle.endIndex { return true }
            }
        }
        return false
    }

    private static func extractCommandAfterPrompt(_ line: String) -> String? {
        let trimmedLeading = line.drop(while: { $0 == " " || $0 == "\t" })
        guard !trimmedLeading.isEmpty else { return nil }
        let s = String(trimmedLeading)

        // Common prompt markers followed by a space (ordered from most distinctive to general).
        let promptMarkers = ["❯ ", "➜ ", "› ", "λ ", "% ", "$ ", "# "]
        var bestRange: Range<String.Index>?
        for marker in promptMarkers {
            if let range = s.range(of: marker, options: .backwards) {
                let prefix = s[..<range.lowerBound]
                // Avoid matching `$VAR` or `%s` inside an already-started command unless the prefix looks like a prompt.
                if marker == "$ " || marker == "% " || marker == "# " {
                    if prefix.contains(" --") || prefix.contains(" -") {
                        continue
                    }
                }
                if bestRange == nil || range.upperBound > bestRange!.upperBound {
                    bestRange = range
                }
            }
        }

        if let bestRange {
            return String(s[bestRange.upperBound...])
        }

        // Also allow raw command lines with no prompt prefix if the first word is a known CLI
        // (e.g. minimal prompts or wrapped continuation lines).
        let firstWord = s.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let base = (firstWord as NSString).lastPathComponent
        if hasBuiltInCatalog(for: base) {
            return s
        }

        return nil
    }

    private static func lastShellSegment(_ text: String) -> String {
        for sep in ["&&", "||", ";", "|"] {
            if let range = text.range(of: sep, options: .backwards) {
                return String(text[range.upperBound...])
            }
        }
        return text
    }

    private static func tokenizeSimple(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var quote: Character?

        for ch in text {
            if let q = quote {
                if ch == q {
                    quote = nil
                } else {
                    current.append(ch)
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    static func isPlausibleCommandName(_ name: String) -> Bool {
        guard name.count >= 2, name.count <= 32 else { return false }
        return name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") }
    }

    // MARK: - Built-in CLI Catalogs

    private static let agyItems: [CLICompletionItem] = [
        CLICompletionItem(
            insertText: "--dangerously-skip-permissions",
            summary: "Auto-approve all tool permission prompts",
            keywords: ["bypass", "permissions", "skip", "yolo", "auto", "approve", "unsafe", "no-prompt"],
            priority: 100
        ),
        CLICompletionItem(
            insertText: "--continue",
            shortFlag: "-c",
            summary: "Continue the most recent conversation",
            keywords: ["last", "recent", "resume", "prev"],
            priority: 95
        ),
        CLICompletionItem(
            insertText: "--resume",
            shortFlag: "-r",
            summary: "Resume a previous conversation by ID",
            takesValue: true,
            keywords: ["conversation", "continue", "session", "id"],
            priority: 92
        ),
        CLICompletionItem(
            insertText: "--model",
            summary: "Model for the current CLI session",
            takesValue: true,
            keywords: ["llm", "gemini", "claude", "opus", "sonnet"],
            priority: 90
        ),
        CLICompletionItem(
            insertText: "--effort",
            summary: "Reasoning effort (low|medium|high|xhigh|max)",
            takesValue: true,
            valueChoices: ["low", "medium", "high", "xhigh", "max"],
            keywords: ["thinking", "reasoning", "budget"],
            priority: 88
        ),
        CLICompletionItem(
            insertText: "--mode",
            summary: "Execution mode (accept-edits, auto, plan)",
            takesValue: true,
            valueChoices: ["accept-edits", "auto", "plan"],
            keywords: ["plan", "auto", "accept", "edits", "permissions"],
            priority: 86
        ),
        CLICompletionItem(
            insertText: "--print",
            shortFlag: "-p",
            summary: "Run a single prompt non-interactively",
            takesValue: true,
            keywords: ["prompt", "oneshot", "headless", "noninteractive"],
            priority: 84
        ),
        CLICompletionItem(
            insertText: "--add-dir",
            summary: "Add a directory to the workspace",
            takesValue: true,
            keywords: ["workspace", "folder", "path", "dir"],
            priority: 80,
            repeatable: true
        ),
        CLICompletionItem(
            insertText: "--sandbox",
            summary: "Run in a sandbox with terminal restrictions",
            keywords: ["safe", "restrict", "isolate"],
            priority: 76
        ),
        CLICompletionItem(
            insertText: "--remote-control",
            summary: "Create a remote connection on startup",
            keywords: ["mobile", "web", "remote", "rc"],
            priority: 74
        ),
        CLICompletionItem(
            insertText: "--remote-agent",
            summary: "Run conversations using remote agents",
            keywords: ["cloud", "remote"],
            priority: 70
        ),
        CLICompletionItem(
            insertText: "--agent",
            summary: "Agent for the current CLI session",
            takesValue: true,
            keywords: ["persona", "profile"],
            priority: 68
        ),
        CLICompletionItem(
            insertText: "--project",
            summary: "Project ID or name for this session",
            takesValue: true,
            keywords: ["workspace", "repo"],
            priority: 66
        ),
        CLICompletionItem(
            insertText: "--new-project",
            summary: "Create a new project for this session",
            keywords: ["create", "project"],
            priority: 64
        ),
        CLICompletionItem(
            insertText: "--prompt-interactive",
            shortFlag: "-i",
            summary: "Run an initial prompt interactively",
            takesValue: true,
            keywords: ["prompt", "interactive"],
            priority: 62
        ),
        CLICompletionItem(
            insertText: "--conversation",
            summary: "Resume a previous conversation by ID",
            takesValue: true,
            keywords: ["resume", "id", "thread"],
            priority: 60
        ),
        CLICompletionItem(
            insertText: "--output-format",
            summary: "Output format for print mode",
            takesValue: true,
            valueChoices: ["text", "json", "stream-json"],
            keywords: ["json", "stream", "format"],
            priority: 56
        ),
        CLICompletionItem(
            insertText: "--input-format",
            summary: "Input format for print mode",
            takesValue: true,
            valueChoices: ["text", "stream-json"],
            keywords: ["json", "stream", "format"],
            priority: 54
        ),
        CLICompletionItem(
            insertText: "--json-schema",
            summary: "JSON schema for structured output",
            takesValue: true,
            keywords: ["schema", "structured"],
            priority: 52
        ),
        CLICompletionItem(
            insertText: "--settings",
            summary: "Session-only settings JSON or file path",
            takesValue: true,
            keywords: ["config", "json"],
            priority: 50
        ),
        CLICompletionItem(
            insertText: "--disable-slash-commands",
            summary: "Disable slash command and skill expansion",
            keywords: ["skills", "commands"],
            priority: 46
        ),
        CLICompletionItem(
            insertText: "--log-file",
            summary: "Override CLI log file path",
            takesValue: true,
            keywords: ["debug", "logs"],
            priority: 44
        ),
        CLICompletionItem(
            insertText: "--print-timeout",
            summary: "Time limit for print mode",
            takesValue: true,
            keywords: ["timeout"],
            priority: 42
        ),
        CLICompletionItem(insertText: "models", summary: "List available models", kind: .subcommand, priority: 90),
        CLICompletionItem(insertText: "conversations", summary: "Manage saved conversations", kind: .subcommand, keywords: ["list", "clean", "compact"], priority: 85),
        CLICompletionItem(insertText: "mcp", summary: "Manage MCP servers", kind: .subcommand, priority: 84),
        CLICompletionItem(insertText: "plugin", summary: "Manage plugins", kind: .subcommand, keywords: ["plugins"], priority: 82),
        CLICompletionItem(insertText: "usage", summary: "Show account quota usage", kind: .subcommand, priority: 80),
        CLICompletionItem(insertText: "update", summary: "Update Agy CLI", kind: .subcommand, priority: 78),
        CLICompletionItem(insertText: "remote-control", summary: "Manage Remote Control", kind: .subcommand, priority: 76),
        CLICompletionItem(insertText: "agents", summary: "List available agents", kind: .subcommand, priority: 72),
        CLICompletionItem(insertText: "changelog", summary: "Show changelog and release notes", kind: .subcommand, priority: 68),
        CLICompletionItem(insertText: "acp", summary: "Start Agent Client Protocol server", kind: .subcommand, priority: 60)
    ]

    private static let claudeItems: [CLICompletionItem] = [
        CLICompletionItem(
            insertText: "--dangerously-skip-permissions",
            summary: "Bypass all permission checks",
            keywords: ["bypass", "permissions", "skip", "yolo", "auto", "approve", "unsafe"],
            priority: 100
        ),
        CLICompletionItem(
            insertText: "--allow-dangerously-skip-permissions",
            summary: "Enable bypass permissions as an option",
            keywords: ["bypass", "permissions", "skip", "allow"],
            priority: 82
        ),
        CLICompletionItem(
            insertText: "--continue",
            shortFlag: "-c",
            summary: "Continue the most recent conversation",
            keywords: ["last", "recent", "resume"],
            priority: 96
        ),
        CLICompletionItem(
            insertText: "--resume",
            shortFlag: "-r",
            summary: "Resume a conversation by ID or picker",
            takesValue: true,
            keywords: ["session", "continue", "thread"],
            priority: 94
        ),
        CLICompletionItem(
            insertText: "--model",
            summary: "Model for the current session",
            takesValue: true,
            valueChoices: ["opus", "sonnet", "haiku", "default"],
            keywords: ["opus", "sonnet", "haiku"],
            priority: 92
        ),
        CLICompletionItem(
            insertText: "--effort",
            summary: "Effort level for the current session",
            takesValue: true,
            valueChoices: ["low", "medium", "high", "xhigh", "max"],
            keywords: ["thinking", "reasoning"],
            priority: 90
        ),
        CLICompletionItem(
            insertText: "--permission-mode",
            summary: "Permission mode for the session",
            takesValue: true,
            valueChoices: ["default", "acceptEdits", "plan", "bypassPermissions", "dontAsk"],
            keywords: ["bypass", "permissions", "plan", "mode", "accept"],
            priority: 88
        ),
        CLICompletionItem(
            insertText: "--print",
            shortFlag: "-p",
            summary: "Print response and exit",
            takesValue: true,
            keywords: ["headless", "oneshot", "noninteractive"],
            priority: 86
        ),
        CLICompletionItem(
            insertText: "--add-dir",
            summary: "More directories Claude can access",
            takesValue: true,
            keywords: ["workspace", "folder", "dir"],
            priority: 80,
            repeatable: true
        ),
        CLICompletionItem(
            insertText: "--remote-control",
            summary: "Start interactive session with Remote Control",
            keywords: ["mobile", "web", "remote", "rc"],
            priority: 78
        ),
        CLICompletionItem(
            insertText: "--chrome",
            summary: "Turn on Claude in Chrome",
            keywords: ["browser", "web"],
            priority: 76
        ),
        CLICompletionItem(
            insertText: "--tmux",
            summary: "Create a tmux session for worktree",
            keywords: ["worktree", "session"],
            priority: 74
        ),
        CLICompletionItem(
            insertText: "--fork-session",
            summary: "Create a new session ID when resuming",
            keywords: ["branch", "resume", "copy"],
            priority: 72
        ),
        CLICompletionItem(
            insertText: "--agent",
            summary: "Agent for the current session",
            takesValue: true,
            keywords: ["subagent", "persona"],
            priority: 70
        ),
        CLICompletionItem(
            insertText: "--name",
            shortFlag: "-n",
            summary: "Set a display name for this session",
            takesValue: true,
            keywords: ["title", "label"],
            priority: 68
        ),
        CLICompletionItem(
            insertText: "--output-format",
            summary: "Output format for print mode",
            takesValue: true,
            valueChoices: ["text", "json", "stream-json"],
            keywords: ["json", "stream"],
            priority: 64
        ),
        CLICompletionItem(
            insertText: "--mcp-config",
            summary: "Load MCP servers from JSON or file",
            takesValue: true,
            keywords: ["mcp", "servers"],
            priority: 62
        ),
        CLICompletionItem(
            insertText: "--debug",
            shortFlag: "-d",
            summary: "Enable debug mode",
            keywords: ["logs", "verbose"],
            priority: 58
        ),
        CLICompletionItem(
            insertText: "--bare",
            summary: "Minimal mode: skip hooks and plugins",
            keywords: ["minimal", "clean"],
            priority: 56
        ),
        CLICompletionItem(
            insertText: "--system-prompt",
            summary: "System prompt for the session",
            takesValue: true,
            keywords: ["prompt", "instructions"],
            priority: 54
        ),
        CLICompletionItem(
            insertText: "--append-system-prompt",
            summary: "Append text to default system prompt",
            takesValue: true,
            keywords: ["prompt", "instructions"],
            priority: 52
        ),
        CLICompletionItem(
            insertText: "--max-budget-usd",
            summary: "Maximum dollar spend on API calls",
            takesValue: true,
            keywords: ["cost", "limit", "budget"],
            priority: 50
        ),
        CLICompletionItem(
            insertText: "--allowed-tools",
            summary: "List of tool names to allow",
            takesValue: true,
            keywords: ["permissions", "tools"],
            priority: 48
        ),
        CLICompletionItem(
            insertText: "--disallowed-tools",
            summary: "List of tool names to disallow",
            takesValue: true,
            keywords: ["permissions", "tools", "deny"],
            priority: 46
        )
    ]

    private static let codexItems: [CLICompletionItem] = [
        CLICompletionItem(
            insertText: "--dangerously-bypass-approvals-and-sandbox",
            summary: "Bypass all approvals and sandbox checks",
            keywords: ["bypass", "permissions", "yolo", "skip", "full-auto", "approve", "unsafe"],
            priority: 100
        ),
        CLICompletionItem(
            insertText: "--approve-for-me",
            summary: "Auto-approve actions without prompting",
            keywords: ["auto", "approve", "bypass", "permissions"],
            priority: 92
        ),
        CLICompletionItem(
            insertText: "--model",
            shortFlag: "-m",
            summary: "Model the agent should use",
            takesValue: true,
            keywords: ["gpt", "llm"],
            priority: 94
        ),
        CLICompletionItem(
            insertText: "--sandbox",
            shortFlag: "-s",
            summary: "Sandbox policy for shell commands",
            takesValue: true,
            valueChoices: ["read-only", "workspace-write", "danger-full-access"],
            keywords: ["permissions", "access", "write"],
            priority: 90
        ),
        CLICompletionItem(
            insertText: "--ask-for-approval",
            shortFlag: "-a",
            summary: "Approval policy for commands",
            takesValue: true,
            valueChoices: ["untrusted", "on-failure", "on-request", "never"],
            keywords: ["approval", "permissions", "never", "bypass"],
            priority: 88
        ),
        CLICompletionItem(
            insertText: "--config",
            shortFlag: "-c",
            summary: "Override config.toml key=value",
            takesValue: true,
            keywords: ["override", "settings", "effort"],
            priority: 84,
            repeatable: true
        ),
        CLICompletionItem(
            insertText: "--profile",
            shortFlag: "-p",
            summary: "Load named config profile",
            takesValue: true,
            keywords: ["config", "account"],
            priority: 80
        ),
        CLICompletionItem(
            insertText: "--cd",
            shortFlag: "-C",
            summary: "Set working directory",
            takesValue: true,
            keywords: ["dir", "path", "workspace"],
            priority: 78
        ),
        CLICompletionItem(
            insertText: "--add-dir",
            summary: "Add extra writable directory",
            takesValue: true,
            keywords: ["dir", "workspace", "folder"],
            priority: 76,
            repeatable: true
        ),
        CLICompletionItem(
            insertText: "--worktree",
            summary: "Run in an isolated git worktree",
            keywords: ["git", "branch", "isolate"],
            priority: 74
        ),
        CLICompletionItem(
            insertText: "--search",
            summary: "Enable live web search",
            keywords: ["web", "internet"],
            priority: 72
        ),
        CLICompletionItem(
            insertText: "--image",
            shortFlag: "-i",
            summary: "Attach image(s) to initial prompt",
            takesValue: true,
            keywords: ["photo", "screenshot"],
            priority: 70,
            repeatable: true
        ),
        CLICompletionItem(
            insertText: "--no-alt-screen",
            summary: "Disable alternate screen buffer",
            keywords: ["scroll", "screen"],
            priority: 64
        ),
        CLICompletionItem(
            insertText: "--enable",
            summary: "Enable a feature flag",
            takesValue: true,
            keywords: ["feature"],
            priority: 62,
            repeatable: true
        ),
        CLICompletionItem(
            insertText: "--disable",
            summary: "Disable a feature flag",
            takesValue: true,
            keywords: ["feature"],
            priority: 60,
            repeatable: true
        ),
        CLICompletionItem(insertText: "resume", summary: "Resume a previous session", kind: .subcommand, keywords: ["continue", "last"], priority: 95),
        CLICompletionItem(insertText: "exec", summary: "Run Codex non-interactively", kind: .subcommand, keywords: ["print", "oneshot"], priority: 90),
        CLICompletionItem(insertText: "review", summary: "Run an automated code review", kind: .subcommand, priority: 86),
        CLICompletionItem(insertText: "fork", summary: "Fork a previous session", kind: .subcommand, priority: 82),
        CLICompletionItem(insertText: "mcp", summary: "Manage MCP servers", kind: .subcommand, priority: 80),
        CLICompletionItem(insertText: "plugin", summary: "Manage Codex plugins", kind: .subcommand, priority: 78),
        CLICompletionItem(insertText: "doctor", summary: "Diagnose install and auth health", kind: .subcommand, priority: 76),
        CLICompletionItem(insertText: "update", summary: "Update Codex CLI", kind: .subcommand, priority: 74),
        CLICompletionItem(insertText: "login", summary: "Manage login", kind: .subcommand, priority: 72)
    ]

    private static let gitItems: [CLICompletionItem] = [
        CLICompletionItem(insertText: "--stat", summary: "Show diffstat summary", priority: 85),
        CLICompletionItem(insertText: "--staged", summary: "Show staged changes", keywords: ["cached", "index"], priority: 84),
        CLICompletionItem(insertText: "--amend", summary: "Amend previous commit", priority: 82),
        CLICompletionItem(insertText: "--no-verify", summary: "Bypass pre-commit hooks", keywords: ["bypass", "skip", "hooks"], priority: 80),
        CLICompletionItem(insertText: "--force-with-lease", summary: "Safer force push", keywords: ["force", "push"], priority: 78),
        CLICompletionItem(insertText: "--rebase", summary: "Rebase on pull", priority: 76),
        CLICompletionItem(insertText: "--oneline", summary: "Compact one-line log", priority: 74),
        CLICompletionItem(insertText: "--all", shortFlag: "-a", summary: "Include all branches/files", priority: 72),
        CLICompletionItem(insertText: "status", summary: "Show working tree status", kind: .subcommand, priority: 95),
        CLICompletionItem(insertText: "diff", summary: "Show changes", kind: .subcommand, priority: 92),
        CLICompletionItem(insertText: "commit", summary: "Record changes", kind: .subcommand, priority: 90),
        CLICompletionItem(insertText: "checkout", summary: "Switch branches or restore", kind: .subcommand, priority: 88),
        CLICompletionItem(insertText: "switch", summary: "Switch branches", kind: .subcommand, priority: 86),
        CLICompletionItem(insertText: "pull", summary: "Fetch and integrate", kind: .subcommand, priority: 84),
        CLICompletionItem(insertText: "push", summary: "Update remote refs", kind: .subcommand, priority: 82),
        CLICompletionItem(insertText: "stash", summary: "Stash working changes", kind: .subcommand, priority: 80),
        CLICompletionItem(insertText: "log", summary: "Show commit logs", kind: .subcommand, priority: 78),
        CLICompletionItem(insertText: "branch", summary: "List or manage branches", kind: .subcommand, priority: 76),
        CLICompletionItem(insertText: "rebase", summary: "Reapply commits", kind: .subcommand, priority: 74)
    ]

    private static let tmuxItems: [CLICompletionItem] = [
        CLICompletionItem(insertText: "ls", summary: "List tmux sessions", kind: .subcommand, priority: 95),
        CLICompletionItem(insertText: "attach", summary: "Attach to existing session", kind: .subcommand, priority: 92),
        CLICompletionItem(insertText: "new-session", summary: "Create a new session", kind: .subcommand, priority: 90),
        CLICompletionItem(insertText: "kill-session", summary: "Destroy a session", kind: .subcommand, priority: 84),
        CLICompletionItem(insertText: "list-panes", summary: "List panes", kind: .subcommand, priority: 80),
        CLICompletionItem(insertText: "-t", summary: "Target session/window/pane", takesValue: true, priority: 90),
        CLICompletionItem(insertText: "-s", summary: "Session name", takesValue: true, priority: 88),
        CLICompletionItem(insertText: "-A", summary: "Attach if session exists", priority: 86),
        CLICompletionItem(insertText: "-d", summary: "Detach other clients / start detached", priority: 82)
    ]

    private static let ghItems: [CLICompletionItem] = [
        CLICompletionItem(insertText: "pr", summary: "Manage pull requests", kind: .subcommand, priority: 95),
        CLICompletionItem(insertText: "issue", summary: "Manage issues", kind: .subcommand, priority: 90),
        CLICompletionItem(insertText: "repo", summary: "Manage repositories", kind: .subcommand, priority: 88),
        CLICompletionItem(insertText: "run", summary: "View workflow runs", kind: .subcommand, priority: 86),
        CLICompletionItem(insertText: "auth", summary: "Authenticate with GitHub", kind: .subcommand, priority: 84),
        CLICompletionItem(insertText: "--web", shortFlag: "-w", summary: "Open in browser", priority: 85),
        CLICompletionItem(insertText: "--json", summary: "Output JSON fields", takesValue: true, priority: 82),
        CLICompletionItem(insertText: "--draft", shortFlag: "-d", summary: "Mark PR as draft", priority: 78)
    ]

    private static let dockerItems: [CLICompletionItem] = [
        CLICompletionItem(insertText: "ps", summary: "List containers", kind: .subcommand, priority: 95),
        CLICompletionItem(insertText: "logs", summary: "Fetch container logs", kind: .subcommand, priority: 92),
        CLICompletionItem(insertText: "exec", summary: "Run command in container", kind: .subcommand, priority: 90),
        CLICompletionItem(insertText: "compose", summary: "Docker Compose commands", kind: .subcommand, priority: 88),
        CLICompletionItem(insertText: "build", summary: "Build an image", kind: .subcommand, priority: 86),
        CLICompletionItem(insertText: "--follow", shortFlag: "-f", summary: "Follow log output", priority: 85),
        CLICompletionItem(insertText: "--tail", summary: "Number of lines from end", takesValue: true, priority: 82),
        CLICompletionItem(insertText: "--detach", shortFlag: "-d", summary: "Run in background", priority: 80)
    ]

    private static let sshItems: [CLICompletionItem] = [
        CLICompletionItem(insertText: "-i", summary: "Identity file (private key)", takesValue: true, priority: 90),
        CLICompletionItem(insertText: "-p", summary: "Port to connect to", takesValue: true, priority: 88),
        CLICompletionItem(insertText: "-L", summary: "Local port forwarding", takesValue: true, priority: 86),
        CLICompletionItem(insertText: "-R", summary: "Remote port forwarding", takesValue: true, priority: 84),
        CLICompletionItem(insertText: "-t", summary: "Force pseudo-terminal allocation", priority: 82),
        CLICompletionItem(insertText: "-v", summary: "Verbose debug output", priority: 80)
    ]

    private static let rgItems: [CLICompletionItem] = [
        CLICompletionItem(insertText: "--files", summary: "Print files that would be searched", priority: 92),
        CLICompletionItem(insertText: "--ignore-case", shortFlag: "-i", summary: "Case-insensitive search", priority: 90),
        CLICompletionItem(insertText: "--fixed-strings", shortFlag: "-F", summary: "Treat pattern as literal string", priority: 86),
        CLICompletionItem(insertText: "--glob", shortFlag: "-g", summary: "Include/exclude file glob", takesValue: true, priority: 84, repeatable: true),
        CLICompletionItem(insertText: "--hidden", summary: "Search hidden files and dirs", priority: 82),
        CLICompletionItem(insertText: "--context", shortFlag: "-C", summary: "Lines of context around match", takesValue: true, priority: 80)
    ]

    private static let opencodeItems: [CLICompletionItem] = [
        CLICompletionItem(insertText: "--cwd", shortFlag: "-c", summary: "Current working directory", takesValue: true, priority: 94),
        CLICompletionItem(insertText: "--prompt", shortFlag: "-p", summary: "Run a single non-interactive prompt", takesValue: true, priority: 92),
        CLICompletionItem(insertText: "--output-format", shortFlag: "-f", summary: "Output format for non-interactive mode", takesValue: true, valueChoices: ["text", "json"], priority: 88),
        CLICompletionItem(insertText: "--debug", shortFlag: "-d", summary: "Enable debug logging", priority: 84),
        CLICompletionItem(insertText: "--quiet", shortFlag: "-q", summary: "Hide spinner in non-interactive mode", priority: 80),
        CLICompletionItem(insertText: "--version", shortFlag: "-v", summary: "Print OpenCode version", priority: 76),
        CLICompletionItem(insertText: "--help", shortFlag: "-h", summary: "Show help", priority: 72)
    ]
}
