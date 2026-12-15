import ActivityKit
import SwiftUI
import WidgetKit

@main
struct MuxActivityBundle: WidgetBundle {
    var body: some Widget {
        MuxLiveActivity()
    }
}

struct MuxLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TerminalActivityAttributes.self) { context in
            LockScreenLiveActivityView(context: context)
                .activityBackgroundTint(.black.opacity(0.65))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "mux://session/\(context.attributes.sessionID)"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: iconFor(context.state, deviceIcon: context.attributes.deviceIcon))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(tintFor(context.state.phase))
                        Text(context.attributes.deviceName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .padding(.leading, 4)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    Group {
                        if shouldShowTimer(for: context) {
                            Text(context.state.phaseStartedAt, style: .timer)
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(tintFor(context.state.phase))
                                .frame(minWidth: 36, alignment: .trailing)
                        } else {
                            Text(context.state.phase.badgeText)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(tintFor(context.state.phase))
                        }
                    }
                    .padding(.trailing, 4)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.state.headline)
                            .font(context.state.phase == .runningCommand ? .subheadline.monospaced() : .subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if !context.state.detail.isEmpty && context.state.detail != context.state.headline {
                            Text(context.state.detail)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Image(systemName: iconFor(context.state, deviceIcon: context.attributes.deviceIcon))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tintFor(context.state.phase))
                    .padding(.leading, 4)
            } compactTrailing: {
                if shouldShowTimer(for: context) {
                    Text(context.state.phaseStartedAt, style: .timer)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(tintFor(context.state.phase))
                        .frame(maxWidth: 42)
                } else {
                    Text(context.state.phase.badgeText)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tintFor(context.state.phase))
                }
            } minimal: {
                Image(systemName: iconFor(context.state, deviceIcon: context.attributes.deviceIcon))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tintFor(context.state.phase))
            }
            .keylineTint(tintFor(context.state.phase))
            .widgetURL(URL(string: "mux://session/\(context.attributes.sessionID)"))
        }
    }

    private func shouldShowTimer(for context: ActivityViewContext<TerminalActivityAttributes>) -> Bool {
        guard !context.isStale else { return false }
        switch context.state.phase {
        case .waitingForAgent, .runningCommand:
            return true
        case .connecting, .readyForInput, .disconnected:
            return false
        }
    }

    private func iconFor(_ state: TerminalActivityAttributes.ContentState, deviceIcon: String) -> String {
        if state.phase == .readyForInput {
            return "checkmark.circle.fill"
        }
        if let agent = state.agentName?.lowercased() {
            if agent.contains("claude") { return "text.bubble.fill" }
            if agent.contains("codex") { return "chevron.left.forwardslash.chevron.right" }
            if agent.contains("agy") { return "command" }
            if agent.contains("opencode") { return "curlybraces" }
        }
        if state.phase == .disconnected {
            return state.phase.systemImage
        }
        return deviceIcon.isEmpty ? state.phase.systemImage : deviceIcon
    }

    private func tintFor(_ phase: TerminalActivityPhase) -> Color {
        switch phase {
        case .connecting: .orange
        case .waitingForAgent: .cyan
        case .runningCommand: .blue
        case .readyForInput: .green
        case .disconnected: .red
        }
    }
}

private struct LockScreenLiveActivityView: View {
    let context: ActivityViewContext<TerminalActivityAttributes>

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: iconName)
                .font(.title3.weight(.semibold))
                .foregroundStyle(phaseTint)
                .frame(width: 40, height: 40)
                .background(phaseTint.opacity(0.18), in: .circle)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(context.attributes.deviceName)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !context.attributes.host.isEmpty {
                        Text("· \(context.attributes.host)")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                Text(context.state.headline)
                    .font(context.state.phase == .runningCommand ? .subheadline.monospaced() : .subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !context.state.detail.isEmpty && context.state.detail != context.state.headline {
                    Text(context.state.detail)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 8)

            if shouldShowTimer {
                Text(context.state.phaseStartedAt, style: .timer)
                    .font(.subheadline.monospacedDigit().weight(.medium))
                    .foregroundStyle(phaseTint)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 56, alignment: .trailing)
            } else {
                Text(context.state.phase.badgeText)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(phaseTint)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var shouldShowTimer: Bool {
        guard !context.isStale else { return false }
        switch context.state.phase {
        case .waitingForAgent, .runningCommand:
            return true
        case .connecting, .readyForInput, .disconnected:
            return false
        }
    }

    private var iconName: String {
        if context.state.phase == .readyForInput {
            return "checkmark.circle.fill"
        }
        if let agent = context.state.agentName?.lowercased() {
            if agent.contains("claude") { return "text.bubble.fill" }
            if agent.contains("codex") { return "chevron.left.forwardslash.chevron.right" }
            if agent.contains("agy") { return "command" }
            if agent.contains("opencode") { return "curlybraces" }
        }
        if context.state.phase == .disconnected {
            return context.state.phase.systemImage
        }
        return context.attributes.deviceIcon.isEmpty ? context.state.phase.systemImage : context.attributes.deviceIcon
    }

    private var phaseTint: Color {
        switch context.state.phase {
        case .connecting: .orange
        case .waitingForAgent: .cyan
        case .runningCommand: .blue
        case .readyForInput: .green
        case .disconnected: .red
        }
    }
}
