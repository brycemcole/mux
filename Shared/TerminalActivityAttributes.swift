import ActivityKit
import Foundation

nonisolated enum TerminalActivityPhase: String, Codable, Hashable, Sendable {
    case connecting
    case waitingForAgent
    case runningCommand
    case readyForInput
    case disconnected

    var isBusy: Bool {
        switch self {
        case .connecting, .waitingForAgent, .runningCommand:
            true
        case .readyForInput, .disconnected:
            false
        }
    }

    var badgeText: String {
        switch self {
        case .connecting: "Connecting"
        case .waitingForAgent: "Working"
        case .runningCommand: "Running"
        case .readyForInput: "Ready"
        case .disconnected: "Offline"
        }
    }

    var systemImage: String {
        switch self {
        case .connecting: "network"
        case .waitingForAgent: "ellipsis.bubble.fill"
        case .runningCommand: "terminal.fill"
        case .readyForInput: "checkmark.circle.fill"
        case .disconnected: "wifi.slash"
        }
    }
}

nonisolated struct TerminalActivityAttributes: ActivityAttributes {
    public nonisolated struct ContentState: Codable, Hashable, Sendable {
        var phase: TerminalActivityPhase
        var agentName: String?
        var headline: String
        var detail: String
        var phaseStartedAt: Date
    }

    var sessionID: String
    var deviceName: String
    var host: String
    var deviceIcon: String
}
