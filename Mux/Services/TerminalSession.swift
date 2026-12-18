import Foundation
import Observation
import os
@preconcurrency import Citadel
import NIO
@preconcurrency import NIOSSH
import SwiftTerm
import UIKit

enum SessionState: Equatable {
    case idle
    case connecting
    case connected
    case disconnected(String?)

    var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    var statusLabel: String {
        switch self {
        case .idle: "Idle"
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .disconnected: "Disconnected"
        }
    }
}

final class MuxTerminalView: TerminalView, UIEditMenuInteractionDelegate {
    @objc public var inlinePredictionType: UITextInlinePredictionType = .no

    var useMetalPreferred: Bool = true {
        didSet {
            applyMetalPreferenceIfPossible()
        }
    }

    var onModifierReset: ((Bool, Bool) -> Void)?
    var onCommandShortcut: ((TerminalShortcutAction) -> Void)?
    var onSelectionChanged: ((Bool) -> Void)?
    var onCopiedText: ((String) -> Void)?
    var onOpenURL: ((URL) -> Void)?
    var onTouchDown: (() -> Void)?
    var onPasteRequested: (() -> Void)?

    var isSelectionMode: Bool = false {
        didSet {
            allowMouseReporting = !isSelectionMode && !hasActiveSelection
            if !isSelectionMode && hasActiveSelection {
                clearTextSelection()
            }
        }
    }

    var isDraggingSelectionHandle: Bool {
        selectionOverlay.isDraggingHandle
    }

    var exactCellSize: CGSize {
        let ctFont = font as CTFont
        let ascent = CTFontGetAscent(ctFont)
        let descent = CTFontGetDescent(ctFont)
        let leading = CTFontGetLeading(ctFont)
        let rawHeight = ceil((ascent + descent + leading) * lineSpacing)
        let rawWidth = ("W" as NSString).size(withAttributes: [.font: font]).width
        let scale = max(window?.screen.scale ?? traitCollection.displayScale, 1)
        let snappedWidth = max(1, (rawWidth * scale).rounded() / scale)
        let snappedHeight = max(1, min(ceil(rawHeight * scale) / scale, 8192))
        return CGSize(width: snappedWidth, height: snappedHeight)
    }

    private var modifierObservers: [NSObjectProtocol] = []
    private var longPressAnchor: Position?
    private var lastHapticCell: Position?
    private var muxSelectionDelegate: MuxSelectionGestureDelegate?
    private let selectionOverlay = MuxSelectionOverlayView(frame: .zero)
    private var editMenuInteraction: UIEditMenuInteraction?
    private var edgeScrollLink: CADisplayLink?
    private var edgeScrollProxy: EdgeScrollDisplayLinkProxy?
    private var edgeScrollVelocity: CGFloat = 0
    private var activeDragEdge: MuxSelectionHandleView.Edge?
    private var lastHandleDragLocationInBounds: CGPoint = .zero
    private let selectionImpact = UIImpactFeedbackGenerator(style: .medium)
    private let selectionTick = UISelectionFeedbackGenerator()
    private var isReplacingTextRange: Bool = false
    private var capturedReplaceBytes: [UInt8] = []
    private var wasDictationInputMode: Bool = false
    private var editMenuAnchorPoint: CGPoint?
    private let markedTextPill = UIView()
    private let markedTextLabel = UILabel()
    private static var didInstallTextInputHooks: Bool = false

    private final class EdgeScrollDisplayLinkProxy: NSObject {
        weak var view: MuxTerminalView?
        init(view: MuxTerminalView) { self.view = view }
        @objc func step(_ link: CADisplayLink) {
            Task { @MainActor [weak self] in
                self?.view?.stepEdgeAutoScroll()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureDefaults()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureDefaults()
    }

    isolated deinit {
        edgeScrollLink?.invalidate()
        for observer in modifierObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func configureDefaults() {
        Self.installTextInputHooksIfNeeded()
        optionAsMetaKey = true
        notifyUpdateChanges = true
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        inputAccessoryView = nil
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .normal
        showsVerticalScrollIndicator = true
        delegate = self

        let ctrlObs = NotificationCenter.default.addObserver(
            forName: .terminalViewControlModifierReset,
            object: self,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onModifierReset?(self.controlModifier, self.metaModifier)
            }
        }
        let metaObs = NotificationCenter.default.addObserver(
            forName: .terminalViewMetaModifierReset,
            object: self,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.onModifierReset?(self.controlModifier, self.metaModifier)
            }
        }
        let inputModeObs = NotificationCenter.default.addObserver(
            forName: UITextInputMode.currentInputModeDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleInputModeDidChange()
            }
        }
        modifierObservers = [ctrlObs, metaObs, inputModeObs]

        setupMarkedTextPill()
        setupSelectionOverlayAndMenu()
        installSelectionGestures()
    }

    private func setupMarkedTextPill() {
        markedTextPill.isHidden = true
        markedTextPill.isUserInteractionEnabled = false
        markedTextPill.backgroundColor = UIColor.secondarySystemBackground.withAlphaComponent(0.92)
        markedTextPill.layer.cornerRadius = 10
        markedTextPill.layer.cornerCurve = .continuous
        markedTextPill.layer.borderWidth = 0.5
        markedTextPill.layer.borderColor = UIColor.separator.withAlphaComponent(0.5).cgColor
        markedTextPill.layer.shadowColor = UIColor.black.cgColor
        markedTextPill.layer.shadowOpacity = 0.16
        markedTextPill.layer.shadowRadius = 8
        markedTextPill.layer.shadowOffset = CGSize(width: 0, height: 2)

        markedTextLabel.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        markedTextLabel.textColor = .label
        markedTextLabel.numberOfLines = 2
        markedTextLabel.lineBreakMode = .byTruncatingHead
        markedTextPill.addSubview(markedTextLabel)
        addSubview(markedTextPill)
    }

    private func handleInputModeDidChange() {
        let isDictating = textInputMode?.primaryLanguage == "dictation"
        if wasDictationInputMode && !isDictating {
            flushMarkedTextIfNeeded()
            updateMarkedTextPill()
        }
        wasDictationInputMode = isDictating
    }

    func terminalCursorRect() -> CGRect {
        let terminal = getTerminal()
        let cursor = terminal.getCursorLocation()
        let cell = exactCellSize
        let col = min(max(cursor.x, 0), max(terminal.cols - 1, 0))
        let row = min(max(cursor.y, 0), max(terminal.rows - 1, 0))
        let x = CGFloat(col) * cell.width
        let y = contentOffset.y + CGFloat(row) * cell.height
        return CGRect(
            x: x,
            y: y,
            width: max(cell.width, 2),
            height: max(cell.height, 14)
        )
    }

    func updateMarkedTextPill() {
        guard let range = markedTextRange,
              let text = text(in: range),
              !text.isEmpty else {
            markedTextPill.isHidden = true
            return
        }
        markedTextLabel.text = text
        let maxWidth = max(bounds.width - 24, 120)
        let labelSize = markedTextLabel.sizeThatFits(CGSize(width: maxWidth - 20, height: 48))
        let pillWidth = min(max(labelSize.width + 20, 44), maxWidth)
        let pillHeight = max(labelSize.height + 12, 28)
        let cursor = terminalCursorRect()
        let visibleTop = contentOffset.y + 8
        let visibleBottom = contentOffset.y + bounds.height - 8
        let preferredY = cursor.minY - pillHeight - 6
        let pillY = preferredY >= visibleTop
            ? preferredY
            : min(cursor.maxY + 6, max(visibleTop, visibleBottom - pillHeight))
        let pillX = min(max(cursor.minX, 12), max(12, bounds.width - pillWidth - 12))
        markedTextPill.frame = CGRect(x: pillX, y: pillY, width: pillWidth, height: pillHeight)
        markedTextLabel.frame = CGRect(x: 10, y: 6, width: pillWidth - 20, height: pillHeight - 12)
        markedTextPill.isHidden = false
        bringSubviewToFront(markedTextPill)
    }

    func captureOutgoingBytesIfReplacing(_ data: ArraySlice<UInt8>) -> Bool {
        guard isReplacingTextRange else { return false }
        capturedReplaceBytes.append(contentsOf: data)
        return true
    }

    static func minimalReplacementPayload(oldText: String, rawCapturedBytes: [UInt8]) -> [UInt8] {
        guard !rawCapturedBytes.isEmpty else { return [] }
        let expectedBackspaces = oldText.count
        guard expectedBackspaces > 0,
              rawCapturedBytes.count >= expectedBackspaces,
              rawCapturedBytes.prefix(expectedBackspaces).allSatisfy({ $0 == 0x7F }) else {
            return rawCapturedBytes
        }
        let replacementSlice = rawCapturedBytes.dropFirst(expectedBackspaces)
        guard let newText = String(bytes: replacementSlice, encoding: .utf8) else {
            return rawCapturedBytes
        }
        let oldChars = Array(oldText)
        let newChars = Array(newText)
        var commonPrefix = 0
        let limit = min(oldChars.count, newChars.count)
        while commonPrefix < limit && oldChars[commonPrefix] == newChars[commonPrefix] {
            commonPrefix += 1
        }
        let backspacesNeeded = oldChars.count - commonPrefix
        let suffix = String(newChars.dropFirst(commonPrefix))
        var result: [UInt8] = []
        result.reserveCapacity(backspacesNeeded + suffix.utf8.count)
        if backspacesNeeded > 0 {
            result.append(contentsOf: repeatElement(UInt8(0x7F), count: backspacesNeeded))
        }
        result.append(contentsOf: suffix.utf8)
        return result
    }

    private func handleDictationDidEnd() {
        flushMarkedTextIfNeeded()
        updateMarkedTextPill()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            self.flushMarkedTextIfNeeded()
            self.updateMarkedTextPill()
        }
    }

    private static func installTextInputHooksIfNeeded() {
        guard !didInstallTextInputHooks else { return }
        didInstallTextInputHooks = true

        // SwiftTerm implements UITextInput in a non-open extension, so register
        // subclass-only ObjC method overrides on MuxTerminalView without mutating TerminalView.
        let cls: AnyClass = MuxTerminalView.self
        let superCls: AnyClass = TerminalView.self

        // 1. caretRect(for:) -> actual terminal cursor rect instead of full bounds
        let caretSel = #selector(UITextInput.caretRect(for:))
        if let superMethod = class_getInstanceMethod(superCls, caretSel) {
            let block: @convention(block) (MuxTerminalView, UITextPosition) -> CGRect = { view, _ in
                view.terminalCursorRect()
            }
            class_addMethod(cls, caretSel, imp_implementationWithBlock(block), method_getTypeEncoding(superMethod))
        }

        // 2. firstRect(for:) -> actual terminal cursor rect instead of full bounds
        let firstRectSel = #selector(UITextInput.firstRect(for:))
        if let superMethod = class_getInstanceMethod(superCls, firstRectSel) {
            let block: @convention(block) (MuxTerminalView, UITextRange) -> CGRect = { view, _ in
                view.terminalCursorRect()
            }
            class_addMethod(cls, firstRectSel, imp_implementationWithBlock(block), method_getTypeEncoding(superMethod))
        }

        // 3. setMarkedText(_:selectedRange:) -> update live preview pill
        let setMarkedSel = #selector(UITextInput.setMarkedText(_:selectedRange:))
        if let superMethod = class_getInstanceMethod(superCls, setMarkedSel) {
            typealias SuperFn = @convention(c) (AnyObject, Selector, String?, NSRange) -> Void
            let superIMP = unsafeBitCast(method_getImplementation(superMethod), to: SuperFn.self)
            let block: @convention(block) (MuxTerminalView, String?, NSRange) -> Void = { view, marked, range in
                superIMP(view, setMarkedSel, marked, range)
                view.updateMarkedTextPill()
            }
            class_addMethod(cls, setMarkedSel, imp_implementationWithBlock(block), method_getTypeEncoding(superMethod))
        }

        // 4. unmarkText() -> commit via super and hide live preview pill
        let unmarkSel = #selector(UITextInput.unmarkText)
        if let superMethod = class_getInstanceMethod(superCls, unmarkSel) {
            typealias SuperFn = @convention(c) (AnyObject, Selector) -> Void
            let superIMP = unsafeBitCast(method_getImplementation(superMethod), to: SuperFn.self)
            let block: @convention(block) (MuxTerminalView) -> Void = { view in
                superIMP(view, unmarkSel)
                view.updateMarkedTextPill()
            }
            class_addMethod(cls, unmarkSel, imp_implementationWithBlock(block), method_getTypeEncoding(superMethod))
        }

        // 5. dictationRecordingDidEnd() -> flush marked text immediately instead of waiting for tab switch
        let dictationEndSel = #selector(UITextInput.dictationRecordingDidEnd)
        if let superMethod = class_getInstanceMethod(superCls, dictationEndSel) {
            typealias SuperFn = @convention(c) (AnyObject, Selector) -> Void
            let superIMP = unsafeBitCast(method_getImplementation(superMethod), to: SuperFn.self)
            let block: @convention(block) (MuxTerminalView) -> Void = { view in
                superIMP(view, dictationEndSel)
                view.handleDictationDidEnd()
            }
            class_addMethod(cls, dictationEndSel, imp_implementationWithBlock(block), method_getTypeEncoding(superMethod))
        }

        // 6. dictationRecognitionFailed() -> flush/clean up preview pill
        let dictationFailSel = #selector(UITextInput.dictationRecognitionFailed)
        if let superMethod = class_getInstanceMethod(superCls, dictationFailSel) {
            typealias SuperFn = @convention(c) (AnyObject, Selector) -> Void
            let superIMP = unsafeBitCast(method_getImplementation(superMethod), to: SuperFn.self)
            let block: @convention(block) (MuxTerminalView) -> Void = { view in
                superIMP(view, dictationFailSel)
                view.handleDictationDidEnd()
            }
            class_addMethod(cls, dictationFailSel, imp_implementationWithBlock(block), method_getTypeEncoding(superMethod))
        }

        // 7. UIKeyInput.hasText -> keep true so iOS software keyboard repeats deleteBackward() on press-and-hold
        let hasTextSel = #selector(getter: UIKeyInput.hasText)
        if let superMethod = class_getInstanceMethod(superCls, hasTextSel) {
            let block: @convention(block) (MuxTerminalView) -> Bool = { _ in true }
            class_addMethod(cls, hasTextSel, imp_implementationWithBlock(block), method_getTypeEncoding(superMethod))
        }

        // 8. replace(_:withText:) -> coalesce backspaces + diff common prefix to stop dictation accordion flicker
        let replaceSel = #selector(UITextInput.replace(_:withText:))
        if let superMethod = class_getInstanceMethod(superCls, replaceSel) {
            typealias SuperFn = @convention(c) (AnyObject, Selector, UITextRange, String) -> Void
            let superIMP = unsafeBitCast(method_getImplementation(superMethod), to: SuperFn.self)
            let block: @convention(block) (MuxTerminalView, UITextRange, String) -> Void = { view, range, text in
                let oldText = view.text(in: range) ?? ""
                view.capturedReplaceBytes.removeAll(keepingCapacity: true)
                view.isReplacingTextRange = true
                superIMP(view, replaceSel, range, text)
                view.isReplacingTextRange = false
                let captured = view.capturedReplaceBytes
                view.capturedReplaceBytes.removeAll(keepingCapacity: true)
                let minimal = MuxTerminalView.minimalReplacementPayload(
                    oldText: oldText,
                    rawCapturedBytes: captured
                )
                if !minimal.isEmpty {
                    view.send(data: minimal[...])
                }
                view.updateMarkedTextPill()
            }
            class_addMethod(cls, replaceSel, imp_implementationWithBlock(block), method_getTypeEncoding(superMethod))
        }
    }

    private func setupSelectionOverlayAndMenu() {
        addSubview(selectionOverlay)

        selectionOverlay.startHandle.onDragBegan = { [weak self] edge in
            self?.handleGrabberDragBegan(edge: edge)
        }
        selectionOverlay.startHandle.onDragChanged = { [weak self] edge, point in
            self?.handleGrabberDragChanged(edge: edge, point: point)
        }
        selectionOverlay.startHandle.onDragEnded = { [weak self] _ in
            self?.handleGrabberDragEnded()
        }

        selectionOverlay.endHandle.onDragBegan = { [weak self] edge in
            self?.handleGrabberDragBegan(edge: edge)
        }
        selectionOverlay.endHandle.onDragChanged = { [weak self] edge, point in
            self?.handleGrabberDragChanged(edge: edge, point: point)
        }
        selectionOverlay.endHandle.onDragEnded = { [weak self] _ in
            self?.handleGrabberDragEnded()
        }

        let menuInteraction = UIEditMenuInteraction(delegate: self)
        addInteraction(menuInteraction)
        editMenuInteraction = menuInteraction
    }

    private func installSelectionGestures() {
        // Replace SwiftTerm's 0.7s long-press and multi-tap recognizers (which invoke
        // deprecated UIMenuController) with native iOS selection gestures + UIEditMenuInteraction.
        gestureRecognizers?
            .filter { recognizer in
                if recognizer is UILongPressGestureRecognizer && recognizer.name != "mux.longPressSelect" {
                    return true
                }
                if let tap = recognizer as? UITapGestureRecognizer, tap.numberOfTapsRequired >= 2 {
                    return true
                }
                return false
            }
            .forEach { removeGestureRecognizer($0) }

        let delegate = MuxSelectionGestureDelegate(view: self)
        self.muxSelectionDelegate = delegate

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleMuxLongPress(_:)))
        longPress.name = "mux.longPressSelect"
        longPress.minimumPressDuration = 0.35
        longPress.allowableMovement = 14
        longPress.delegate = delegate
        addGestureRecognizer(longPress)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleMuxDoubleTap(_:)))
        doubleTap.name = "mux.doubleTapSelect"
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = delegate
        addGestureRecognizer(doubleTap)

        let tripleTap = UITapGestureRecognizer(target: self, action: #selector(handleMuxTripleTap(_:)))
        tripleTap.name = "mux.tripleTapSelect"
        tripleTap.numberOfTapsRequired = 3
        tripleTap.delegate = delegate
        addGestureRecognizer(tripleTap)

        doubleTap.require(toFail: tripleTap)

        if let singleTaps = gestureRecognizers?.compactMap({ $0 as? UITapGestureRecognizer }).filter({ $0.numberOfTapsRequired == 1 && $0.name == nil }) {
            for single in singleTaps {
                single.require(toFail: doubleTap)
            }
        }

        let selectionPan = UIPanGestureRecognizer(target: self, action: #selector(handleMuxSelectionPan(_:)))
        selectionPan.name = "mux.selectionPan"
        selectionPan.maximumNumberOfTouches = 1
        selectionPan.delegate = delegate
        addGestureRecognizer(selectionPan)

        let clearTap = UITapGestureRecognizer(target: self, action: #selector(handleMuxSelectionClearTap(_:)))
        clearTap.name = "mux.selectionClearTap"
        clearTap.numberOfTapsRequired = 1
        clearTap.delegate = delegate
        clearTap.require(toFail: doubleTap)
        addGestureRecognizer(clearTap)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouchDown?()
        super.touchesBegan(touches, with: event)
    }

    override func insertText(_ text: String) {
        super.insertText(text)
        updateMarkedTextPill()
    }

    override func deleteBackward() {
        super.deleteBackward()
        updateMarkedTextPill()
    }

    @objc override func paste(_ sender: Any?) {
        if hasActiveSelection {
            clearTextSelection()
        }
        flushMarkedTextIfNeeded()
        if let onPasteRequested {
            onPasteRequested()
            return
        }
        if let text = UIPasteboard.general.string, !text.isEmpty {
            let normalized = text
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\u{1B}[200~", with: "")
                .replacingOccurrences(of: "\u{1B}[201~", with: "")
            if getTerminal().bracketedPasteMode {
                var payload: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E]
                payload.append(contentsOf: normalized.utf8)
                payload.append(contentsOf: [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E])
                send(data: payload[...])
            } else {
                send(txt: normalized)
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let overlaySize = CGSize(
            width: max(contentSize.width, bounds.width),
            height: max(contentSize.height, bounds.height)
        )
        if selectionOverlay.frame.size != overlaySize {
            selectionOverlay.frame = CGRect(origin: .zero, size: overlaySize)
        }
        if subviews.last !== selectionOverlay {
            bringSubviewToFront(selectionOverlay)
        }
        if !markedTextPill.isHidden {
            updateMarkedTextPill()
        }
    }

    override func selectionChanged(source: Terminal) {
        super.selectionChanged(source: source)
        let active = hasActiveSelection
        allowMouseReporting = !isSelectionMode && !active
        updateSelectionHandles()
        if !active {
            editMenuInteraction?.dismissMenu()
        }
        onSelectionChanged?(active)
    }

    // MARK: - UIScrollViewDelegate (Native scrollback deceleration sync + menu visibility)

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if hasActiveSelection {
            editMenuInteraction?.dismissMenu()
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            commitNativeScrollPosition()
            if hasActiveSelection && !isDraggingSelectionHandle {
                presentEditMenu()
            }
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        commitNativeScrollPosition()
        if hasActiveSelection && !isDraggingSelectionHandle {
            presentEditMenu()
        }
    }

    private func commitNativeScrollPosition() {
        guard canScroll else { return }
        let cellH = exactCellSize.height
        guard cellH > 0 else { return }
        let maxOffset = max(0, contentSize.height - bounds.height + adjustedContentInset.bottom)
        let clampedY = min(max(contentOffset.y, 0), maxOffset)
        if clampedY >= maxOffset - cellH * 0.5 {
            return
        }
        let targetRow = max(0, Int(round(clampedY / cellH)))
        if targetRow != getTerminal().getTopVisibleRow() {
            scrollTo(row: targetRow, notifyAccessibility: false)
        }
    }

    // MARK: - Grid & Word Geometry

    private func gridPosition(for point: CGPoint) -> (bufferPos: Position, screenRow: Int) {
        let terminal = getTerminal()
        let cols = max(terminal.cols, 1)
        let rows = max(terminal.rows, 1)
        let cell = exactCellSize
        let col = min(max(Int(floor(point.x / cell.width)), 0), cols)
        let bufferRow = max(Int(floor(point.y / cell.height)), 0)
        let screenRow = min(max(Int(floor((point.y - contentOffset.y) / cell.height)), 0), rows - 1)
        return (Position(col: col, row: bufferRow), screenRow)
    }

    private func wordBounds(at col: Int, bufferRow: Int, screenRow: Int) -> (start: Int, end: Int) {
        let terminal = getTerminal()
        let cols = max(terminal.cols, 1)
        let clampedCol = min(max(col, 0), cols - 1)
        let line = terminal.bufferLine(atRow: bufferRow) ?? terminal.getLine(row: screenRow)
        guard let line else {
            return (clampedCol, min(clampedCol + 1, cols))
        }
        let chars = Array(line.translateToString(trimRight: false))
        guard clampedCol < chars.count else {
            return (clampedCol, min(clampedCol + 1, cols))
        }
        let isWordChar: (Character) -> Bool = { ch in
            ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "." || ch == "/" || ch == ":" || ch == "~"
        }
        if !isWordChar(chars[clampedCol]) {
            return (clampedCol, min(clampedCol + 1, cols))
        }
        var start = clampedCol
        while start > 0 && isWordChar(chars[start - 1]) {
            start -= 1
        }
        var end = clampedCol + 1
        while end < chars.count && isWordChar(chars[end]) {
            end += 1
        }
        return (start, min(end, cols))
    }

    private func orderedSelectionRange() -> (start: Position, end: Position)? {
        guard hasActiveSelection else { return nil }
        let s = selection.start
        let e = selection.end
        if (s.row, s.col) <= (e.row, e.col) {
            return (s, e)
        }
        return (e, s)
    }

    private func updateSelectionHandles() {
        guard let (start, end) = orderedSelectionRange() else {
            selectionOverlay.updateHandles(startRect: nil, endRect: nil)
            return
        }
        let cell = exactCellSize
        let startRect = CGRect(
            x: CGFloat(start.col) * cell.width,
            y: CGFloat(start.row) * cell.height,
            width: cell.width,
            height: cell.height
        )
        let effectiveEndCol = (start.row == end.row) ? max(end.col, start.col + 1) : max(end.col, 1)
        let endRect = CGRect(
            x: CGFloat(max(effectiveEndCol - 1, 0)) * cell.width,
            y: CGFloat(end.row) * cell.height,
            width: cell.width,
            height: cell.height
        )
        selectionOverlay.tintColor = tintColor
        selectionOverlay.updateHandles(startRect: startRect, endRect: endRect)
        if subviews.last !== selectionOverlay {
            bringSubviewToFront(selectionOverlay)
        }
    }

    // MARK: - Selection Gestures

    @objc private func handleMuxSelectionClearTap(_ recognizer: UITapGestureRecognizer) {
        if hasActiveSelection {
            clearTextSelection()
        }
    }

    @objc private func handleMuxDoubleTap(_ recognizer: UITapGestureRecognizer) {
        let pt = recognizer.location(in: self)
        let (pos, screenRow) = gridPosition(for: pt)
        let bounds = wordBounds(at: pos.col, bufferRow: pos.row, screenRow: screenRow)
        let start = Position(col: bounds.start, row: pos.row)
        let end = Position(col: bounds.end, row: pos.row)
        allowMouseReporting = false
        selection.selectionMode = .character
        setSelectionRange(start: start, end: end)
        selectionTick.selectionChanged()
        updateSelectionHandles()
        forceRedraw()
        onSelectionChanged?(true)
        presentEditMenu()
    }

    @objc private func handleMuxTripleTap(_ recognizer: UITapGestureRecognizer) {
        let pt = recognizer.location(in: self)
        let (pos, _) = gridPosition(for: pt)
        allowMouseReporting = false
        selection.select(row: pos.row)
        selectionTick.selectionChanged()
        updateSelectionHandles()
        forceRedraw()
        onSelectionChanged?(true)
        presentEditMenu()
    }

    @objc private func handleMuxLongPress(_ recognizer: UILongPressGestureRecognizer) {
        let pt = recognizer.location(in: self)
        let (pos, screenRow) = gridPosition(for: pt)

        switch recognizer.state {
        case .began:
            editMenuInteraction?.dismissMenu()
            let bounds = wordBounds(at: pos.col, bufferRow: pos.row, screenRow: screenRow)
            let start = Position(col: bounds.start, row: pos.row)
            let end = Position(col: bounds.end, row: pos.row)
            allowMouseReporting = false
            selection.selectionMode = .character
            setSelectionRange(start: start, end: end)
            longPressAnchor = start
            lastHapticCell = end
            selection.pivot = start
            selectionImpact.impactOccurred()
            updateSelectionHandles()
            forceRedraw()
            onSelectionChanged?(true)
        case .changed:
            guard let anchor = longPressAnchor else { return }
            guard lastHapticCell != pos else { return }
            lastHapticCell = pos
            selection.pivot = anchor
            selection.pivotExtend(bufferPosition: pos)
            selectionTick.selectionChanged()
            updateSelectionHandles()
            forceRedraw()
        case .ended:
            longPressAnchor = nil
            lastHapticCell = nil
            let selected = selection.getSelectedText().trimmingCharacters(in: .whitespacesAndNewlines)
            if selected.isEmpty {
                editMenuAnchorPoint = pt
                clearTextSelection()
                presentPasteMenu(at: pt)
            } else {
                editMenuAnchorPoint = nil
                updateSelectionHandles()
                presentEditMenu()
            }
        case .cancelled, .failed:
            longPressAnchor = nil
            lastHapticCell = nil
        default:
            break
        }
    }

    @objc private func handleMuxSelectionPan(_ recognizer: UIPanGestureRecognizer) {
        let pt = recognizer.location(in: self)
        let (pos, _) = gridPosition(for: pt)

        switch recognizer.state {
        case .began:
            editMenuInteraction?.dismissMenu()
            allowMouseReporting = false
            selection.selectionMode = .character
            setSelectionRange(start: pos, end: pos)
            selection.pivot = pos
            lastHapticCell = pos
            updateSelectionHandles()
            onSelectionChanged?(true)
        case .changed:
            guard selection.pivot != nil else { return }
            guard lastHapticCell != pos else { return }
            lastHapticCell = pos
            selection.pivotExtend(bufferPosition: pos)
            selectionTick.selectionChanged()
            updateSelectionHandles()
            forceRedraw()
        case .ended:
            lastHapticCell = nil
            updateSelectionHandles()
            if hasActiveSelection {
                presentEditMenu()
            }
        case .cancelled, .failed:
            lastHapticCell = nil
        default:
            break
        }
    }

    // MARK: - Lollipop Handle Dragging & Edge Auto-Scroll

    private func handleGrabberDragBegan(edge: MuxSelectionHandleView.Edge) {
        editMenuInteraction?.dismissMenu()
        guard let (start, end) = orderedSelectionRange() else { return }
        activeDragEdge = edge
        selection.selectionMode = .character
        selection.pivot = (edge == .start) ? end : start
        lastHapticCell = (edge == .start) ? start : end
        selectionTick.prepare()
    }

    private func handleGrabberDragChanged(edge: MuxSelectionHandleView.Edge, point: CGPoint) {
        guard selection.pivot != nil else { return }
        let (pos, _) = gridPosition(for: point)
        if lastHapticCell != pos {
            lastHapticCell = pos
            selection.pivotExtend(bufferPosition: pos)
            selectionTick.selectionChanged()
            updateSelectionHandles()
            forceRedraw()
        }

        lastHandleDragLocationInBounds = CGPoint(x: point.x - contentOffset.x, y: point.y - contentOffset.y)
        updateEdgeAutoScroll(visibleY: lastHandleDragLocationInBounds.y)
    }

    private func handleGrabberDragEnded() {
        stopEdgeAutoScroll()
        activeDragEdge = nil
        lastHapticCell = nil
        updateSelectionHandles()
        forceRedraw()
        if hasActiveSelection {
            presentEditMenu()
        }
    }

    private func updateEdgeAutoScroll(visibleY: CGFloat) {
        guard canScroll else {
            stopEdgeAutoScroll()
            return
        }
        let edgeZone: CGFloat = 44
        if visibleY < edgeZone {
            let factor = min(max((edgeZone - visibleY) / edgeZone, 0.15), 1.0)
            edgeScrollVelocity = -factor * 8.0
            startEdgeAutoScrollIfNeeded()
        } else if visibleY > bounds.height - edgeZone {
            let factor = min(max((visibleY - (bounds.height - edgeZone)) / edgeZone, 0.15), 1.0)
            edgeScrollVelocity = factor * 8.0
            startEdgeAutoScrollIfNeeded()
        } else {
            stopEdgeAutoScroll()
        }
    }

    private func startEdgeAutoScrollIfNeeded() {
        guard edgeScrollLink == nil else { return }
        let proxy = EdgeScrollDisplayLinkProxy(view: self)
        edgeScrollProxy = proxy
        let link = CADisplayLink(target: proxy, selector: #selector(EdgeScrollDisplayLinkProxy.step(_:)))
        link.add(to: .main, forMode: .common)
        edgeScrollLink = link
    }

    private func stopEdgeAutoScroll() {
        edgeScrollLink?.invalidate()
        edgeScrollLink = nil
        edgeScrollProxy = nil
        edgeScrollVelocity = 0
    }

    private func stepEdgeAutoScroll() {
        guard activeDragEdge != nil, abs(edgeScrollVelocity) > 0.01 else {
            stopEdgeAutoScroll()
            return
        }
        let maxOffset = max(0, contentSize.height - bounds.height + adjustedContentInset.bottom)
        let nextY = min(max(contentOffset.y + edgeScrollVelocity, 0), maxOffset)
        guard abs(nextY - contentOffset.y) > 0.1 else { return }
        contentOffset = CGPoint(x: contentOffset.x, y: nextY)
        let contentPoint = CGPoint(
            x: lastHandleDragLocationInBounds.x + contentOffset.x,
            y: lastHandleDragLocationInBounds.y + contentOffset.y
        )
        let (pos, _) = gridPosition(for: contentPoint)
        selection.pivotExtend(bufferPosition: pos)
        updateSelectionHandles()
        forceRedraw()
    }

    // MARK: - Native UIEditMenuInteraction

    private func visibleSelectionRect() -> CGRect {
        guard let (start, end) = orderedSelectionRange() else {
            return CGRect(x: bounds.midX, y: contentOffset.y + bounds.height * 0.35, width: 1, height: 1)
        }
        let cell = exactCellSize
        let x: CGFloat
        let width: CGFloat
        if start.row == end.row {
            x = CGFloat(start.col) * cell.width
            width = max(CGFloat(end.col - start.col) * cell.width, cell.width)
        } else {
            x = 0
            width = bounds.width
        }
        let rawRect = CGRect(
            x: x,
            y: CGFloat(start.row) * cell.height,
            width: width,
            height: CGFloat(max(end.row - start.row + 1, 1)) * cell.height
        )
        let visibleBounds = CGRect(origin: contentOffset, size: bounds.size)
        let clamped = rawRect.intersection(visibleBounds)
        if clamped.isNull || clamped.isEmpty {
            return CGRect(x: bounds.midX - 1, y: contentOffset.y + 44, width: 2, height: cell.height)
        }
        return clamped
    }

    func presentEditMenu() {
        guard hasActiveSelection, window != nil else { return }
        editMenuAnchorPoint = nil
        let rect = visibleSelectionRect()
        let config = UIEditMenuConfiguration(
            identifier: nil,
            sourcePoint: CGPoint(x: rect.midX, y: rect.minY)
        )
        editMenuInteraction?.presentEditMenu(with: config)
    }

    func presentPasteMenu(at point: CGPoint) {
        guard window != nil else { return }
        let canPaste = UIPasteboard.general.hasStrings || UIPasteboard.general.hasImages
        guard canPaste else { return }
        editMenuAnchorPoint = point
        let config = UIEditMenuConfiguration(identifier: nil, sourcePoint: point)
        editMenuInteraction?.presentEditMenu(with: config)
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        targetRectFor configuration: UIEditMenuConfiguration
    ) -> CGRect {
        if hasActiveSelection {
            return visibleSelectionRect()
        }
        let pt = editMenuAnchorPoint ?? terminalCursorRect().origin
        return CGRect(x: pt.x - 1, y: pt.y - 1, width: 2, height: 2)
    }

    func editMenuInteraction(
        _ interaction: UIEditMenuInteraction,
        menuFor configuration: UIEditMenuConfiguration,
        suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
        let canPaste = UIPasteboard.general.hasStrings || UIPasteboard.general.hasImages
        guard hasActiveSelection || canPaste else { return nil }

        var actions: [UIAction] = []
        if hasActiveSelection {
            actions.append(
                UIAction(title: "Copy", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                    guard let self else { return }
                    if let copied = self.copyCurrentSelection() {
                        self.onCopiedText?(copied)
                    }
                }
            )
        }

        if canPaste {
            let pasteTitle = (!UIPasteboard.general.hasStrings && UIPasteboard.general.hasImages) ? "Paste Image" : "Paste"
            actions.append(
                UIAction(title: pasteTitle, image: UIImage(systemName: "doc.on.clipboard")) { [weak self] _ in
                    self?.paste(nil)
                }
            )
        }

        actions.append(
            UIAction(title: "Select All", image: UIImage(systemName: "selection.pin.in.out")) { [weak self] _ in
                self?.selectAllText()
            }
        )

        if hasActiveSelection {
            let selectedText = selection.getSelectedText()
            let trimmed = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: trimmed),
               let scheme = url.scheme?.lowercased(),
               (scheme == "http" || scheme == "https"),
               url.host != nil {
                actions.append(
                    UIAction(title: "Open Link", image: UIImage(systemName: "safari")) { [weak self] _ in
                        self?.clearTextSelection()
                        self?.onOpenURL?(url)
                    }
                )
            }

            if !selectedText.isEmpty {
                actions.append(
                    UIAction(title: "Share…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                        self?.shareText(selectedText)
                    }
                )
            }
        }

        return UIMenu(children: actions)
    }

    private func shareText(_ text: String) {
        guard let presenter = nearestViewController() else { return }
        let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = self
            popover.sourceRect = visibleSelectionRect()
        }
        presenter.present(sheet, animated: true)
    }

    private func nearestViewController() -> UIViewController? {
        var responder: UIResponder? = next
        while let current = responder {
            if let vc = current as? UIViewController {
                return vc
            }
            responder = current.next
        }
        return window?.rootViewController
    }

    func copyCurrentSelection() -> String? {
        guard hasActiveSelection else { return nil }
        let text = selection.getSelectedText()
        guard !text.isEmpty else {
            clearTextSelection()
            return nil
        }
        UIPasteboard.general.string = text
        clearTextSelection()
        return text
    }

    func selectAllText() {
        allowMouseReporting = false
        selection.selectAll()
        updateSelectionHandles()
        forceRedraw()
        onSelectionChanged?(true)
        presentEditMenu()
    }

    func clearTextSelection() {
        stopEdgeAutoScroll()
        editMenuInteraction?.dismissMenu()
        clearSelection()
        longPressAnchor = nil
        lastHapticCell = nil
        allowMouseReporting = !isSelectionMode
        updateSelectionHandles()
        forceRedraw()
        onSelectionChanged?(false)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyMetalPreferenceIfPossible()
        if window != nil {
            bringSubviewToFront(selectionOverlay)
            forceRedraw()
        }
    }

    func applyMetalPreferenceIfPossible() {
        guard window != nil else { return }
        if useMetalPreferred {
            if !isUsingMetalRenderer {
                try? setUseMetal(true)
            }
        } else if isUsingMetalRenderer {
            try? setUseMetal(false)
        }
    }

    func forceRedraw() {
        setNeedsDisplay(bounds)
        #if canImport(MetalKit)
        if isUsingMetalRenderer {
            for subview in subviews where subview.classForCoder.description().contains("MTKView") {
                subview.setNeedsDisplay(subview.bounds)
            }
        }
        #endif
    }

    func flushMarkedTextIfNeeded() {
        if markedTextRange != nil {
            unmarkText()
        }
        updateMarkedTextPill()
    }

    override var keyCommands: [UIKeyCommand]? {
        var commands = [
            UIKeyCommand(title: "Paste", action: #selector(paste(_:)), input: "v", modifierFlags: .command),
            UIKeyCommand(title: "Find in Terminal", action: #selector(handleShortcutFind), input: "f", modifierFlags: .command),
            UIKeyCommand(title: "Clear Scrollback", action: #selector(handleShortcutClear), input: "k", modifierFlags: .command),
            UIKeyCommand(title: "Prompt Composer", action: #selector(handleShortcutComposer), input: "p", modifierFlags: .command),
            UIKeyCommand(title: "TUI Commands", action: #selector(handleShortcutCommands), input: "/", modifierFlags: .command),
            UIKeyCommand(title: "Upload Image", action: #selector(handleShortcutUpload), input: "i", modifierFlags: .command),
            UIKeyCommand(title: "Close Session", action: #selector(handleShortcutClose), input: "w", modifierFlags: .command)
        ]
        for index in 1...9 {
            commands.append(
                UIKeyCommand(
                    title: "Switch Session \(index)",
                    action: #selector(handleShortcutSession(_:)),
                    input: "\(index)",
                    modifierFlags: .command
                )
            )
        }
        return commands
    }

    @objc private func handleShortcutFind() { onCommandShortcut?(.find) }
    @objc private func handleShortcutClear() { onCommandShortcut?(.clearScrollback) }
    @objc private func handleShortcutComposer() { onCommandShortcut?(.openComposer) }
    @objc private func handleShortcutCommands() { onCommandShortcut?(.openCommands) }
    @objc private func handleShortcutUpload() { onCommandShortcut?(.uploadImage) }
    @objc private func handleShortcutClose() { onCommandShortcut?(.closeSession) }
    @objc private func handleShortcutSession(_ command: UIKeyCommand) {
        if let input = command.input, let idx = Int(input) {
            onCommandShortcut?(.switchSession(idx - 1))
        }
    }
}

@MainActor
private final class MuxSelectionGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var view: MuxTerminalView?

    init(view: MuxTerminalView) {
        self.view = view
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view is MuxSelectionHandleView {
            return false
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let view else { return false }
        switch gestureRecognizer.name {
        case "mux.selectionPan":
            return view.isSelectionMode && !view.hasActiveSelection
        case "mux.selectionClearTap":
            return view.hasActiveSelection && !view.isDraggingSelectionHandle
        case "mux.doubleTapSelect", "mux.tripleTapSelect":
            return view.isSelectionMode || !view.allowMouseReporting || view.getTerminal().mouseMode == .off
        default:
            return true
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }
}

enum TerminalShortcutAction {
    case find
    case clearScrollback
    case openComposer
    case openCommands
    case uploadImage
    case closeSession
    case switchSession(Int)
}

private enum OutboundAction: Sendable {
    case bytes([UInt8])
    case resize(cols: Int, rows: Int)
}

private struct LaunchPlan: Sendable {
    let resolvedSessionName: String?
    let presetCommand: String?
    let presetSetupScript: String?
    let isCustomPreset: Bool
}

private struct ConnectionConfig: Sendable {
    let host: String
    let port: Int
    let username: String
    let authMethod: AuthMethod
    let password: String?
    let privateKeyPEM: String?
    let privateKeyPassphrase: String?
    let initialCols: Int
    let initialRows: Int
    let initialLaunchPlan: LaunchPlan
    let freshSessionListCommand: String?
    let resolveFreshLaunchPlan: (@MainActor @Sendable (Set<String>) -> LaunchPlan)?
    let verifyHostKeys: Bool
}

private actor FirstOutputSignal {
    private var fired = false
    func markFired() { fired = true }
    func hasFired() -> Bool { fired }
}

private actor SSHConnectionActor {
    private var client: SSHClient?
    private var currentRunID: UUID?

    static func stableHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(hash, radix: 16)
    }

    func run(
        runID: UUID,
        config: ConnectionConfig,
        outboundStream: AsyncStream<OutboundAction>,
        outputContinuation: AsyncStream<[UInt8]>.Continuation,
        onConnected: @escaping @Sendable () -> Void
    ) async throws {
        await closeCurrentClient()
        self.currentRunID = runID

        let authMethod: SSHAuthenticationMethod
        switch config.authMethod {
        case .password:
            authMethod = .passwordBased(username: config.username, password: config.password ?? "")
        case .sshKey:
            guard let pem = config.privateKeyPEM else {
                throw SSHKeyServiceError.missingPrivateKey
            }
            authMethod = try SSHKeyService.authenticationMethod(
                username: config.username,
                privateKeyPEM: pem,
                passphrase: config.privateKeyPassphrase
            )
        }

        let validator = TOFUHostKeyValidator(
            host: config.host,
            port: config.port,
            enforceVerification: config.verifyHostKeys
        )
        var settings = SSHClientSettings(
            host: config.host,
            port: config.port,
            authenticationMethod: { authMethod },
            hostKeyValidator: .custom(validator)
        )
        settings.algorithms = .all
        settings.connectTimeout = .seconds(15)

        let sshClient = try await SSHClient.connect(to: settings)
        if Task.isCancelled || self.currentRunID != runID {
            try? await sshClient.close()
            return
        }

        self.client = sshClient
        onConnected()

        let ptyRequest = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: "xterm-256color",
            terminalCharacterWidth: config.initialCols,
            terminalRowHeight: config.initialRows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: .init([:])
        )

        try await sshClient.withPTY(ptyRequest) { inbound, outbound in
            let firstOutput = FirstOutputSignal()

            let writerTask = Task {
                for await action in outboundStream {
                    if Task.isCancelled { break }
                    do {
                        switch action {
                        case .bytes(let bytes):
                            try await outbound.write(ByteBuffer(bytes: bytes))
                        case .resize(let cols, let rows):
                            try await outbound.changeSize(
                                cols: cols,
                                rows: rows,
                                pixelWidth: 0,
                                pixelHeight: 0
                            )
                        }
                    } catch {
                        break
                    }
                }
            }

            let keepaliveTask = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(25))
                    if Task.isCancelled { break }
                    do {
                        _ = try await sshClient.executeCommand("true")
                    } catch {
                        if !Task.isCancelled {
                            try? await sshClient.close()
                        }
                        break
                    }
                }
            }

            var presetTask: Task<Void, Never>?
            if config.initialLaunchPlan.presetCommand != nil || config.freshSessionListCommand != nil {
                presetTask = Task {
                    let plan: LaunchPlan
                    if let listCmd = config.freshSessionListCommand,
                       let resolver = config.resolveFreshLaunchPlan
                    {
                        let existingRaw = (try? await sshClient.executeCommand(listCmd)).map { String(buffer: $0) } ?? ""
                        let existingSet = Set(
                            existingRaw
                                .split(whereSeparator: \.isNewline)
                                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                .filter { !$0.isEmpty }
                        )
                        plan = await resolver(existingSet)
                    } else {
                        plan = config.initialLaunchPlan
                    }

                    if let setup = plan.presetSetupScript {
                        _ = try? await sshClient.executeCommand(setup)
                    }

                    if let presetCommand = plan.presetCommand {
                        var typedCommand = presetCommand
                        if presetCommand.utf8.count > 200 {
                            let path = "$HOME/.mux/launch-\(Self.stableHash(presetCommand)).sh"
                            let encoded = Data(presetCommand.utf8).base64EncodedString()
                            let write = "mkdir -p \"$HOME/.mux\" && printf %s '\(encoded)' | (base64 -d 2>/dev/null || base64 -D) > \"\(path)\" && echo ok"
                            if let result = try? await sshClient.executeCommand(write),
                               String(buffer: result).contains("ok") {
                                typedCommand = plan.isCustomPreset ? ". \"\(path)\"" : "sh \"\(path)\""
                            }
                        }
                        for _ in 0..<12 {
                            if Task.isCancelled { break }
                            if await firstOutput.hasFired() { break }
                            try? await Task.sleep(for: .milliseconds(50))
                        }
                        if !Task.isCancelled {
                            try? await Task.sleep(for: .milliseconds(80))
                        }
                        if !Task.isCancelled {
                            try? await outbound.write(ByteBuffer(string: typedCommand + "\r"))
                        }
                    }
                }
            }

            defer {
                writerTask.cancel()
                keepaliveTask.cancel()
                presetTask?.cancel()
            }

            for try await output in inbound {
                switch output {
                case .stdout(var buffer), .stderr(var buffer):
                    if let bytes = buffer.readBytes(length: buffer.readableBytes), !bytes.isEmpty {
                        await firstOutput.markFired()
                        outputContinuation.yield(bytes)
                    }
                }
            }
        }

        try? await sshClient.close()
        if self.currentRunID == runID {
            self.client = nil
            self.currentRunID = nil
        }
    }

    func isConnected() -> Bool {
        client?.isConnected ?? false
    }

    func executeCommand(_ command: String) async throws -> String {
        guard let client else { return "" }
        let buffer = try await client.executeCommand(command)
        return String(buffer: buffer)
    }

    func uploadData(_ data: Data, fileName: String) async throws -> String {
        guard let client else {
            throw NSError(
                domain: "MuxSFTP",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Not connected to remote host."]
            )
        }

        let dirOutput = try await executeCommand("mkdir -p ~/.mux/uploads && cd ~/.mux/uploads && pwd")
        let trimmedDir = dirOutput
            .components(separatedBy: .newlines)
            .last(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let targetDir = trimmedDir.hasPrefix("/") ? trimmedDir : "/tmp/mux-uploads"
        if !trimmedDir.hasPrefix("/") {
            _ = try? await executeCommand("mkdir -p /tmp/mux-uploads")
        }
        let remotePath = "\(targetDir)/\(fileName)"

        try await client.withSFTP { sftp in
            try await sftp.withFile(
                filePath: remotePath,
                flags: [.write, .create, .truncate]
            ) { file in
                try await file.write(ByteBuffer(bytes: data))
            }
        }
        return remotePath
    }

    func close() async {
        currentRunID = nil
        await closeCurrentClient()
    }

    private func closeCurrentClient() async {
        let existing = client
        client = nil
        try? await existing?.close()
    }
}

@Observable
final class TerminalSession: Identifiable {
    let id: UUID
    let createdAt: Date
    var device: Device
    var activePreset: LaunchPreset
    var activeTmuxSessionName: String?
    var isSwitchingProfile: Bool = false
    var onPresetChanged: (() -> Void)?

    var tabTitle: String {
        let cleaned = terminalTitle
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .drop { !$0.isLetter && !$0.isNumber }
        let title = String(cleaned).trimmingCharacters(in: .whitespaces)
        if title.isEmpty || title == device.name || title == "tmux" { return activePreset.shortTitle }
        return title
    }
    var state: SessionState = .idle
    var terminalTitle: String
    var tmuxSessions: [TmuxSession] = []
    var tmuxPanes: [TmuxPane] = []
    var isLoadingTmux: Bool = false
    var lastError: String?
    var detectedLinks: [DetectedLink] = []
    var latestLinkBanner: DetectedLink?
    var clipboardToast: String?
    var isUploadingImage: Bool = false
    var uploadStatusText: String?
    var lastTUIDiscovery: TUIDiscoveryResult?
    var cliCompletionContext: CLICompletionContext?
    var hasActiveTextSelection: Bool = false
    var prefersKeyboardHidden: Bool = false
    var composerDraftText: String = ""

    var autoReconnectEnabled: Bool = true
    var verifyHostKeysEnabled: Bool = true
    var notifyOnAgentReadyEnabled: Bool = true
    var visualBellEnabled: Bool = true

    private let logger = Logger(subsystem: "com.brycecole.mux", category: "TerminalSession")
    private let connection = SSHConnectionActor()
    private let liveActivity: SessionLiveActivityController
    private var runTask: Task<Void, Never>?
    private var outputConsumerTask: Task<Void, Never>?
    private var writerContinuation: AsyncStream<OutboundAction>.Continuation?
    private var outputContinuation: AsyncStream<[UInt8]>.Continuation?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempts: Int = 0
    private var userInitiatedDisconnect: Bool = false
    private var connectionEpoch: UInt64 = 0
    private weak var preferencesStore: DeviceStore?

    private var urlScanTail: String = ""
    private var oscScanTail: String = ""
    private var pendingAnalysisBytes: [UInt8] = []
    private var analysisTask: Task<Void, Never>?
    private var screenScanTask: Task<Void, Never>?
    private var syncWatchdogTask: Task<Void, Never>?
    private var processMonitorTask: Task<Void, Never>?
    private var quickProbeTask: Task<Void, Never>?
    private var connectedAt: Date = .distantFuture
    private var linkBannerTask: Task<Void, Never>?
    private var clipboardToastTask: Task<Void, Never>?
    private var completionScanTask: Task<Void, Never>?
    private var remoteCLICompletions: [String: [CLICompletionItem]] = [:]
    private var remoteCLIProbesInFlight: Set<String> = []
    private var wasSynchronizedOutputActive: Bool = false
    private var remoteHasTmux: Bool?
    private var agentReplyTask: Task<Void, Never>?
    private var lastReportedAgentReply: String?

    let terminalView: MuxTerminalView = MuxTerminalView(frame: .zero)

    private var currentCols: Int = 80
    private var currentRows: Int = 24
    private var currentPassword: String?
    private var privateKeyMaterial: (pem: String, passphrase: String?)?
    private var needsFreshRemoteTmuxSession: Bool

    init(
        id: UUID = UUID(),
        device: Device,
        preset: LaunchPreset,
        createdAt: Date = Date(),
        tmuxSessionNameOverride: String? = nil,
        ensureFreshTmuxSession: Bool = false
    ) {
        self.id = id
        self.device = device
        self.activePreset = preset
        self.activeTmuxSessionName = tmuxSessionNameOverride
            ?? preset.targetTmuxSessionName(defaultTmuxSession: device.defaultTmuxSession)
        self.needsFreshRemoteTmuxSession = ensureFreshTmuxSession
        self.createdAt = createdAt
        self.terminalTitle = device.name
        self.liveActivity = SessionLiveActivityController(
            sessionID: id,
            device: device,
            initialPreset: preset
        )

        self.liveActivity.onPhaseTransition = { [weak self] previous, next, agent, detail in
            guard let self, self.notifyOnAgentReadyEnabled else { return }
            if previous.isBusy && next == .readyForInput, let agent,
               self.liveActivity.consumeAwaitingAgentReply() {
                self.reportAgentFinished(agentName: agent)
            }
        }

        self.liveActivity.onCommandActivity = { [weak self] in
            self?.scheduleQuickProcessProbe()
        }
    }

    func applyPreferences(from store: DeviceStore) {
        preferencesStore = store
        autoReconnectEnabled = store.autoReconnect
        verifyHostKeysEnabled = store.verifyHostKeys
        notifyOnAgentReadyEnabled = store.notifyOnAgentReady
        visualBellEnabled = store.visualBellEnabled
        terminalView.useMetalPreferred = store.useMetalRenderer
        terminalView.bellStyle = store.visualBellEnabled ? .soundAndVisual : .sound
    }

    private var effectiveAutoReconnectEnabled: Bool {
        preferencesStore?.autoReconnect ?? autoReconnectEnabled
    }

    func ensureCredentials(from store: DeviceStore) {
        switch device.authMethod {
        case .password:
            if currentPassword == nil {
                currentPassword = store.savedPassword(for: device.id)
            }
            privateKeyMaterial = nil
        case .sshKey(let keyID):
            currentPassword = nil
            if privateKeyMaterial == nil {
                privateKeyMaterial = store.privateKeyMaterial(for: keyID)
            }
        }
    }

    func connectIfIdle(store: DeviceStore) {
        applyPreferences(from: store)
        ensureCredentials(from: store)
        switch state {
        case .idle, .disconnected:
            reconnect()
        case .connecting, .connected:
            break
        }
    }

    func syncDimensionsFromView() {
        let terminal = terminalView.getTerminal()
        if terminal.cols > 0, terminal.rows > 0 {
            resize(cols: terminal.cols, rows: terminal.rows)
        }
    }

    func didEnterBackground() {
        liveActivity.didEnterBackground()
    }

    func didSuspendInBackground() {
        liveActivity.didSuspendInBackground()
    }

    func verifyAliveOrReconnect(isAutomatic: Bool) {
        let epoch = connectionEpoch
        Task { [weak self] in
            guard let self, self.checkIsCurrent(epoch: epoch, isAutomatic: isAutomatic) else { return }
            switch self.state {
            case .disconnected:
                self.reconnect()
            case .connected:
                let passiveAlive = await self.connection.isConnected()
                guard self.checkIsCurrent(epoch: epoch, isAutomatic: isAutomatic),
                      self.state.isConnected else { return }
                if !passiveAlive {
                    self.reconnect()
                    return
                }
                if Date().timeIntervalSince(self.connectedAt) > 2 {
                    let probeAlive = await self.probeConnectionAlive(timeout: .seconds(3))
                    guard self.checkIsCurrent(epoch: epoch, isAutomatic: isAutomatic),
                          self.state.isConnected else { return }
                    if !probeAlive {
                        self.reconnect()
                    }
                }
            default:
                break
            }
        }
    }

    private func checkIsCurrent(epoch: UInt64, isAutomatic: Bool) -> Bool {
        connectionEpoch == epoch && (!isAutomatic || (effectiveAutoReconnectEnabled && !userInitiatedDisconnect))
    }

    private func probeConnectionAlive(timeout: Duration) async -> Bool {
        let actor = connection
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    _ = try await actor.executeCommand("true")
                    return true
                } catch {
                    return false
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    func connect(password: String?, keyMaterial: (pem: String, passphrase: String?)?) {
        self.currentPassword = password
        self.privateKeyMaterial = keyMaterial
        startConnection()
    }

    func reconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempts = 0
        disconnect(keepBufferMessage: false, isUserAction: false, endLiveActivity: false, closeActorAsync: false)
        feedStatusLine("\r\n\u{1B}[90m[mux] Reconnecting to \(device.host)…\u{1B}[0m\r\n")
        startConnection(isReconnect: true)
    }

    func disconnect(
        keepBufferMessage: Bool = true,
        isUserAction: Bool = true,
        endLiveActivity: Bool = true,
        closeActorAsync: Bool = true
    ) {
        connectionEpoch &+= 1
        userInitiatedDisconnect = isUserAction
        reconnectTask?.cancel()
        reconnectTask = nil
        analysisTask?.cancel()
        analysisTask = nil
        screenScanTask?.cancel()
        screenScanTask = nil
        syncWatchdogTask?.cancel()
        syncWatchdogTask = nil
        processMonitorTask?.cancel()
        processMonitorTask = nil
        quickProbeTask?.cancel()
        quickProbeTask = nil
        completionScanTask?.cancel()
        completionScanTask = nil
        cliCompletionContext = nil

        if isUserAction {
            HostKeyPromptCoordinator.shared.cancelChallenges(forHost: device.host, port: device.port)
        }

        writerContinuation?.finish()
        writerContinuation = nil
        outputContinuation?.finish()
        outputContinuation = nil
        outputConsumerTask?.cancel()
        outputConsumerTask = nil
        runTask?.cancel()
        runTask = nil

        if closeActorAsync {
            let actor = connection
            Task {
                await actor.close()
            }
        }

        if keepBufferMessage, state.isConnected {
            feedStatusLine("\r\n\u{1B}[90m[mux] Disconnected.\u{1B}[0m\r\n")
        }
        state = .disconnected(nil)
        if endLiveActivity {
            liveActivity.end()
        }
    }

    /// Called by `TerminalViewDelegate.send` for keyboard input, or directly after `terminalView.send(data:)`.
    func sendBytes(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        if bytes.contains(where: { $0 == 0x0D || $0 == 0x0A || $0 == 0x03 || $0 == 0x04 || $0 == 0x15 || $0 == 0x1B }) {
            cliCompletionContext = nil
        }
        liveActivity.didSendInput(bytes)
        writerContinuation?.yield(.bytes(bytes))
    }

    func applyCLISuggestion(_ item: CLICompletionItem) {
        guard let context = cliCompletionContext else { return }
        let typed = context.typedToken
        let completion = item.insertText + " "
        if !typed.isEmpty, completion.hasPrefix(typed) {
            sendText(String(completion.dropFirst(typed.count)))
        } else {
            var bytes: [UInt8] = Array(repeating: 0x7F, count: typed.count)
            bytes.append(contentsOf: completion.utf8)
            sendUserBytes(bytes)
        }
        cliCompletionContext = nil
    }

    func dismissCLICompletions() {
        cliCompletionContext = nil
    }

    private func scheduleCLICompletionScan() {
        completionScanTask?.cancel()
        completionScanTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(45))
            guard !Task.isCancelled else { return }
            self?.refreshCLICompletions()
        }
    }

    private func refreshCLICompletions() {
        guard state.isConnected else {
            cliCompletionContext = nil
            return
        }
        guard let lineBeforeCursor = currentLineBeforeCursor(),
              let parsed = CLICompletionCatalog.parseCommandLine(lineBeforeCursor)
        else {
            cliCompletionContext = nil
            return
        }

        let cmdKey = parsed.command.lowercased()
        let dynamic = remoteCLICompletions[cmdKey] ?? []

        // If typing a flag for an unknown (or unprobed) CLI, probe `<cmd> --help` in the background once per session.
        if parsed.typedToken.hasPrefix("-"),
           remoteCLICompletions[cmdKey] == nil,
           !remoteCLIProbesInFlight.contains(cmdKey)
        {
            probeRemoteCLIHelp(command: parsed.command)
        }

        let matches = CLICompletionCatalog.suggestions(for: parsed, dynamicItems: dynamic)
        if matches.isEmpty {
            cliCompletionContext = nil
        } else {
            cliCompletionContext = CLICompletionContext(
                command: parsed.command,
                typedToken: parsed.typedToken,
                previousToken: parsed.previousToken,
                suggestions: matches
            )
        }
    }

    private func currentLineBeforeCursor() -> String? {
        let terminal = terminalView.getTerminal()
        guard terminal.rows > 0, terminal.cols > 0 else { return nil }
        let cursor = terminal.getCursorLocation()
        guard cursor.y >= 0, cursor.y < terminal.rows,
              let line = terminal.getLine(row: cursor.y)
        else { return nil }

        let rowText = line.translateToString(trimRight: false)
        let prefixCount = min(max(cursor.x, 0), rowText.count)
        var textBeforeCursor = String(rowText.prefix(prefixCount))

        // If the command wrapped from the previous row, include it so we still see the CLI name.
        if cursor.y > 0, line.isWrapped,
           let prevLine = terminal.getLine(row: cursor.y - 1)
        {
            textBeforeCursor = prevLine.translateToString(trimRight: false) + textBeforeCursor
        }
        return textBeforeCursor
    }

    private func probeRemoteCLIHelp(command: String) {
        let key = command.lowercased()
        guard CLICompletionCatalog.isPlausibleCommandName(command),
              !remoteCLIProbesInFlight.contains(key)
        else { return }
        remoteCLIProbesInFlight.insert(key)

        let quoted = LaunchPreset.shQuote(command)
        let remoteCmd = """
        export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"; \
        command -v \(quoted) >/dev/null 2>&1 && \(quoted) --help 2>&1 | head -n 180 || true
        """

        Task { [weak self] in
            guard let self else { return }
            let output = (try? await self.connection.executeCommand(remoteCmd)) ?? ""
            let parsed = CLICompletionCatalog.parseHelpOutput(output, for: command)
            await MainActor.run {
                self.remoteCLIProbesInFlight.remove(key)
                self.remoteCLICompletions[key] = parsed
                if !parsed.isEmpty {
                    self.refreshCLICompletions()
                }
            }
        }
    }

    /// Routes non-keyboard input (accessory bar, composer, snippets, tmux) through `TerminalView.send(data:)`
    /// so SwiftTerm records user input timing, resets scroll freeze, and triggers zero-throttle echo display.
    func sendUserBytes(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        terminalView.send(data: bytes[...])
    }

    func sendText(_ text: String) {
        sendUserBytes(Array(text.utf8))
    }

    func sendBracketedText(_ text: String, submit: Bool = false) {
        terminalView.flushMarkedTextIfNeeded()
        guard !text.isEmpty else {
            if submit { sendUserBytes([0x0D]) }
            return
        }
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{1B}[200~", with: "")
            .replacingOccurrences(of: "\u{1B}[201~", with: "")
        let usesBracketed = terminalView.getTerminal().bracketedPasteMode
        if usesBracketed {
            var payload: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E]
            payload.append(contentsOf: normalized.utf8)
            payload.append(contentsOf: [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E])
            sendUserBytes(payload)
        } else {
            sendText(normalized)
        }
        if submit {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(30))
                self?.sendUserBytes([0x0D])
            }
        }
    }

    func pasteFromClipboard() {
        prefersKeyboardHidden = false
        terminalView.flushMarkedTextIfNeeded()
        if let text = UIPasteboard.general.string, !text.isEmpty {
            sendBracketedText(text, submit: false)
            return
        }
        if UIPasteboard.general.hasImages, let image = UIPasteboard.general.image {
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    let prepared = try await ImageUploadHelper.prepareClipboardImage(image)
                    _ = await self.uploadImageData(
                        prepared.data,
                        fileExtension: prepared.fileExtension,
                        preferredName: prepared.suggestedName,
                        insertIntoTerminal: true
                    )
                } catch {
                    self.notifyToast("Paste image failed: \(error.localizedDescription)", isSuccess: false)
                }
            }
        }
    }

    func sendCommand(_ command: String) {
        sendText(command + "\r")
    }

    func sendTmuxCommand(_ key: String) {
        var bytes: [UInt8] = [0x02]
        bytes.append(contentsOf: key.utf8)
        sendUserBytes(bytes)
    }

    func resize(cols: Int, rows: Int) {
        let clampedCols = max(cols, 20)
        let clampedRows = max(rows, 8)
        guard clampedCols != currentCols || clampedRows != currentRows else { return }
        currentCols = clampedCols
        currentRows = clampedRows
        writerContinuation?.yield(.resize(cols: clampedCols, rows: clampedRows))
    }

    func uploadImageData(
        _ data: Data,
        fileExtension: String,
        preferredName: String? = nil,
        insertIntoTerminal: Bool = true
    ) async -> String? {
        guard state.isConnected else {
            notifyToast("Connect before uploading images", isSuccess: false)
            return nil
        }

        let safeExt = fileExtension.lowercased().filter { $0.isLetter || $0.isNumber }
        let ext = safeExt.isEmpty ? "jpg" : safeExt
        let timestamp = Int(Date().timeIntervalSince1970)
        let uniqueSuffix = UUID().uuidString.prefix(6).lowercased()
        let rawBase = preferredName.map { "\($0)-\(uniqueSuffix)" } ?? "img-\(timestamp)-\(uniqueSuffix)"
        let baseName = rawBase
            .replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "-", options: .regularExpression)
        let fileName = baseName.hasSuffix(".\(ext)") ? baseName : "\(baseName).\(ext)"

        isUploadingImage = true
        uploadStatusText = "Uploading \(fileName)…"
        defer {
            isUploadingImage = false
            uploadStatusText = nil
        }

        do {
            let remotePath = try await connection.uploadData(data, fileName: fileName)
            UIPasteboard.general.string = remotePath
            if insertIntoTerminal {
                let needsQuoting = remotePath.contains(where: { $0.isWhitespace || "\"'\\$&;|<>()[]*?~`!".contains($0) })
                let escaped = needsQuoting ? LaunchPreset.shQuote(remotePath) : remotePath
                sendText(escaped + " ")
                notifyToast("Uploaded & inserted path")
            } else {
                notifyToast("Uploaded to \(remotePath)")
            }
            return remotePath
        } catch {
            notifyToast("Upload failed: \(error.localizedDescription)", isSuccess: false)
            return nil
        }
    }

    func refreshTmuxSessions() async {
        guard state.isConnected else {
            tmuxSessions = []
            tmuxPanes = []
            return
        }
        isLoadingTmux = true
        defer { isLoadingTmux = false }

        do {
            let pathPrefix = LaunchPreset.pathSetup + "; "
            async let sessionsRaw = connection.executeCommand(
                pathPrefix + "tmux list-sessions -F '#{session_name}|#{session_windows}|#{session_attached}|#{session_activity}' 2>/dev/null || true"
            )
            _ = try? await connection.executeCommand(
                pathPrefix + "tmux list-sessions >/dev/null 2>&1 && tmux " + LaunchPreset.tmuxTitleOptions + "refresh-client -S 2>/dev/null || true"
            )
            async let panesRaw = connection.executeCommand(
                pathPrefix + "tmux list-panes -a -F '#{session_name}|#{window_index}|#{window_name}|#{pane_index}|#{pane_id}|#{pane_current_command}|#{pane_current_path}|#{pane_active}|#{window_active}' 2>/dev/null || true"
            )
            let (sessionsText, panesText) = try await (sessionsRaw, panesRaw)
            tmuxSessions = TmuxSession.parse(output: sessionsText)
            tmuxPanes = TmuxPane.parse(output: panesText)
        } catch {
            logger.debug("tmux query failed: \(error.localizedDescription)")
            tmuxSessions = []
            tmuxPanes = []
        }
    }

    func attachTmuxSession(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        activeTmuxSessionName = trimmed
        onPresetChanged?()
        Task { [weak self] in
            await self?.switchOrAttachTmuxOutOfBand(
                targetSession: trimmed,
                prepareScript: nil,
                selectWindow: nil,
                selectPane: nil
            )
            self?.scheduleQuickProcessProbe()
        }
    }

    func selectTmuxPane(_ pane: TmuxPane) {
        activeTmuxSessionName = pane.sessionName
        onPresetChanged?()
        Task { [weak self] in
            await self?.switchOrAttachTmuxOutOfBand(
                targetSession: pane.sessionName,
                prepareScript: nil,
                selectWindow: pane.windowIndex,
                selectPane: pane.paneID
            )
            self?.scheduleQuickProcessProbe()
        }
    }

    var currentWindowPanes: [TmuxPane] {
        let inSession = tmuxPanes.filter { pane in
            activeTmuxSessionName.map { pane.sessionName == $0 } ?? true
        }
        guard let sessionName = activeTmuxSessionName ?? inSession.first(where: \.isActiveWindow)?.sessionName else { return [] }
        return inSession.filter { $0.sessionName == sessionName && $0.isActiveWindow }
    }

    enum PaneAction {
        case splitRight, splitDown, zoom, focus(TmuxPane), close(TmuxPane)
    }

    func performPaneAction(_ action: PaneAction) async {
        guard state.isConnected else { return }
        let target = activeTmuxSessionName.map { " -t \(LaunchPreset.shQuote($0))" } ?? ""
        let command: String
        switch action {
        case .splitRight: command = "split-window -h\(target) -c '#{pane_current_path}'"
        case .splitDown: command = "split-window -v\(target) -c '#{pane_current_path}'"
        case .zoom: command = "resize-pane -Z\(target)"
        case .focus(let pane):
            let id = LaunchPreset.shQuote(pane.paneID)
            command = "select-window -t \(id) \\; select-pane -t \(id)"
        case .close(let pane):
            command = "kill-pane -t \(LaunchPreset.shQuote(pane.paneID))"
        }
        let pathPrefix = LaunchPreset.pathSetup + "; "
        _ = try? await connection.executeCommand(pathPrefix + "tmux " + command + " 2>/dev/null || true")
        await refreshTmuxSessions()
    }

    func toggleSyncPanes() async {
        guard state.isConnected else { return }
        let target = activeTmuxSessionName.map { " -t \(LaunchPreset.shQuote($0))" } ?? ""
        let pathPrefix = LaunchPreset.pathSetup + "; "
        _ = try? await connection.executeCommand(pathPrefix + "tmux setw\(target) synchronize-panes 2>/dev/null || true")
        notifyToast("Toggled sync panes")
    }

    func createTmuxSession(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = trimmed.isEmpty ? "work" : trimmed
        activeTmuxSessionName = target
        onPresetChanged?()
        let quoted = LaunchPreset.shQuote(target)
        let prepare = "\(LaunchPreset.tmuxPrefix)if ! tmux has-session -t \(quoted) 2>/dev/null; then tmux new-session -d -s \(quoted); fi"
        Task { [weak self] in
            await self?.switchOrAttachTmuxOutOfBand(
                targetSession: target,
                prepareScript: prepare,
                selectWindow: nil,
                selectPane: nil
            )
            self?.scheduleQuickProcessProbe()
        }
    }

    private func switchOrAttachTmuxOutOfBand(
        targetSession: String,
        prepareScript: String?,
        selectWindow: Int?,
        selectPane: String?
    ) async {
        guard state.isConnected else { return }
        let qTarget = LaunchPreset.shQuote(targetSession)
        let qCurrent = activeTmuxSessionName.map(LaunchPreset.shQuote)
        let findClientCmd: String
        if let qCurrent, qCurrent != qTarget {
            findClientCmd = "CLIENT=\"$(tmux list-clients -t \(qCurrent) -F '#{client_tty}' 2>/dev/null | head -n 1)\"; [ -n \"$CLIENT\" ] || CLIENT=\"$(tmux list-clients -F '#{client_tty}' 2>/dev/null | head -n 1)\""
        } else {
            findClientCmd = "CLIENT=\"$(tmux list-clients -F '#{client_tty}' 2>/dev/null | head -n 1)\""
        }

        var paneCmds = ""
        if let selectWindow, let selectPane {
            let qWindow = LaunchPreset.shQuote("\(targetSession):\(selectWindow)")
            let qPane = LaunchPreset.shQuote(selectPane)
            paneCmds = "tmux select-window -t \(qWindow) 2>/dev/null || true; tmux select-pane -t \(qPane) 2>/dev/null || true"
        }

        let setupLine = prepareScript ?? "tmux start-server \\; set -gq mouse on \\; set -asq terminal-features ',xterm-256color:hyperlinks' 2>/dev/null || true"
        let script = """
        \(LaunchPreset.pathSetup)
        \(setupLine)
        \(paneCmds)
        \(findClientCmd)
        if [ -n "$CLIENT" ]; then
          if tmux switch-client -c "$CLIENT" -t \(qTarget) 2>/dev/null; then
            echo MUX_SWITCHED
          else
            echo MUX_ATTACH
          fi
        else
          echo MUX_ATTACH
        fi
        """

        let output = (try? await connection.executeCommand(script)) ?? ""
        if !output.contains("MUX_SWITCHED") {
            if let selectWindow, let selectPane {
                let qWindow = LaunchPreset.shQuote("\(targetSession):\(selectWindow)")
                let qPane = LaunchPreset.shQuote(selectPane)
                sendCommand("\(LaunchPreset.tmuxPrefix)select-window -t \(qWindow) \\; select-pane -t \(qPane) \\; attach-session -t \(qTarget)")
            } else {
                sendCommand("\(LaunchPreset.tmuxPrefix)new-session -A -s \(qTarget)")
            }
        }
        await refreshTmuxSessions()
    }

    func switchToCLIProfile(_ profile: CLIAccountProfile) async {
        guard state.isConnected else { return }
        isSwitchingProfile = true
        defer { isSwitchingProfile = false }

        let target = LaunchPreset.shQuote(profile.tmuxSessionName)
        let findClientCmd: String
        if let current = activeTmuxSessionName, !current.isEmpty {
            let qCurrent = LaunchPreset.shQuote(current)
            findClientCmd = "CLIENT=\"$(tmux list-clients -t \(qCurrent) -F '#{client_tty}' 2>/dev/null | head -n 1)\"; [ -n \"$CLIENT\" ] || CLIENT=\"$(tmux list-clients -F '#{client_tty}' 2>/dev/null | head -n 1)\""
        } else {
            findClientCmd = "CLIENT=\"$(tmux list-clients -F '#{client_tty}' 2>/dev/null | head -n 1)\""
        }

        let script = """
        \(profile.ensureSessionScript())
        \(findClientCmd)
        if [ -n "$CLIENT" ]; then
          if tmux switch-client -c "$CLIENT" -t \(target) 2>/dev/null; then
            echo MUX_SWITCHED
          else
            echo MUX_ATTACH
          fi
        else
          echo MUX_ATTACH
        fi
        """

        do {
            let output = try await connection.executeCommand(script)
            activePreset = .cliProfile(profile)
            activeTmuxSessionName = profile.tmuxSessionName
            onPresetChanged?()
            liveActivity.didSelectPreset(.cliProfile(profile))

            if !output.contains("MUX_SWITCHED") {
                sendCommand(profile.attachOrCreateCommand())
            }
            notifyToast("Switched to \(profile.displayTitle)")
            await refreshTmuxSessions()
        } catch {
            logger.error("CLI profile switch failed: \(error.localizedDescription)")
            activePreset = .cliProfile(profile)
            activeTmuxSessionName = profile.tmuxSessionName
            onPresetChanged?()
            liveActivity.didSelectPreset(.cliProfile(profile))
            notifyToast("Profile setup failed: \(error.localizedDescription)", isSuccess: false)
            sendCommand(profile.attachOrCreateCommand())
        }
    }

    func resetCLIProfile(_ profile: CLIAccountProfile) async {
        guard state.isConnected else { return }
        do {
            _ = try await connection.executeCommand(profile.resetProfileScript())
            if activeTmuxSessionName == profile.tmuxSessionName {
                activeTmuxSessionName = nil
                onPresetChanged?()
            }
            notifyToast("Reset login for \(profile.displayTitle)")
            await refreshTmuxSessions()
        } catch {
            notifyToast("Reset failed: \(error.localizedDescription)", isSuccess: false)
        }
    }

    func killTmuxSession(_ name: String) async {
        let qName = LaunchPreset.shQuote(name)
        _ = try? await connection.executeCommand("\(LaunchPreset.pathSetup); tmux kill-session -t \(qName) 2>/dev/null || true")
        if activeTmuxSessionName == name {
            activeTmuxSessionName = nil
            onPresetChanged?()
        }
        await refreshTmuxSessions()
    }

    func renameTmuxSession(_ oldName: String, to newName: String) async {
        let trimmedNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedNew.isEmpty else { return }
        let qOld = LaunchPreset.shQuote(oldName)
        let qNew = LaunchPreset.shQuote(trimmedNew)
        _ = try? await connection.executeCommand("\(LaunchPreset.pathSetup); tmux rename-session -t \(qOld) \(qNew) 2>/dev/null || true")
        if activeTmuxSessionName == oldName {
            activeTmuxSessionName = trimmedNew
            onPresetChanged?()
        }
        await refreshTmuxSessions()
    }

    func capturePaneOutput(target: String? = nil, lines: Int = 500) async -> String {
        guard state.isConnected else { return "" }
        let targetFlag = target.map { " -t \(LaunchPreset.shQuote($0))" } ?? ""
        let cmd = "\(LaunchPreset.pathSetup); tmux capture-pane -p -J -S -\(lines)\(targetFlag) 2>/dev/null || true"
        return (try? await connection.executeCommand(cmd)) ?? ""
    }

    func executeRemoteCommand(_ command: String) async throws -> String {
        guard state.isConnected else { return "" }
        return try await connection.executeCommand(command)
    }

    private func reportAgentFinished(agentName: String) {
        agentReplyTask?.cancel()
        agentReplyTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled else { return }
            let reply = await self.captureLatestAgentReply()
            guard !Task.isCancelled else { return }
            guard let message = reply, message != self.lastReportedAgentReply else { return }
            self.lastReportedAgentReply = message
            NotificationService.notifyAgentFinished(
                sessionID: self.id,
                deviceName: self.device.name,
                agentName: agentName,
                message: message
            )
        }
    }

    private func captureLatestAgentReply() async -> String? {
        if remoteHasTmux != false, let target = activeTmuxSessionName, state.isConnected {
            let captured = await capturePaneOutput(target: target, lines: 400)
            if let reply = AgentReplyExtractor.latestReply(from: captured.components(separatedBy: "\n")) {
                return reply
            }
        }
        let data = terminalView.getTerminal().getBufferAsData(kind: .active)
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n").suffix(400)
        return AgentReplyExtractor.latestReply(from: Array(lines))
    }

    func visibleScreenLines() -> [String] {
        let terminal = terminalView.getTerminal()
        guard terminal.rows > 0 else { return [] }
        var lines: [String] = []
        lines.reserveCapacity(terminal.rows)
        for row in 0..<terminal.rows {
            guard let line = terminal.getLine(row: row) else { continue }
            lines.append(line.translateToString(trimRight: true))
        }
        return lines
    }

    func clearBufferSearch() {
        terminalView.clearSearch()
    }

    @discardableResult
    func findNextInBuffer(_ query: String) -> Bool {
        terminalView.findNext(query)
    }

    @discardableResult
    func findPreviousInBuffer(_ query: String) -> Bool {
        terminalView.findPrevious(query)
    }

    func searchMatchSummaryInBuffer(_ query: String) -> (index: Int, total: Int) {
        terminalView.searchMatchSummary(query)
    }

    func launchPreset(_ preset: LaunchPreset) {
        activePreset = preset
        let targetSession = preset.targetTmuxSessionName(defaultTmuxSession: device.defaultTmuxSession)
        activeTmuxSessionName = targetSession
        onPresetChanged?()
        liveActivity.didSelectPreset(preset)

        if let targetSession,
           let prepare = preset.outOfBandTmuxPrepareScript(
               defaultTmuxSession: device.defaultTmuxSession,
               sessionNameOverride: targetSession
           )
        {
            Task { [weak self] in
                await self?.switchOrAttachTmuxOutOfBand(
                    targetSession: targetSession,
                    prepareScript: prepare,
                    selectWindow: nil,
                    selectPane: nil
                )
                self?.scheduleQuickProcessProbe()
            }
            return
        }

        guard let command = preset.command(tmuxSession: device.defaultTmuxSession, sessionNameOverride: targetSession) else {
            scheduleQuickProcessProbe()
            return
        }
        sendCommand(command)
        scheduleQuickProcessProbe()
    }

    func updateTerminalTitle(_ title: String) {
        terminalTitle = title
        liveActivity.didUpdateTitle(title)
    }

    func notifyClipboardCopied(_ text: String) {
        let preview = text.trimmingCharacters(in: .whitespacesAndNewlines)
        notifyToast(preview.isEmpty ? "Copied to Clipboard" : "Copied: \(String(preview.prefix(36)))")
    }

    func notifyToast(_ message: String, isSuccess: Bool = true) {
        _ = isSuccess
        clipboardToast = message
        clipboardToastTask?.cancel()
        clipboardToastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.4))
            if !Task.isCancelled {
                self?.clipboardToast = nil
            }
        }
    }

    func dismissLinkBanner() {
        linkBannerTask?.cancel()
        latestLinkBanner = nil
    }

    private func startConnection(isReconnect: Bool = false) {
        connectionEpoch &+= 1
        let priorRun = runTask
        priorRun?.cancel()
        outputConsumerTask?.cancel()
        outputContinuation?.finish()
        userInitiatedDisconnect = false
        remoteHasTmux = nil
        state = .connecting
        lastError = nil
        if isReconnect {
            liveActivity.willReconnect()
        } else {
            liveActivity.startConnecting()
        }

        let isCustomPreset: Bool
        if case .custom = activePreset {
            isCustomPreset = true
        } else {
            isCustomPreset = false
        }
        let initialPlan = LaunchPlan(
            resolvedSessionName: activeTmuxSessionName,
            presetCommand: activePreset.command(
                tmuxSession: device.defaultTmuxSession,
                sessionNameOverride: activeTmuxSessionName
            ),
            presetSetupScript: activePreset.setupScript(sessionNameOverride: activeTmuxSessionName),
            isCustomPreset: isCustomPreset
        )

        let freshListCommand: String?
        let resolveFreshPlan: (@MainActor @Sendable (Set<String>) -> LaunchPlan)?
        if needsFreshRemoteTmuxSession,
           activePreset.prefersIsolatedSessionPerTab,
           let baseName = activePreset.targetTmuxSessionName(defaultTmuxSession: device.defaultTmuxSession)
        {
            let preset = activePreset
            let defaultSession = device.defaultTmuxSession
            let preferredSession = activeTmuxSessionName
            freshListCommand = "\(LaunchPreset.pathSetup); tmux list-sessions -F '#{session_name}' 2>/dev/null || true"
            resolveFreshPlan = { [weak self] existingSet in
                let chosen = LaunchPreset.resolveFreshSessionName(
                    baseName: baseName,
                    preferred: preferredSession,
                    existingRemoteSessions: existingSet
                )
                if let self {
                    self.needsFreshRemoteTmuxSession = false
                    if self.activeTmuxSessionName != chosen {
                        self.activeTmuxSessionName = chosen
                        self.onPresetChanged?()
                    }
                }
                return LaunchPlan(
                    resolvedSessionName: chosen,
                    presetCommand: preset.command(
                        tmuxSession: defaultSession,
                        sessionNameOverride: chosen
                    ),
                    presetSetupScript: preset.setupScript(sessionNameOverride: chosen),
                    isCustomPreset: isCustomPreset
                )
            }
        } else {
            freshListCommand = nil
            resolveFreshPlan = nil
        }

        let config = ConnectionConfig(
            host: device.host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: device.port,
            username: device.username.trimmingCharacters(in: .whitespacesAndNewlines),
            authMethod: device.authMethod,
            password: currentPassword,
            privateKeyPEM: privateKeyMaterial?.pem,
            privateKeyPassphrase: privateKeyMaterial?.passphrase,
            initialCols: currentCols,
            initialRows: currentRows,
            initialLaunchPlan: initialPlan,
            freshSessionListCommand: freshListCommand,
            resolveFreshLaunchPlan: resolveFreshPlan,
            verifyHostKeys: verifyHostKeysEnabled
        )

        var streamContinuation: AsyncStream<OutboundAction>.Continuation!
        let outboundStream = AsyncStream<OutboundAction> { continuation in
            streamContinuation = continuation
        }
        self.writerContinuation = streamContinuation

        var inboundContinuation: AsyncStream<[UInt8]>.Continuation!
        let inboundStream = AsyncStream<[UInt8]> { continuation in
            inboundContinuation = continuation
        }
        self.outputContinuation = inboundContinuation

        outputConsumerTask = Task { @MainActor [weak self] in
            for await bytes in inboundStream {
                if Task.isCancelled { break }
                self?.feedBytes(bytes)
            }
        }

        let actor = connection
        let runID = UUID()
        let epoch = connectionEpoch
        runTask = Task { [weak self] in
            await actor.close()
            _ = await priorRun?.value
            guard !Task.isCancelled else {
                inboundContinuation.finish()
                return
            }

            do {
                try await actor.run(
                    runID: runID,
                    config: config,
                    outboundStream: outboundStream,
                    outputContinuation: inboundContinuation,
                    onConnected: { [weak self] in
                        Task { @MainActor in
                            guard let self, self.connectionEpoch == epoch,
                                  self.state == .connecting else { return }
                            self.reconnectAttempts = 0
                            self.state = .connected
                            self.connectedAt = Date()
                            self.liveActivity.didConnect()
                            self.startProcessMonitor()
                        }
                    }
                )
                inboundContinuation.finish()
                if !Task.isCancelled {
                    self?.handleUnexpectedDrop(reason: "Session closed", allowReconnect: true)
                }
            } catch is CancellationError {
                inboundContinuation.finish()
            } catch {
                inboundContinuation.finish()
                guard !Task.isCancelled, self?.connectionEpoch == epoch else { return }
                if Self.isConnectTimeoutError(error),
                   HostKeyPromptCoordinator.shared.hasChallenge(host: config.host, port: config.port)
                {
                    let approved = await HostKeyPromptCoordinator.shared.awaitResolution(
                        host: config.host,
                        port: config.port
                    )
                    guard !Task.isCancelled, let self, self.connectionEpoch == epoch else { return }
                    if approved {
                        self.startConnection(isReconnect: true)
                    } else {
                        self.handleUnexpectedDrop(
                            reason: HostKeyValidationError.rejected.localizedDescription,
                            allowReconnect: false
                        )
                    }
                    return
                }
                let message = Self.friendlyError(error)
                let shouldRetry = Self.isTransientNetworkError(error)
                self?.handleUnexpectedDrop(reason: message, allowReconnect: shouldRetry)
            }
        }
    }

    private func handleUnexpectedDrop(reason: String, allowReconnect: Bool) {
        processMonitorTask?.cancel()
        processMonitorTask = nil
        quickProbeTask?.cancel()
        quickProbeTask = nil
        completionScanTask?.cancel()
        completionScanTask = nil
        cliCompletionContext = nil
        lastError = reason
        state = .disconnected(reason)
        liveActivity.didDisconnect(reason: reason)
        feedStatusLine("\r\n\u{1B}[31m[mux] \(reason)\u{1B}[0m\r\n")

        guard allowReconnect,
              effectiveAutoReconnectEnabled,
              !userInitiatedDisconnect,
              reconnectAttempts < 3
        else { return }

        reconnectAttempts += 1
        let delaySeconds = Double(1 << (reconnectAttempts - 1)) * 1.5
        feedStatusLine("\u{1B}[90m[mux] Reconnecting in \(Int(delaySeconds.rounded()))s (attempt \(reconnectAttempts)/3)…\u{1B}[0m\r\n")

        reconnectTask?.cancel()
        let epoch = connectionEpoch
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delaySeconds))
            guard !Task.isCancelled, let self,
                  self.checkIsCurrent(epoch: epoch, isAutomatic: true) else { return }
            if case .disconnected = self.state {
                self.startConnection()
            }
        }
    }

    private func startProcessMonitor() {
        processMonitorTask?.cancel()
        processMonitorTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            while !Task.isCancelled {
                guard let self, self.state.isConnected else { break }
                if self.remoteHasTmux != false {
                    await self.probeForegroundProcess()
                }
                let interval: Duration = self.activeTmuxSessionName != nil ? .seconds(3) : .seconds(6)
                try? await Task.sleep(for: interval)
            }
        }
    }

    private func scheduleQuickProcessProbe() {
        guard state.isConnected, remoteHasTmux != false else { return }
        quickProbeTask?.cancel()
        quickProbeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, self.state.isConnected else { return }
            await self.probeForegroundProcess()
        }
    }

    private func probeForegroundProcess() async {
        guard state.isConnected, remoteHasTmux != false else { return }
        let quotedTarget = LaunchPreset.shQuote(activeTmuxSessionName ?? "")
        let script = """
        \(LaunchPreset.pathSetup)
        if ! command -v tmux >/dev/null 2>&1; then
          printf '__MUX_NO_TMUX__\\n'
          exit 0
        fi
        TARGET=\(quotedTarget)
        INFO=""
        if [ -n "$TARGET" ]; then
          INFO="$(tmux display-message -p -t "$TARGET" '#{pane_id}|#{pane_tty}|#{pane_pid}|#{pane_current_command}' 2>/dev/null)"
        fi
        if [ -z "$INFO" ]; then
          INFO="$(tmux list-panes -a -F '#{session_attached}|#{window_active}|#{pane_active}|#{pane_id}|#{pane_tty}|#{pane_pid}|#{pane_current_command}' 2>/dev/null | awk -F'|' '$1>0 && $2==1 && $3==1 {print $4"|"$5"|"$6"|"$7; exit}')"
        fi
        [ -n "$INFO" ] || exit 0
        PANE_ID="$(printf '%s' "$INFO" | cut -d'|' -f1)"
        TTY="$(printf '%s' "$INFO" | cut -d'|' -f2 | sed 's|^/dev/||')"
        PPID_PANE="$(printf '%s' "$INFO" | cut -d'|' -f3)"
        PCMD="$(printf '%s' "$INFO" | cut -d'|' -f4)"
        printf 'PANE|%s|%s\\n' "$PPID_PANE" "$PCMD"
        ps -ww -t "$TTY" -o pid=,ppid=,stat=,args= 2>/dev/null || ps -t "$TTY" -o pid=,ppid=,stat=,args= 2>/dev/null
        printf '===SCREEN===\\n'
        tmux capture-pane -p -t "$PANE_ID" 2>/dev/null | awk 'NF' | tail -n 15
        """

        do {
            let output = try await connection.executeCommand(script)
            guard state.isConnected else { return }
            if output.contains("__MUX_NO_TMUX__") {
                remoteHasTmux = false
                return
            }
            remoteHasTmux = true
            let hint = liveActivity.expectedAgentHint
            if let parsed = RemoteForegroundProcess.parse(
                probeOutput: output,
                expectedAgentName: hint?.name,
                expectedAgentBinary: hint?.binary
            ) {
                liveActivity.didObserveRemoteProcess(parsed)
            }
        } catch {
            // Keep existing state if a single probe fails
        }
    }

    private func feedBytes(_ bytes: [UInt8]) {
        terminalView.feed(byteArray: bytes[...])
        scheduleCLICompletionScan()

        // Arm a short safety check only when exiting synchronized output (\e[?2026l)
        // in case a frame was suppressed right at the boundary.
        let syncActive = terminalView.getTerminal().synchronizedOutputActive
        if wasSynchronizedOutputActive && !syncActive {
            syncWatchdogTask?.cancel()
            syncWatchdogTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(35))
                guard !Task.isCancelled, let self else { return }
                if !self.terminalView.getTerminal().synchronizedOutputActive {
                    self.terminalView.forceRedraw()
                }
            }
        }
        wasSynchronizedOutputActive = syncActive

        // Batch link scanning and Live Activity ANSI stripping off the keystroke hot path
        pendingAnalysisBytes.append(contentsOf: bytes)
        if pendingAnalysisBytes.count >= 8192 {
            flushPendingAnalysis()
        } else {
            analysisTask?.cancel()
            analysisTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(110))
                guard !Task.isCancelled else { return }
                self?.flushPendingAnalysis()
            }
        }
    }

    private func flushPendingAnalysis() {
        guard !pendingAnalysisBytes.isEmpty else { return }
        let chunk = pendingAnalysisBytes
        pendingAnalysisBytes.removeAll(keepingCapacity: true)
        extractLinks(from: chunk)
        liveActivity.didReceiveOutput(chunk)
        scheduleScreenLinkScan()
    }

    private func scheduleScreenLinkScan() {
        screenScanTask?.cancel()
        screenScanTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            self?.scanScreenForLinks()
        }
    }

    private static let urlCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~:/?#[]@!$&'()*+,;=%")
    private static let borderCharacters = CharacterSet(charactersIn: " \t│┃║|")
    private static let screenURLRegex = try? NSRegularExpression(pattern: #"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+"#)
    private static let osc8Regex = try? NSRegularExpression(pattern: #"\u{1B}\]8;[^;\u{07}\u{1B}]*;(https?://[^\u{07}\u{1B}\s]+)(?:\u{07}|\u{1B}\\)"#)
    private static let oscStripRegex = try? NSRegularExpression(pattern: #"\u{1B}\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\)"#)
    private static let csiStripRegex = try? NSRegularExpression(pattern: #"\u{1B}\[[0-9;?]*[ -/]*[@-~]"#)
    private static let wrapRegex = try? NSRegularExpression(pattern: #"(https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+)[ \t]*[│┃║]?[ \t]*\n[ \t]*[│┃║]?[ \t]*([A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+)"#)
    private static let chunkURLRegex = try? NSRegularExpression(pattern: #"(?<![A-Za-z0-9%=])https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+"#)

    private func scanScreenForLinks() {
        let terminal = terminalView.getTerminal()
        let cols = terminal.cols
        guard cols > 0, terminal.rows > 0 else { return }
        var lines: [String] = []
        lines.reserveCapacity(terminal.rows)
        for row in 0..<terminal.rows {
            guard let line = terminal.getLine(row: row) else { continue }
            lines.append(line.translateToString(trimRight: true))
        }

        var joined = ""
        var index = 0
        while index < lines.count {
            var current = lines[index]
            var lastRow = current
            while index + 1 < lines.count, Self.endsWithWrappedURL(lastRow, cols: cols) {
                let next = lines[index + 1].trimmingCharacters(in: Self.borderCharacters)
                guard let first = next.unicodeScalars.first, Self.urlCharacters.contains(first) else { break }
                current = current.trimmingTrailing(Self.borderCharacters) + next
                lastRow = lines[index + 1]
                index += 1
            }
            joined += current + "\n"
            index += 1
        }

        guard let regex = Self.screenURLRegex else { return }
        let range = NSRange(joined.startIndex..., in: joined)
        for match in regex.matches(in: joined, range: range) {
            if let r = Range(match.range, in: joined) {
                recordDetectedURLString(String(joined[r]))
            }
        }
    }

    private static func endsWithWrappedURL(_ line: String, cols: Int) -> Bool {
        let trimmed = line.trimmingTrailing(borderCharacters)
        guard trimmed.count >= cols - 4 else { return false }
        let token = trimmed.split(separator: " ").last.map(String.init) ?? ""
        guard token.count >= 8, token.unicodeScalars.allSatisfy({ urlCharacters.contains($0) }) else { return false }
        return token.contains("://") || line.contains("http") || token.contains("%")
    }

    private func extractLinks(from bytes: [UInt8]) {
        let chunk = String(decoding: bytes, as: UTF8.self)
        guard !chunk.isEmpty else { return }

        let oscCombined = oscScanTail + chunk
        oscScanTail = String(oscCombined.suffix(8192))

        if let osc8Regex = Self.osc8Regex {
            let fullRange = NSRange(oscCombined.startIndex..., in: oscCombined)
            for match in osc8Regex.matches(in: oscCombined, range: fullRange) {
                if let urlRange = Range(match.range(at: 1), in: oscCombined) {
                    recordDetectedURLString(String(oscCombined[urlRange]))
                }
            }
        }

        var cleaned = chunk
        if let oscStripRegex = Self.oscStripRegex {
            cleaned = oscStripRegex.stringByReplacingMatches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned), withTemplate: "")
        }
        if let csiStripRegex = Self.csiStripRegex {
            cleaned = csiStripRegex.stringByReplacingMatches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned), withTemplate: "")
        }
        cleaned = cleaned.replacingOccurrences(of: "\r", with: "")

        let combined = urlScanTail + cleaned
        urlScanTail = String(combined.suffix(2048))

        var unwrapped = combined
        if let wrapRegex = Self.wrapRegex {
            for _ in 0..<12 {
                let range = NSRange(unwrapped.startIndex..., in: unwrapped)
                let next = wrapRegex.stringByReplacingMatches(in: unwrapped, range: range, withTemplate: "$1$2")
                if next == unwrapped { break }
                unwrapped = next
            }
        }

        guard let urlRegex = Self.chunkURLRegex else { return }
        let range = NSRange(unwrapped.startIndex..., in: unwrapped)
        for match in urlRegex.matches(in: unwrapped, range: range) {
            if let matchRange = Range(match.range, in: unwrapped) {
                recordDetectedURLString(String(unwrapped[matchRange]))
            }
        }
    }

    private func recordDetectedURLString(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;)>]\"'│┃║"))
        guard let cleanURL = URL(string: trimmed),
              let scheme = cleanURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = cleanURL.host, !host.isEmpty
        else { return }

        let abs = cleanURL.absoluteString

        if detectedLinks.contains(where: { $0.url.absoluteString.hasPrefix(abs) && $0.url.absoluteString.count >= abs.count }) {
            return
        }

        detectedLinks.removeAll { existing in
            let existingStr = existing.url.absoluteString
            return abs.hasPrefix(existingStr) || existingStr == abs
        }

        let item = DetectedLink(url: cleanURL, detectedAt: Date())
        detectedLinks.insert(item, at: 0)
        if detectedLinks.count > 25 {
            detectedLinks.removeLast(detectedLinks.count - 25)
        }

        if Date().timeIntervalSince(connectedAt) >= 2.0 {
            latestLinkBanner = item
            linkBannerTask?.cancel()
            linkBannerTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                if !Task.isCancelled {
                    self?.latestLinkBanner = nil
                }
            }
        }
    }

    private func feedStatusLine(_ text: String) {
        terminalView.feed(byteArray: Array(text.utf8)[...])
    }

    private static func isConnectTimeoutError(_ error: Error) -> Bool {
        String(describing: error).contains("connectTimeout")
    }

    private static func isTransientNetworkError(_ error: Error) -> Bool {
        if error is HostKeyValidationError || error is SSHKeyServiceError { return false }
        let raw = String(describing: error)
        if raw.contains("allAuthenticationOptionsFailed") || raw.contains("authentication") {
            return false
        }
        return true
    }

    private static func friendlyError(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let desc = localized.errorDescription {
            return desc
        }
        let raw = String(describing: error)
        if raw.contains("allAuthenticationOptionsFailed") || raw.contains("authentication") {
            return "Authentication failed. Check your username, password, or SSH key."
        }
        if raw.contains("connectTimeout") {
            return "Connection timed out. Verify Tailscale or Wi-Fi connectivity and host address."
        }
        if raw.contains("connectionRefused") {
            return "Connection refused. Ensure sshd is running on this device."
        }
        return error.localizedDescription
    }
}

private extension String {
    func trimmingTrailing(_ set: CharacterSet) -> String {
        var scalars = unicodeScalars[...]
        while let last = scalars.last, set.contains(last) {
            scalars = scalars.dropLast()
        }
        return String(String.UnicodeScalarView(scalars))
    }
}
