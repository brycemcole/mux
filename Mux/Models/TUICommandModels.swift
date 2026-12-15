import Foundation

enum TUIToolKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude
    case codex
    case agy
    case opencode
    case unknown

    var id: String { rawValue }

    static var selectableCases: [TUIToolKind] {
        [.claude, .codex, .agy, .opencode]
    }

    var title: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex CLI"
        case .agy: "Agy CLI"
        case .opencode: "OpenCode"
        case .unknown: "Terminal TUI"
        }
    }

    var shortTitle: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .agy: "Agy"
        case .opencode: "OpenCode"
        case .unknown: "TUI"
        }
    }

    var systemImage: String {
        switch self {
        case .claude: "text.bubble"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .agy: "command"
        case .opencode: "curlybraces"
        case .unknown: "terminal"
        }
    }

    var supportsDirectEffortCommand: Bool {
        self == .claude
    }

    var skillPrefix: String {
        switch self {
        case .codex: "$"
        case .claude, .agy, .opencode, .unknown: "/"
        }
    }
}

struct TUIEffortOption: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let name: String
    let badge: String?
    let description: String?

    init(id: String, name: String? = nil, badge: String? = nil, description: String? = nil) {
        self.id = id
        self.name = name ?? Self.displayName(for: id)
        self.badge = badge
        self.description = description
    }

    static func displayName(for raw: String) -> String {
        switch raw.lowercased() {
        case "low": "Low"
        case "medium": "Medium"
        case "high": "High"
        case "xhigh": "Extra"
        case "max": "Max"
        case "ultra": "Ultra"
        case "auto": "Auto"
        case "none", "off": "Off"
        default: raw.capitalized
        }
    }

    static let defaultClaudeEfforts: [TUIEffortOption] = [
        TUIEffortOption(id: "low", name: "Low"),
        TUIEffortOption(id: "medium", name: "Medium"),
        TUIEffortOption(id: "high", name: "High"),
        TUIEffortOption(id: "xhigh", name: "Extra"),
        TUIEffortOption(id: "max", name: "Max")
    ]

    static let defaultCodexEfforts: [TUIEffortOption] = [
        TUIEffortOption(id: "low", name: "Low"),
        TUIEffortOption(id: "medium", name: "Medium"),
        TUIEffortOption(id: "high", name: "High"),
        TUIEffortOption(id: "xhigh", name: "Extra")
    ]
}

enum TUIModelSection: String, Codable, Hashable, Sendable {
    case main
    case overflow
    case gateway
}

struct TUIModelOption: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let displayName: String
    let shortName: String?
    let description: String?
    let section: TUIModelSection
    let defaultEffort: String?
    let effortOptions: [TUIEffortOption]

    init(
        id: String,
        displayName: String,
        shortName: String? = nil,
        description: String? = nil,
        section: TUIModelSection = .main,
        defaultEffort: String? = nil,
        effortOptions: [TUIEffortOption] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.shortName = shortName
        self.description = description
        self.section = section
        self.defaultEffort = defaultEffort
        self.effortOptions = effortOptions
    }
}

enum TUICommandCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case model = "Model & Reasoning"
    case session = "Session & Context"
    case mode = "Mode & Permissions"
    case tools = "Code & Tools"
    case custom = "Discovered Commands & Skills"

    var id: String { rawValue }
}

struct TUISlashCommand: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let command: String
    let title: String
    let description: String
    let category: TUICommandCategory
    let systemImage: String
    let sendsImmediately: Bool

    init(
        id: String? = nil,
        command: String,
        title: String,
        description: String,
        category: TUICommandCategory,
        systemImage: String,
        sendsImmediately: Bool = true
    ) {
        self.id = id ?? command
        self.command = command
        self.title = title
        self.description = description
        self.category = category
        self.systemImage = systemImage
        self.sendsImmediately = sendsImmediately
    }
}

struct TUICommandOption: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let isCurrent: Bool
    let commands: [String]
    let toast: String
}

struct TUICurrentState: Codable, Hashable, Sendable {
    var model: String?
    var effort: String?
    var mode: String?
    var approvalPolicy: String?
    var sandboxMode: String?
    var alwaysThinking: Bool?

    var hasAnyValue: Bool {
        model != nil || effort != nil || mode != nil || approvalPolicy != nil || sandboxMode != nil
    }
}

struct TUIDiscoveryResult: Sendable {
    var detectedTool: TUIToolKind
    var paneCommand: String?
    var panePath: String?
    var currentState: TUICurrentState
    var models: [TUIModelOption]
    var effortOptions: [TUIEffortOption]
    var discoveredCommands: [TUISlashCommand]
    var discoveredSkills: [TUISlashCommand]
    var sourceSummary: String?
    var discoveredAt: Date = Date()

    func activeModelOption() -> TUIModelOption? {
        guard let current = currentState.model?.trimmingCharacters(in: .whitespacesAndNewlines),
              !current.isEmpty
        else { return nil }

        let lowered = current.lowercased()
        if let exact = models.first(where: {
            $0.id.lowercased() == lowered || $0.displayName.lowercased() == lowered
        }) {
            return exact
        }
        return models.first(where: {
            $0.id.lowercased().contains(lowered) || $0.displayName.lowercased().contains(lowered)
        })
    }

    func effectiveEffortOptions(for model: TUIModelOption?, tool: TUIToolKind) -> [TUIEffortOption] {
        if let model, !model.effortOptions.isEmpty {
            return model.effortOptions
        }
        if !effortOptions.isEmpty {
            return effortOptions
        }
        switch tool {
        case .claude: return TUIEffortOption.defaultClaudeEfforts
        case .codex: return TUIEffortOption.defaultCodexEfforts
        case .agy, .opencode, .unknown: return []
        }
    }
}

enum TUICommandCatalog {
    static func builtInCommands(for tool: TUIToolKind) -> [TUISlashCommand] {
        switch tool {
        case .claude:
            return claudeCommands
        case .codex:
            return codexCommands
        case .agy:
            return agyCommands
        case .opencode:
            return opencodeCommands
        case .unknown:
            return genericCommands
        }
    }

    static func fallbackModels(for tool: TUIToolKind) -> [TUIModelOption] {
        switch tool {
        case .claude:
            return [
                TUIModelOption(
                    id: "opus",
                    displayName: "Opus",
                    description: "Most capable for complex reasoning",
                    section: .main,
                    defaultEffort: "medium",
                    effortOptions: TUIEffortOption.defaultClaudeEfforts
                ),
                TUIModelOption(
                    id: "sonnet",
                    displayName: "Sonnet",
                    description: "Balanced speed and capability",
                    section: .main,
                    defaultEffort: "medium",
                    effortOptions: TUIEffortOption.defaultClaudeEfforts
                ),
                TUIModelOption(
                    id: "haiku",
                    displayName: "Haiku",
                    description: "Fastest for lightweight tasks",
                    section: .main,
                    defaultEffort: "low",
                    effortOptions: TUIEffortOption.defaultClaudeEfforts
                ),
                TUIModelOption(
                    id: "default",
                    displayName: "Default",
                    description: "Use Claude Code's recommended model",
                    section: .overflow,
                    defaultEffort: "medium",
                    effortOptions: TUIEffortOption.defaultClaudeEfforts
                )
            ]
        case .codex, .agy, .opencode, .unknown:
            return []
        }
    }

    private static let claudeCommands: [TUISlashCommand] = [
        TUISlashCommand(command: "/model", title: "Model Picker", description: "Open Claude's interactive model selector", category: .model, systemImage: "cpu"),
        TUISlashCommand(command: "/effort", title: "Effort Level", description: "Adjust reasoning effort level", category: .model, systemImage: "gauge.with.dots.needle.67percent", sendsImmediately: false),
        TUISlashCommand(command: "/fast", title: "Fast Mode", description: "Toggle faster response mode", category: .model, systemImage: "bolt"),

        TUISlashCommand(command: "/compact", title: "Compact Context", description: "Summarize conversation to free context", category: .session, systemImage: "arrow.down.right.and.arrow.up.left"),
        TUISlashCommand(command: "/clear", title: "Clear Conversation", description: "Reset conversation history", category: .session, systemImage: "trash"),
        TUISlashCommand(command: "/context", title: "Context Usage", description: "Inspect current context window breakdown", category: .session, systemImage: "chart.pie"),
        TUISlashCommand(command: "/cost", title: "Session Cost", description: "Show token and cost usage", category: .session, systemImage: "dollarsign.circle"),
        TUISlashCommand(command: "/resume", title: "Resume Session", description: "Switch to a previous conversation", category: .session, systemImage: "clock.arrow.circlepath"),
        TUISlashCommand(command: "/rewind", title: "Rewind", description: "Rewind conversation or file changes", category: .session, systemImage: "backward.end"),
        TUISlashCommand(command: "/status", title: "Status", description: "Show model, account, and session status", category: .session, systemImage: "info.circle"),

        TUISlashCommand(command: "/plan", title: "Plan Mode", description: "Switch to planning before editing", category: .mode, systemImage: "list.bullet.clipboard"),
        TUISlashCommand(command: "/permissions", title: "Permissions", description: "View or update tool permissions", category: .mode, systemImage: "shield"),
        TUISlashCommand(command: "/config", title: "Settings", description: "Open Claude Code settings", category: .mode, systemImage: "slider.horizontal.3"),

        TUISlashCommand(command: "/diff", title: "Diff", description: "View current git diff", category: .tools, systemImage: "doc.text.magnifyingglass"),
        TUISlashCommand(command: "/review", title: "Review", description: "Request a code review", category: .tools, systemImage: "checkmark.seal"),
        TUISlashCommand(command: "/mcp", title: "MCP Servers", description: "Manage connected MCP servers", category: .tools, systemImage: "puzzlepiece.extension"),
        TUISlashCommand(command: "/memory", title: "Memory", description: "Edit CLAUDE.md memory files", category: .tools, systemImage: "book"),
        TUISlashCommand(command: "/hooks", title: "Hooks", description: "Inspect or edit lifecycle hooks", category: .tools, systemImage: "link"),
        TUISlashCommand(command: "/doctor", title: "Doctor", description: "Check installation and auth health", category: .tools, systemImage: "stethoscope"),
        TUISlashCommand(command: "/help", title: "Help", description: "List all available slash commands", category: .tools, systemImage: "questionmark.circle")
    ]

    private static let codexCommands: [TUISlashCommand] = [
        TUISlashCommand(command: "/model", title: "Model & Effort", description: "Open Codex's interactive model and effort picker", category: .model, systemImage: "cpu"),
        TUISlashCommand(command: "/fast", title: "Fast Mode", description: "Toggle fast mode", category: .model, systemImage: "bolt"),

        TUISlashCommand(command: "/compact", title: "Compact Context", description: "Summarize conversation to free context", category: .session, systemImage: "arrow.down.right.and.arrow.up.left"),
        TUISlashCommand(command: "/new", title: "New Thread", description: "Start a fresh conversation", category: .session, systemImage: "plus.bubble"),
        TUISlashCommand(command: "/resume", title: "Resume Thread", description: "Pick a previous session to continue", category: .session, systemImage: "clock.arrow.circlepath"),
        TUISlashCommand(command: "/status", title: "Status", description: "Show model, sandbox, and token usage", category: .session, systemImage: "info.circle"),

        TUISlashCommand(command: "/permissions", title: "Permissions", description: "Change approval policy and sandbox mode", category: .mode, systemImage: "shield"),
        TUISlashCommand(command: "/personality", title: "Personality", description: "Adjust response tone and verbosity", category: .mode, systemImage: "person.wave.2"),

        TUISlashCommand(command: "/diff", title: "Git Diff", description: "Inspect working tree changes", category: .tools, systemImage: "doc.text.magnifyingglass"),
        TUISlashCommand(command: "/review", title: "Review Changes", description: "Run an automated code review", category: .tools, systemImage: "checkmark.seal"),
        TUISlashCommand(command: "/mcp", title: "MCP Tools", description: "List configured MCP servers", category: .tools, systemImage: "puzzlepiece.extension"),
        TUISlashCommand(command: "/skills", title: "Skills", description: "Browse available skills", category: .tools, systemImage: "wrench.and.screwdriver"),
        TUISlashCommand(command: "/init", title: "Init AGENTS.md", description: "Generate repository instructions", category: .tools, systemImage: "doc.badge.plus"),
        TUISlashCommand(command: "/help", title: "Help", description: "Show all Codex slash commands", category: .tools, systemImage: "questionmark.circle")
    ]

    private static let agyCommands: [TUISlashCommand] = [
        TUISlashCommand(command: "/model", title: "Model Picker", description: "Switch active model and effort", category: .model, systemImage: "cpu"),
        TUISlashCommand(command: "/boost", title: "Boost", description: "Deep thinking, planning, and rigorous verification", category: .model, systemImage: "bolt"),

        TUISlashCommand(command: "/compact", title: "Compact Context", description: "Summarize conversation to free context", category: .session, systemImage: "arrow.down.right.and.arrow.up.left"),
        TUISlashCommand(command: "/clear", title: "Clear Conversation", description: "Reset conversation history", category: .session, systemImage: "trash"),
        TUISlashCommand(command: "/new", title: "New Conversation", description: "Start a fresh conversation", category: .session, systemImage: "plus.bubble"),
        TUISlashCommand(command: "/resume", title: "Resume", description: "Pick a previous conversation to continue", category: .session, systemImage: "clock.arrow.circlepath"),
        TUISlashCommand(command: "/status", title: "Status", description: "Show active session status", category: .session, systemImage: "info.circle"),
        TUISlashCommand(command: "/usage", title: "Usage", description: "Show quota and token usage", category: .session, systemImage: "chart.bar"),
        TUISlashCommand(command: "/exit", title: "Exit", description: "Quit the Agy CLI", category: .session, systemImage: "rectangle.portrait.and.arrow.right"),
        TUISlashCommand(command: "/goal", title: "Goal Mode", description: "Run thoroughly until the goal is achieved", category: .session, systemImage: "target", sendsImmediately: false),
        TUISlashCommand(command: "/schedule", title: "Schedule", description: "Set a timer or recurring schedule", category: .session, systemImage: "calendar.badge.clock", sendsImmediately: false),

        TUISlashCommand(command: "/plan", title: "Plan", description: "Plan step-by-step before executing", category: .mode, systemImage: "list.bullet.clipboard"),
        TUISlashCommand(command: "/grill-me", title: "Grill Me", description: "Interactive interview to resolve design decisions", category: .mode, systemImage: "questionmark.bubble"),
        TUISlashCommand(command: "/permissions", title: "Permissions", description: "View or change tool permissions", category: .mode, systemImage: "shield"),
        TUISlashCommand(command: "/teamwork", title: "Teamwork", description: "Coordinate autonomous agents together", category: .mode, systemImage: "person.3"),
        TUISlashCommand(command: "/swarm", title: "Swarm", description: "Start a multi-agent swarm", category: .mode, systemImage: "square.grid.3x3"),

        TUISlashCommand(command: "/browser", title: "Browser", description: "Web browsing and interaction mode", category: .tools, systemImage: "safari"),
        TUISlashCommand(command: "/learn", title: "Learn", description: "Persist behavior or setup for future tasks", category: .tools, systemImage: "book"),
        TUISlashCommand(command: "/help", title: "Help", description: "List available commands", category: .tools, systemImage: "questionmark.circle")
    ]

    private static let opencodeCommands: [TUISlashCommand] = [
        TUISlashCommand(command: "/models", title: "Model Picker", description: "Switch active provider and model", category: .model, systemImage: "cpu"),

        TUISlashCommand(command: "/new", title: "New Session", description: "Start a fresh OpenCode session", category: .session, systemImage: "plus.bubble"),
        TUISlashCommand(command: "/sessions", title: "Sessions", description: "Switch to a previous session", category: .session, systemImage: "clock.arrow.circlepath"),
        TUISlashCommand(command: "/compact", title: "Compact", description: "Summarize session to free context", category: .session, systemImage: "arrow.down.right.and.arrow.up.left"),
        TUISlashCommand(command: "/clear", title: "Clear", description: "Clear current session", category: .session, systemImage: "trash"),
        TUISlashCommand(command: "/undo", title: "Undo", description: "Undo the last message and file changes", category: .session, systemImage: "arrow.uturn.backward"),
        TUISlashCommand(command: "/redo", title: "Redo", description: "Redo a previously undone change", category: .session, systemImage: "arrow.uturn.forward"),
        TUISlashCommand(command: "/share", title: "Share", description: "Share the current session", category: .session, systemImage: "square.and.arrow.up"),
        TUISlashCommand(command: "/exit", title: "Exit", description: "Quit OpenCode", category: .session, systemImage: "rectangle.portrait.and.arrow.right"),

        TUISlashCommand(command: "/themes", title: "Themes", description: "Change OpenCode color theme", category: .mode, systemImage: "paintpalette"),

        TUISlashCommand(command: "/init", title: "Init AGENTS.md", description: "Create or update AGENTS.md instructions", category: .tools, systemImage: "doc.badge.plus"),
        TUISlashCommand(command: "/help", title: "Help", description: "Show OpenCode commands and keybindings", category: .tools, systemImage: "questionmark.circle")
    ]

    private static let genericCommands: [TUISlashCommand] = [
        TUISlashCommand(command: "/model", title: "Model", description: "Switch active model", category: .model, systemImage: "cpu"),
        TUISlashCommand(command: "/effort", title: "Effort", description: "Adjust reasoning effort", category: .model, systemImage: "gauge.with.dots.needle.67percent", sendsImmediately: false),
        TUISlashCommand(command: "/compact", title: "Compact", description: "Compact conversation context", category: .session, systemImage: "arrow.down.right.and.arrow.up.left"),
        TUISlashCommand(command: "/clear", title: "Clear", description: "Clear current conversation", category: .session, systemImage: "trash"),
        TUISlashCommand(command: "/status", title: "Status", description: "Show current status", category: .session, systemImage: "info.circle"),
        TUISlashCommand(command: "/diff", title: "Diff", description: "Show git diff", category: .tools, systemImage: "doc.text.magnifyingglass"),
        TUISlashCommand(command: "/help", title: "Help", description: "Show available commands", category: .tools, systemImage: "questionmark.circle")
    ]
}
