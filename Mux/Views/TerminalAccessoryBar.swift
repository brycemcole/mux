import SwiftUI
import UIKit

@MainActor
private enum MuxHaptics {
    static let light = UIImpactFeedbackGenerator(style: .light)
}

struct TerminalAccessoryBar: View {
    @Binding var ctrlActive: Bool
    @Binding var optActive: Bool
    @Binding var showingCommands: Bool
    @Binding var selectionMode: Bool
    let hapticsEnabled: Bool
    let isUploadingImage: Bool
    let onSendBytes: ([UInt8]) -> Void
    let onPaste: () -> Void
    let onCommandsMenuOpen: () -> Void
    let onOpenComposer: () -> Void
    let onOpenImageUpload: () -> Void
    let onDismissKeyboard: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        tick()
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.1)) {
                            showingCommands.toggle()
                        }
                        if showingCommands { onCommandsMenuOpen() }
                    } label: {
                        Image(systemName: "command")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(
                        showingCommands ? .regular.tint(.accentColor.opacity(0.28)).interactive() : .regular.interactive(),
                        in: .capsule
                    )
                    .accessibilityLabel("Commands")

                    keyButton("Esc") { send([0x1B]) }

                    keyButton("Tab") { send([0x09]) }

                    modifierButton("Ctrl", isActive: ctrlActive) {
                        ctrlActive.toggle()
                        tick()
                    }

                    modifierButton("Opt", isActive: optActive) {
                        optActive.toggle()
                        tick()
                    }

                    keyButton("^C") { send([0x03]) }
                    keyButton("^D") { send([0x04]) }
                    keyButton("^B") { send([0x02]) }
                    keyButton("^V") { send([0x16]) }

                    iconKeyButton("arrow.up", label: "Up") { send([0x1B, 0x5B, 0x41]) }
                    iconKeyButton("arrow.down", label: "Down") { send([0x1B, 0x5B, 0x42]) }
                    iconKeyButton("arrow.left", label: "Left") { send([0x1B, 0x5B, 0x44]) }
                    iconKeyButton("arrow.right", label: "Right") { send([0x1B, 0x5B, 0x43]) }

                    keyButton("/") { sendChar("/") }
                    keyButton("|") { sendChar("|") }
                    keyButton("~") { sendChar("~") }
                    keyButton("-") { sendChar("-") }

                    iconKeyButton("square.and.pencil", label: "Compose Prompt") {
                        tick()
                        onOpenComposer()
                    }

                    Button {
                        tick()
                        onOpenImageUpload()
                    } label: {
                        if isUploadingImage {
                            ProgressView()
                                .controlSize(.small)
                                .frame(width: 38, height: 38)
                        } else {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 38, height: 38)
                        }
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .disabled(isUploadingImage)
                    .accessibilityLabel("Upload Image")

                    iconKeyButton("doc.on.clipboard", label: "Paste") {
                        tick()
                        onPaste()
                    }

                    Button {
                        tick()
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                            selectionMode.toggle()
                        }
                    } label: {
                        Image(systemName: "selection.pin.in.out")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(selectionMode ? Color.accentColor : Color.primary)
                            .frame(width: 38, height: 38)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(
                        selectionMode ? .regular.tint(.accentColor.opacity(0.28)).interactive() : .regular.interactive(),
                        in: .capsule
                    )
                    .accessibilityLabel(selectionMode ? "Exit Text Selection" : "Select Text")
                }
                .padding(.leading, 12)
                .padding(.trailing, 60)
                .padding(.vertical, 8)
            }
        }
        .frame(maxWidth: .infinity)
        .mask {
            HStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 16)
                Color.clear
                    .frame(width: 48)
            }
        }
        .overlay(alignment: .trailing) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        tick()
                        onDismissKeyboard()
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 40, height: 38)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .accessibilityLabel("Dismiss Keyboard")
                }
            }
            .fixedSize()
            .padding(.trailing, 12)
        }
    }

    private func keyButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .medium, design: .monospaced))
                .padding(.horizontal, 12)
                .frame(height: 38)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func iconKeyButton(_ systemName: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 38, height: 38)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel(label)
    }

    private func modifierButton(_ title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                .padding(.horizontal, 12)
                .frame(height: 38)
        }
        .buttonStyle(.plain)
        .glassEffect(
            isActive ? .regular.tint(.accentColor.opacity(0.28)).interactive() : .regular.interactive(),
            in: .capsule
        )
    }

    private func send(_ bytes: [UInt8]) {
        tick()
        onSendBytes(bytes)
    }

    private func sendChar(_ char: String) {
        tick()
        guard let ascii = char.utf8.first else { return }
        if ctrlActive {
            ctrlActive = false
            onSendBytes([ascii & 0x1F])
        } else if optActive {
            optActive = false
            onSendBytes([0x1B, ascii])
        } else {
            onSendBytes([ascii])
        }
    }

    private func tick() {
        guard hapticsEnabled else { return }
        MuxHaptics.light.impactOccurred()
    }
}

struct TerminalCommandPills: View {
    @Binding var isPresented: Bool
    let hapticsEnabled: Bool
    let commands: [TUISlashCommand]
    let optionsFor: (TUISlashCommand) -> [TUICommandOption]
    let onRunCommand: (TUISlashCommand) -> Void
    let onSelectOption: (TUICommandOption) -> Void
    let onOpenCommands: () -> Void

    @State private var expandedCommandID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            GlassEffectContainer(spacing: 6) {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(commands) { item in
                        commandPill(item)
                    }
                    smallPill("All Commands…", tint: false) {
                        isPresented = false
                        onOpenCommands()
                    }
                }
                .padding(.vertical, 16)
                .padding(.trailing, 8)
            }
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.top)
        .frame(maxWidth: 280, maxHeight: 340, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .mask {
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.04),
                .init(color: .black, location: 0.96),
                .init(color: .clear, location: 1)
            ], startPoint: .top, endPoint: .bottom)
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.08), value: expandedCommandID)
    }

    @ViewBuilder
    private func commandPill(_ item: TUISlashCommand) -> some View {
        let options = optionsFor(item)
        let isExpanded = expandedCommandID == item.id
        let current = options.first(where: \.isCurrent)?.title
        VStack(alignment: .leading, spacing: 6) {
            smallPill(item.command, detail: current, chevron: !options.isEmpty, tint: isExpanded) {
                if options.isEmpty {
                    isPresented = false
                    onRunCommand(item)
                } else {
                    expandedCommandID = isExpanded ? nil : item.id
                }
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(options) { option in
                        smallPill(option.title, checked: option.isCurrent, tint: option.isCurrent, mono: false) {
                            isPresented = false
                            onSelectOption(option)
                        }
                    }
                }
                .padding(.leading, 16)
                .transition(.opacity)
            }
        }
    }

    private func smallPill(
        _ title: String,
        detail: String? = nil,
        chevron: Bool = false,
        checked: Bool = false,
        tint: Bool,
        mono: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            tick()
            action()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 13, weight: .medium, design: mono ? .monospaced : .default))
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                if checked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
                if chevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(tint ? .regular.tint(.accentColor.opacity(0.25)).interactive() : .regular.interactive(), in: .capsule)
    }

    private func tick() {
        guard hapticsEnabled else { return }
        MuxHaptics.light.impactOccurred()
    }
}

struct CLISuggestionBar: View {
    let context: CLICompletionContext
    let hapticsEnabled: Bool
    let onSelect: (CLICompletionItem) -> Void
    let onDismiss: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(context.suggestions) { item in
                        Button {
                            if hapticsEnabled { MuxHaptics.light.impactOccurred() }
                            onSelect(item)
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(item.insertText)
                                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.primary)
                                    if let short = item.shortFlag {
                                        Text(short)
                                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text(item.summary)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .frame(height: 38)
                            .contentShape(.capsule)
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 54)
            }
        }
        .frame(maxWidth: .infinity)
        .mask {
            HStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 16)
                Color.clear
                    .frame(width: 42)
            }
        }
        .overlay(alignment: .trailing) {
            Button {
                if hapticsEnabled { MuxHaptics.light.impactOccurred() }
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Dismiss Suggestions")
            .padding(.trailing, 12)
        }
    }
}

struct TerminalSelectionActionBar: View {
    let hasSelection: Bool
    let hapticsEnabled: Bool
    let onCopy: () -> Void
    let onSelectAll: () -> Void
    let onDone: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                if hasSelection {
                    Button {
                        if hapticsEnabled { MuxHaptics.light.impactOccurred() }
                        onCopy()
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.tint(.accentColor.opacity(0.28)).interactive(), in: .capsule)
                } else {
                    Text("Drag to select text")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .glassEffect(.regular, in: .capsule)
                }

                Button {
                    if hapticsEnabled { MuxHaptics.light.impactOccurred() }
                    onSelectAll()
                } label: {
                    Text("Select All")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)

                Button {
                    if hapticsEnabled { MuxHaptics.light.impactOccurred() }
                    onDone()
                } label: {
                    Text("Done")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .padding(.horizontal, 12)
    }
}
