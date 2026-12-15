import UIKit
import SwiftTerm

@MainActor
final class MuxSelectionHandleView: UIView {
    enum Edge {
        case start
        case end
    }

    let edge: Edge
    var onDragBegan: ((Edge) -> Void)?
    var onDragChanged: ((Edge, CGPoint) -> Void)?
    var onDragEnded: ((Edge) -> Void)?

    private let stemView = UIView()
    private let knobView = UIView()
    private(set) var panGesture: UIPanGestureRecognizer!

    private let knobDiameter: CGFloat = 11
    private let stemWidth: CGFloat = 2
    private var lineHeight: CGFloat = 18

    init(edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        isUserInteractionEnabled = true
        backgroundColor = .clear

        stemView.isUserInteractionEnabled = false
        stemView.layer.cornerRadius = 1
        addSubview(stemView)

        knobView.isUserInteractionEnabled = false
        knobView.layer.cornerRadius = knobDiameter / 2
        knobView.layer.shadowColor = UIColor.black.cgColor
        knobView.layer.shadowOpacity = 0.25
        knobView.layer.shadowRadius = 2
        knobView.layer.shadowOffset = CGSize(width: 0, height: 1)
        addSubview(knobView)

        panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        panGesture.name = edge == .start ? "mux.handleStartPan" : "mux.handleEndPan"
        panGesture.maximumNumberOfTouches = 1
        panGesture.cancelsTouchesInView = true
        addGestureRecognizer(panGesture)

        updateTint()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateTint()
    }

    private func updateTint() {
        let color = tintColor ?? .systemBlue
        stemView.backgroundColor = color
        knobView.backgroundColor = color
    }

    func update(anchor: CGPoint, lineHeight: CGFloat) {
        self.lineHeight = max(lineHeight, 12)
        let hitWidth: CGFloat = 44
        let hitHeight = max(44, self.lineHeight + knobDiameter * 2 + 12)
        bounds = CGRect(x: 0, y: 0, width: hitWidth, height: hitHeight)
        center = CGPoint(x: anchor.x, y: anchor.y + self.lineHeight / 2)

        let centerX = bounds.midX
        let stemTop = (bounds.height - self.lineHeight) / 2
        stemView.frame = CGRect(
            x: centerX - stemWidth / 2,
            y: stemTop,
            width: stemWidth,
            height: self.lineHeight
        )

        let knobY: CGFloat = edge == .start
            ? stemTop - knobDiameter + 1
            : stemTop + self.lineHeight - 1
        knobView.frame = CGRect(
            x: centerX - knobDiameter / 2,
            y: knobY,
            width: knobDiameter,
            height: knobDiameter
        )
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        guard let coordinateSpace = superview else { return }
        let rawPoint = recognizer.location(in: coordinateSpace)
        let adjustedPoint = CGPoint(
            x: rawPoint.x,
            y: edge == .start ? rawPoint.y + lineHeight * 0.25 : rawPoint.y - lineHeight * 0.25
        )
        switch recognizer.state {
        case .began:
            onDragBegan?(edge)
            onDragChanged?(edge, adjustedPoint)
        case .changed:
            onDragChanged?(edge, adjustedPoint)
        case .ended, .cancelled, .failed:
            onDragEnded?(edge)
        default:
            break
        }
    }
}

@MainActor
final class MuxSelectionOverlayView: UIView {
    let startHandle = MuxSelectionHandleView(edge: .start)
    let endHandle = MuxSelectionHandleView(edge: .end)

    var isDraggingHandle: Bool {
        let activeStates: Set<UIGestureRecognizer.State> = [.began, .changed]
        return activeStates.contains(startHandle.panGesture.state)
            || activeStates.contains(endHandle.panGesture.state)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = false
        startHandle.isHidden = true
        endHandle.isHidden = true
        addSubview(startHandle)
        addSubview(endHandle)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01 else { return nil }
        for handle in [endHandle, startHandle] where !handle.isHidden {
            let local = convert(point, to: handle)
            if handle.bounds.contains(local) {
                return handle
            }
        }
        return nil
    }

    func updateHandles(startRect: CGRect?, endRect: CGRect?) {
        if let startRect, let endRect {
            startHandle.isHidden = false
            endHandle.isHidden = false
            startHandle.update(anchor: CGPoint(x: startRect.minX, y: startRect.minY), lineHeight: startRect.height)
            endHandle.update(anchor: CGPoint(x: endRect.maxX, y: endRect.minY), lineHeight: endRect.height)
        } else {
            startHandle.isHidden = true
            endHandle.isHidden = true
        }
    }
}

@MainActor
final class NativeWheelScrollDriver: NSObject, UIGestureRecognizerDelegate {
    private weak var terminalView: MuxTerminalView?
    private weak var wheelPan: UIPanGestureRecognizer?
    private var wheelRemainder: CGFloat = 0
    private var wheelVelocity: CGFloat = 0
    private var wheelLocation: CGPoint = .zero
    private var momentumLink: CADisplayLink?
    private var displayLinkProxy: DisplayLinkProxy?
    private var lastMomentumTimestamp: CFTimeInterval = 0

    private final class DisplayLinkProxy: NSObject {
        weak var driver: NativeWheelScrollDriver?
        init(driver: NativeWheelScrollDriver) {
            self.driver = driver
        }
        @objc func step(_ link: CADisplayLink) {
            Task { @MainActor [weak self] in
                self?.driver?.stepMomentum(link)
            }
        }
    }

    isolated deinit {
        momentumLink?.invalidate()
    }

    func attach(to view: MuxTerminalView) {
        if let existing = terminalView, existing !== view {
            detach()
        }
        terminalView = view

        view.gestureRecognizers?
            .filter { $0.name == "mux.nativeWheel" || $0.name == "mux.wheel" }
            .forEach { view.removeGestureRecognizer($0) }

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleWheelPan(_:)))
        pan.name = "mux.nativeWheel"
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = self
        view.addGestureRecognizer(pan)
        wheelPan = pan
    }

    func detach() {
        stopMomentum()
        if let view = terminalView, let pan = wheelPan {
            view.removeGestureRecognizer(pan)
        }
        wheelPan = nil
        terminalView = nil
    }

    func stopMomentum() {
        momentumLink?.invalidate()
        momentumLink = nil
        displayLinkProxy = nil
        wheelVelocity = 0
        wheelRemainder = 0
    }

    private var wantsWheelScrolling: Bool {
        guard let view = terminalView else { return false }
        let terminal = view.getTerminal()
        return view.allowMouseReporting
            && !view.hasActiveSelection
            && !view.isSelectionMode
            && !view.isDraggingSelectionHandle
            && terminal.mouseMode != .off
    }

    private var wheelStep: CGFloat {
        guard let view = terminalView else { return 24 }
        return max(view.exactCellSize.height * 2.2, 24)
    }

    @objc private func handleWheelPan(_ recognizer: UIPanGestureRecognizer) {
        guard let view = terminalView else { return }
        switch recognizer.state {
        case .began:
            stopMomentum()
            wheelRemainder = 0
            wheelLocation = recognizer.location(in: view)
        case .changed:
            let dy = recognizer.translation(in: view).y
            recognizer.setTranslation(.zero, in: view)
            wheelLocation = recognizer.location(in: view)
            accumulateWheel(dy, in: view)
        case .ended:
            let velocity = recognizer.velocity(in: view).y
            if abs(velocity) > 180, !UIAccessibility.isReduceMotionEnabled {
                startMomentum(velocity: velocity)
            }
        default:
            wheelRemainder = 0
        }
    }

    private func accumulateWheel(_ dy: CGFloat, in view: MuxTerminalView) {
        wheelRemainder += dy
        let step = wheelStep
        while abs(wheelRemainder) >= step {
            let up = wheelRemainder > 0
            sendWheel(up: up, in: view)
            wheelRemainder -= up ? step : -step
        }
    }

    private func startMomentum(velocity: CGFloat) {
        stopMomentum()
        wheelVelocity = velocity
        lastMomentumTimestamp = 0
        let proxy = DisplayLinkProxy(driver: self)
        displayLinkProxy = proxy
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        momentumLink = link
    }

    private func stepMomentum(_ link: CADisplayLink) {
        guard let view = terminalView, wantsWheelScrolling else {
            stopMomentum()
            return
        }
        if lastMomentumTimestamp == 0 {
            lastMomentumTimestamp = link.timestamp
            return
        }
        let dt = CGFloat(min(max(link.timestamp - lastMomentumTimestamp, 0), 0.05))
        lastMomentumTimestamp = link.timestamp
        accumulateWheel(wheelVelocity * dt, in: view)
        // Exact iOS UIScrollView.DecelerationRate.normal decay (0.998 per ms)
        wheelVelocity *= pow(0.998, dt * 1000)
        if abs(wheelVelocity) < 30 {
            stopMomentum()
        }
    }

    private func sendWheel(up: Bool, in view: MuxTerminalView) {
        let terminal = view.getTerminal()
        guard terminal.mouseMode != .off else {
            stopMomentum()
            return
        }
        let cell = view.exactCellSize
        let col = min(max(Int(wheelLocation.x / cell.width), 0), max(terminal.cols - 1, 0))
        let row = min(max(Int((wheelLocation.y - view.contentOffset.y) / cell.height), 0), max(terminal.rows - 1, 0))
        let flags = terminal.encodeButton(button: up ? 4 : 5, release: false, shift: false, meta: false, control: false)
        terminal.sendEvent(buttonFlags: flags, x: col, y: row)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.view is MuxSelectionHandleView {
            return false
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === wheelPan,
              let view = terminalView,
              let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return true
        }
        guard wantsWheelScrolling else { return false }
        let velocity = pan.velocity(in: view)
        return abs(velocity.y) >= abs(velocity.x) * 0.4
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === wheelPan,
              let view = terminalView else {
            return false
        }
        guard wantsWheelScrolling else { return false }
        if otherGestureRecognizer.name == "mux.selectionPan"
            || otherGestureRecognizer.name == "mux.handleStartPan"
            || otherGestureRecognizer.name == "mux.handleEndPan" {
            return false
        }
        return otherGestureRecognizer is UIPanGestureRecognizer
            && otherGestureRecognizer.view === view
            && !(otherGestureRecognizer is UIPinchGestureRecognizer)
    }
}
