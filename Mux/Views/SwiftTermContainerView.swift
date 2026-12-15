import SwiftUI
import UIKit
import SwiftTerm

struct SwiftTermContainerView: UIViewRepresentable {
    let session: TerminalSession
    let theme: TerminalTheme
    let fontSize: Double
    let useMetalRenderer: Bool
    var topInset: CGFloat = 0
    var leadingSafeInset: CGFloat = 0
    var trailingSafeInset: CGFloat = 0
    @Binding var ctrlActive: Bool
    @Binding var optActive: Bool
    let onFontSizeChange: (Double) -> Void
    let onOpenURL: (URL) -> Void
    let onShortcut: (TerminalShortcutAction) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            session: session,
            ctrlActive: $ctrlActive,
            optActive: $optActive,
            onFontSizeChange: onFontSizeChange,
            onOpenURL: onOpenURL,
            onShortcut: onShortcut
        )
    }

    func makeUIView(context: Context) -> TerminalHostView {
        let host = TerminalHostView(frame: .zero)
        host.backgroundColor = theme.backgroundColor
        host.clipsToBounds = true
        host.leadingSafeInset = leadingSafeInset
        host.trailingSafeInset = trailingSafeInset
        embedTerminalView(into: host, context: context)
        return host
    }

    func updateUIView(_ uiView: TerminalHostView, context: Context) {
        context.coordinator.session = session
        context.coordinator.ctrlActive = $ctrlActive
        context.coordinator.optActive = $optActive
        context.coordinator.onFontSizeChange = onFontSizeChange
        context.coordinator.onOpenURL = onOpenURL
        context.coordinator.onShortcut = onShortcut
        context.coordinator.currentFontSize = fontSize
        context.coordinator.topInset = topInset
        uiView.backgroundColor = theme.backgroundColor
        uiView.leadingSafeInset = leadingSafeInset
        uiView.trailingSafeInset = trailingSafeInset

        let terminalView = session.terminalView
        terminalView.useMetalPreferred = useMetalRenderer
        terminalView.controlModifier = ctrlActive
        terminalView.metaModifier = optActive

        if terminalView.superview !== uiView {
            embedTerminalView(into: uiView, context: context)
        } else {
            terminalView.terminalDelegate = context.coordinator
            wireTerminalCallbacks(terminalView, coordinator: context.coordinator)
            applyAppearanceIfNeeded(to: terminalView, coordinator: context.coordinator)
        }
        uiView.setNeedsLayout()
        context.coordinator.updateTopPadding(for: terminalView)
    }

    static func dismantleUIView(_ uiView: TerminalHostView, coordinator: Coordinator) {
        coordinator.stopMomentum()
    }

    private func embedTerminalView(into host: TerminalHostView, context: Context) {
        let terminalView = session.terminalView
        terminalView.removeFromSuperview()
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        terminalView.terminalDelegate = context.coordinator
        wireTerminalCallbacks(terminalView, coordinator: context.coordinator)

        host.addSubview(terminalView)
        let leading = terminalView.leadingAnchor.constraint(
            equalTo: host.leadingAnchor,
            constant: TerminalHostView.minimumSideInset
        )
        let trailing = terminalView.trailingAnchor.constraint(
            equalTo: host.trailingAnchor,
            constant: -TerminalHostView.minimumSideInset
        )
        let top = terminalView.topAnchor.constraint(equalTo: host.topAnchor, constant: topInset)
        context.coordinator.topConstraint = top
        host.leadingConstraint = leading
        host.trailingConstraint = trailing
        host.terminalView = terminalView
        NSLayoutConstraint.activate([
            leading,
            trailing,
            top,
            terminalView.bottomAnchor.constraint(equalTo: host.bottomAnchor)
        ])
        host.updateHorizontalInsets()
        context.coordinator.topInset = topInset
        context.coordinator.updateTopPadding(for: terminalView)
        terminalView.transform = .identity
        context.coordinator.lastTheme = nil
        context.coordinator.lastFontSize = nil

        applyAppearanceIfNeeded(to: terminalView, coordinator: context.coordinator)
        context.coordinator.currentFontSize = fontSize
        context.coordinator.installWheelGesture(on: terminalView)

        terminalView.gestureRecognizers?
            .filter { $0 is UIPinchGestureRecognizer }
            .forEach { terminalView.removeGestureRecognizer($0) }

        let pinch = UIPinchGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePinch(_:))
        )
        terminalView.addGestureRecognizer(pinch)

        terminalView.useMetalPreferred = useMetalRenderer
        terminalView.controlModifier = ctrlActive
        terminalView.metaModifier = optActive
        terminalView.flushMarkedTextIfNeeded()
        session.syncDimensionsFromView()

        let shouldFocusKeyboard = !session.prefersKeyboardHidden
        DispatchQueue.main.async {
            if shouldFocusKeyboard {
                _ = terminalView.becomeFirstResponder()
            }
            terminalView.forceRedraw()
        }
    }

    private func wireTerminalCallbacks(_ view: MuxTerminalView, coordinator: Coordinator) {
        view.onModifierReset = { ctrl, meta in
            coordinator.ctrlActive.wrappedValue = ctrl
            coordinator.optActive.wrappedValue = meta
        }
        view.onCommandShortcut = { action in
            coordinator.onShortcut(action)
        }
        view.onSelectionChanged = { active in
            coordinator.session.hasActiveTextSelection = active
        }
        view.onCopiedText = { copied in
            coordinator.session.notifyClipboardCopied(copied)
        }
        view.onOpenURL = { url in
            coordinator.onOpenURL(url)
        }
        view.onTouchDown = { [weak coordinator] in
            coordinator?.stopMomentum()
        }
        view.onPasteRequested = { [weak coordinator] in
            coordinator?.session.pasteFromClipboard()
        }
    }

    private func applyAppearanceIfNeeded(to view: MuxTerminalView, coordinator: Coordinator) {
        let clamped = CGFloat(min(max(fontSize, 9.0), 24.0))
        let fontChanged = coordinator.lastFontSize.map { abs($0 - Double(clamped)) > 0.1 } ?? true
        let themeChanged = coordinator.lastTheme != theme
        guard fontChanged || themeChanged else { return }

        if fontChanged {
            view.font = UIFont.monospacedSystemFont(ofSize: clamped, weight: .regular)
            coordinator.lastFontSize = Double(clamped)
        }
        if themeChanged {
            view.nativeBackgroundColor = theme.backgroundColor
            view.nativeForegroundColor = theme.foregroundColor
            view.caretColor = theme.cursorColor
            view.backgroundColor = theme.backgroundColor
            view.keyboardAppearance = theme.isLight ? .light : .dark
            view.indicatorStyle = theme.isLight ? .black : .white
            view.installColors(theme.ansiPalette)
            coordinator.lastTheme = theme
        }
    }

    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate, UIGestureRecognizerDelegate {
        var session: TerminalSession
        var ctrlActive: Binding<Bool>
        var optActive: Binding<Bool>
        var onFontSizeChange: (Double) -> Void
        var onOpenURL: (URL) -> Void
        var onShortcut: (TerminalShortcutAction) -> Void
        var currentFontSize: Double = 13.5
        var lastTheme: TerminalTheme?
        var lastFontSize: Double?
        private var pinchStartFontSize: Double = 13.5

        init(
            session: TerminalSession,
            ctrlActive: Binding<Bool>,
            optActive: Binding<Bool>,
            onFontSizeChange: @escaping (Double) -> Void,
            onOpenURL: @escaping (URL) -> Void,
            onShortcut: @escaping (TerminalShortcutAction) -> Void
        ) {
            self.session = session
            self.ctrlActive = ctrlActive
            self.optActive = optActive
            self.onFontSizeChange = onFontSizeChange
            self.onOpenURL = onOpenURL
            self.onShortcut = onShortcut
        }

        private let wheelDriver = NativeWheelScrollDriver()

        isolated deinit {
            wheelDriver.detach()
        }

        func installWheelGesture(on view: MuxTerminalView) {
            wheelDriver.attach(to: view)
        }

        func stopMomentum() {
            wheelDriver.stopMomentum()
        }

        @objc func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
            switch recognizer.state {
            case .began:
                pinchStartFontSize = currentFontSize
            case .changed:
                let scaled = pinchStartFontSize * Double(recognizer.scale)
                let clamped = min(max((scaled * 2).rounded() / 2, 9.0), 24.0)
                if abs(clamped - currentFontSize) >= 0.5 {
                    currentFontSize = clamped
                    onFontSizeChange(clamped)
                }
            default:
                break
            }
        }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            session.resize(cols: newCols, rows: newRows)
        }

        func setTerminalTitle(source: TerminalView, title: String) {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                session.updateTerminalTitle(trimmed)
            }
        }

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            if let muxView = source as? MuxTerminalView,
               muxView.captureOutgoingBytesIfReplacing(data) {
                return
            }
            session.sendBytes(Array(data))
        }

        func scrolled(source: TerminalView, position: Double) {}

        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            guard let url = URL(string: link),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else { return }
            onOpenURL(url)
        }

        func bell(source: TerminalView) {
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.warning)
        }

        func clipboardCopy(source: TerminalView, content: Data) {
            if let text = String(data: content, encoding: .utf8) {
                UIPasteboard.general.string = text
                let generator = UINotificationFeedbackGenerator()
                generator.notificationOccurred(.success)
                session.notifyClipboardCopied(text)
            }
        }

        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
            updateTopPadding(for: source)
        }

        var topConstraint: NSLayoutConstraint?
        var topInset: CGFloat = 0
    var leadingSafeInset: CGFloat = 0
    var trailingSafeInset: CGFloat = 0

        func updateTopPadding(for view: TerminalView) {
            guard let topConstraint, topInset > 0 else {
                topConstraint?.constant = 0
                return
            }
            let terminal = view.getTerminal()
            let rows = terminal.rows
            guard rows > 2, view.bounds.height > 0 else { return }

            let cannotScroll = !view.canScroll

            let cellHeight = view.bounds.height / CGFloat(rows)
            let padRows = Int((topInset / cellHeight).rounded(.up))

            var trailingBlank = 0
            var row = rows - 2
            while row >= 0,
                  terminal.getLine(row: row)?.translateToString(trimRight: true).isEmpty ?? true {
                trailingBlank += 1
                row -= 1
            }

            let isPadded = topConstraint.constant > 0.5
            let shouldPad: Bool
            if cannotScroll {
                // Full-screen TUIs (tmux/claude/codex/vim) and fresh shells cannot scroll past row 0,
                // so keep them cleared below the floating top bar.
                shouldPad = true
            } else if isPadded {
                shouldPad = trailingBlank > 0
            } else {
                shouldPad = trailingBlank >= padRows * 2 + 1
            }
            let target = shouldPad ? topInset : 0
            guard abs(topConstraint.constant - target) > 0.5 else { return }
            topConstraint.constant = target
            view.superview?.setNeedsLayout()
        }
    }
}

/// Hosts `MuxTerminalView` and balances horizontal insets so the character grid is centered while respecting safe areas.
final class TerminalHostView: UIView {
    weak var terminalView: MuxTerminalView?
    var leadingConstraint: NSLayoutConstraint?
    var trailingConstraint: NSLayoutConstraint?
    var leadingSafeInset: CGFloat = 0 { didSet { if oldValue != leadingSafeInset { setNeedsLayout() } } }
    var trailingSafeInset: CGFloat = 0 { didSet { if oldValue != trailingSafeInset { setNeedsLayout() } } }
    static let minimumSideInset: CGFloat = 4

    override func layoutSubviews() {
        updateHorizontalInsets()
        super.layoutSubviews()
    }

    func updateHorizontalInsets() {
        guard let tv = terminalView, let leadingConstraint, let trailingConstraint, bounds.width > 0 else { return }
        let scale = max(window?.screen.scale ?? traitCollection.displayScale, 1)
        let cell = max(tv.exactCellSize.width, 1)
        let left = max(Self.minimumSideInset, leadingSafeInset)
        let right = max(Self.minimumSideInset, trailingSafeInset)
        let available = max(bounds.width - left - right, cell)
        let cols = max(1, floor(available / cell))
        let extra = max(0, available - cols * cell)
        let extraLeading = floor((extra / 2) * scale) / scale
        let lead = left + extraLeading
        let trail = right + (extra - extraLeading)
        if abs(leadingConstraint.constant - lead) > 0.01 { leadingConstraint.constant = lead }
        if abs(trailingConstraint.constant + trail) > 0.01 { trailingConstraint.constant = -trail }
    }
}
