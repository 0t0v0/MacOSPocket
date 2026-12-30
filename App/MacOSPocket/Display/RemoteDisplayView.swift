import UIKit
import MetalKit
import SwiftUI
import PocketCore

/// The interactive remote-screen surface: Metal rendering + every input path.
///
/// Gestures (touch):
///   Trackpad mode — 1-finger drag: move pointer · tap: click · 2-finger tap: right-click ·
///                   press-and-hold then drag: click-drag · 2-finger drag: scroll · pinch: zoom
///   Direct mode   — tap: click at finger · drag: click-drag at finger · long-press: right-click ·
///                   2-finger drag: scroll · pinch: zoom (pinch centroid pans the view)
/// Pointer devices (iPadOS, or iPhone via AssistiveTouch): hover moves, primary/secondary click,
///                   trackpad/wheel scrolling — always absolute.
/// Keyboards: software keyboard via UIKeyInput, hardware keyboards via pressesBegan/Ended (HID usages).
final class RemoteDisplayView: MTKView, UIKeyInput, UIGestureRecognizerDelegate {
    var input: InputManager!
    var renderer: DisplayRenderer?
    weak var session: RemoteSession?
    var pointerMode: PointerMode = .trackpad { didSet { configureGestures() } }

    /// User zoom on top of "fit" (1 = whole Mac screen visible).
    private(set) var zoom: CGFloat = 1
    /// Pan offset in view points, applied after fit+zoom.
    private var pan = CGPoint.zero
    private var keyboardInset: CGFloat = 0
    private var cursorImage: CursorImage?

    // MARK: Soft keyboard visibility (hidden by giving an empty inputView while staying first responder)
    var softKeyboardVisible = false {
        didSet {
            guard oldValue != softKeyboardVisible else { return }
            reloadInputViews()
            if !isFirstResponder { becomeFirstResponder() }
        }
    }
    var keyboardAccessory: UIView?
    private let emptyInputView = UIView(frame: .zero)

    override var inputView: UIView? { softKeyboardVisible ? nil : emptyInputView }
    override var inputAccessoryView: UIView? { softKeyboardVisible ? keyboardAccessory : nil }
    override var canBecomeFirstResponder: Bool { true }

    // UITextInputTraits — raw keystrokes, no autocorrect.
    var autocorrectionType: UITextAutocorrectionType = .no
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var spellCheckingType: UITextSpellCheckingType = .no
    var smartQuotesType: UITextSmartQuotesType = .no
    var smartDashesType: UITextSmartDashesType = .no
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .no
    var keyboardType: UIKeyboardType = .asciiCapable
    var keyboardAppearance: UIKeyboardAppearance = .dark
    var returnKeyType: UIReturnKeyType = .default

    var hasText: Bool { true }
    func insertText(_ text: String) { input.insertText(text) }
    func deleteBackward() { input.deleteBackward() }

    // MARK: Gesture recognizers
    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
    private lazy var twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
    private lazy var onePan = UIPanGestureRecognizer(target: self, action: #selector(handleOnePan(_:)))
    private lazy var twoPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoPan(_:)))
    private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
    private lazy var longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
    // Indirect pointer (mouse / trackpad)
    private lazy var hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
    private lazy var pointerPrimary = UIPanGestureRecognizer(target: self, action: #selector(handlePointerDrag(_:)))
    private lazy var pointerSecondary = UITapGestureRecognizer(target: self, action: #selector(handlePointerSecondary(_:)))
    private lazy var pointerScroll = UIPanGestureRecognizer(target: self, action: #selector(handlePointerScroll(_:)))

    init(session: RemoteSession, input: InputManager) {
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        self.session = session
        self.input = input
        colorPixelFormat = .bgra8Unorm
        clearColor = MTLClearColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1)
        framebufferOnly = true
        enableSetNeedsDisplay = true      // draw on demand
        isPaused = true
        autoResizeDrawable = true
        isMultipleTouchEnabled = true
        renderer = DisplayRenderer(view: self)
        renderer?.framebuffer = session.client?.framebuffer
        delegate = renderer

        installGestures()
        configureGestures()

        input.onCursorMoved = { [weak self] p in self?.cursorMoved(to: p) }
        session.onFramebufferUpdate = { [weak self] in
            guard let self else { return }
            if self.renderer?.framebuffer !== self.session?.client?.framebuffer {
                self.renderer?.framebuffer = self.session?.client?.framebuffer
            }
            self.setNeedsDisplay()
        }
        session.onCursorUpdate = { [weak self] in
            guard let self else { return }
            self.cursorImage = self.session?.cursor
            self.renderer?.setCursor(self.cursorImage)
            self.updateLayout()
        }

        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanged(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanged(_:)),
                                               name: UIResponder.keyboardWillHideNotification, object: nil)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func applySettings(_ s: AppSettings) {
        pointerMode = s.pointerMode
        renderer?.smoothScaling = s.smoothScaling
        let native = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        contentScaleFactor = max(1, native * CGFloat(s.renderScale))
        preferredFramesPerSecond = s.maxFPS
        setNeedsDisplay()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { becomeFirstResponder(); updateLayout() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateLayout()
    }

    // MARK: Geometry

    private var fbSize: CGSize { session?.framebufferSize ?? CGSize(width: 1, height: 1) }

    private var visibleBounds: CGRect {
        CGRect(x: 0, y: 0, width: bounds.width, height: max(1, bounds.height - keyboardInset))
    }

    private var fitScale: CGFloat {
        let vb = visibleBounds
        return min(vb.width / max(1, fbSize.width), vb.height / max(1, fbSize.height))
    }

    var scale: CGFloat { fitScale * zoom }

    private var contentRect: CGRect {
        let vb = visibleBounds
        let w = fbSize.width * scale, h = fbSize.height * scale
        let base = CGPoint(x: (vb.width - w) / 2, y: (vb.height - h) / 2)
        return CGRect(x: base.x + pan.x, y: base.y + pan.y, width: w, height: h)
    }

    func viewToFramebuffer(_ p: CGPoint) -> CGPoint {
        let r = contentRect
        return CGPoint(x: (p.x - r.minX) / scale, y: (p.y - r.minY) / scale)
    }

    func framebufferToView(_ p: CGPoint) -> CGPoint {
        let r = contentRect
        return CGPoint(x: r.minX + p.x * scale, y: r.minY + p.y * scale)
    }

    /// Keeps content edges from drifting inside the viewport when zoomed in.
    private func clampPan() {
        let vb = visibleBounds
        let w = fbSize.width * scale, h = fbSize.height * scale
        let maxX = max(0, (w - vb.width) / 2), maxY = max(0, (h - vb.height) / 2)
        pan.x = min(max(pan.x, -maxX), maxX)
        pan.y = min(max(pan.y, -maxY), maxY)
    }

    func updateLayout() {
        clampPan()
        renderer?.contentRect = contentRect
        if let c = cursorImage {
            let p = framebufferToView(input.cursor)
            // Cursor drawn at macOS's native size relative to the remote screen.
            renderer?.cursorRect = CGRect(x: p.x - CGFloat(c.hotspotX) * scale, y: p.y - CGFloat(c.hotspotY) * scale,
                                          width: CGFloat(c.width) * scale, height: CGFloat(c.height) * scale)
        } else if pointerMode == .trackpad {
            renderer?.cursorRect = nil
        }
        setNeedsDisplay()
    }

    private func cursorMoved(to p: CGPoint) {
        // In trackpad mode, scroll the viewport to follow the pointer when zoomed in.
        if pointerMode == .trackpad && zoom > 1.01 {
            let v = framebufferToView(p)
            let vb = visibleBounds.insetBy(dx: 40, dy: 40)
            if v.x < vb.minX { pan.x += vb.minX - v.x }
            if v.x > vb.maxX { pan.x -= v.x - vb.maxX }
            if v.y < vb.minY { pan.y += vb.minY - v.y }
            if v.y > vb.maxY { pan.y -= v.y - vb.maxY }
        }
        updateLayout()
    }

    func resetZoom() {
        zoom = 1; pan = .zero
        updateLayout()
    }

    @objc private func keyboardFrameChanged(_ n: Notification) {
        guard let window else { return }
        if n.name == UIResponder.keyboardWillHideNotification {
            keyboardInset = 0
        } else if let end = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue {
            let local = convert(end, from: window.screen.coordinateSpace)
            keyboardInset = max(0, bounds.maxY - local.minY)
        }
        updateLayout()
    }

    // MARK: Gesture setup

    private func installGestures() {
        let direct = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        let indirect = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]

        for g in [tap, twoFingerTap, onePan, twoPan, pinch, longPress] as [UIGestureRecognizer] {
            g.allowedTouchTypes = direct
            g.delegate = self
            addGestureRecognizer(g)
        }
        twoFingerTap.numberOfTouchesRequired = 2
        onePan.maximumNumberOfTouches = 1
        twoPan.minimumNumberOfTouches = 2
        twoPan.maximumNumberOfTouches = 2
        longPress.minimumPressDuration = 0.35

        pointerPrimary.allowedTouchTypes = indirect
        pointerPrimary.maximumNumberOfTouches = 1
        pointerSecondary.allowedTouchTypes = indirect
        pointerSecondary.buttonMaskRequired = .secondary
        pointerScroll.allowedTouchTypes = []                 // scroll events only
        pointerScroll.allowedScrollTypesMask = .all
        for g in [hover, pointerPrimary, pointerSecondary, pointerScroll] as [UIGestureRecognizer] {
            g.delegate = self
            addGestureRecognizer(g)
        }
    }

    private func configureGestures() {
        // In trackpad mode, long-press begins a drag; in direct mode, it is a right-click.
        longPress.allowableMovement = pointerMode == .trackpad ? .greatestFiniteMagnitude : 10
        renderer?.cursorRect = nil
        updateLayout()
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Pinch and two-finger pan run together (zoom while scrolling/panning).
        let pair: Set<ObjectIdentifier> = [ObjectIdentifier(pinch), ObjectIdentifier(twoPan)]
        return pair.contains(ObjectIdentifier(g)) && pair.contains(ObjectIdentifier(other))
    }

    // MARK: Touch handlers

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        if pointerMode == .direct { input.moveAbsolute(to: viewToFramebuffer(g.location(in: self))) }
        input.click(1)
    }

    @objc private func handleTwoFingerTap(_ g: UITapGestureRecognizer) {
        if pointerMode == .direct { input.moveAbsolute(to: viewToFramebuffer(g.location(in: self))) }
        input.click(4) // right button
    }

    private var lastPanTranslation = CGPoint.zero

    @objc private func handleOnePan(_ g: UIPanGestureRecognizer) {
        switch pointerMode {
        case .trackpad:
            if g.state == .began { lastPanTranslation = .zero }
            let t = g.translation(in: self)
            let d = CGPoint(x: t.x - lastPanTranslation.x, y: t.y - lastPanTranslation.y)
            lastPanTranslation = t
            let v = g.velocity(in: self)
            // Finger motion is in view points; convert to framebuffer pixels at "fit" scale so speed
            // feels the same regardless of zoom.
            input.moveRelative(dx: d.x / fitScale, dy: d.y / fitScale, velocity: hypot(v.x, v.y))
        case .direct:
            let p = viewToFramebuffer(g.location(in: self))
            switch g.state {
            case .began: input.moveAbsolute(to: p); input.press(1)
            case .changed: input.moveAbsolute(to: p)
            default: input.moveAbsolute(to: p); input.release(1)
            }
        }
    }

    @objc private func handleTwoPan(_ g: UIPanGestureRecognizer) {
        if g.state == .began { lastPanTranslation = .zero }
        let t = g.translation(in: self)
        let d = CGPoint(x: t.x - lastPanTranslation.x, y: t.y - lastPanTranslation.y)
        lastPanTranslation = t
        if pinch.state == .changed || pinch.state == .began {
            // While pinching, two-finger movement pans the zoomed view.
            pan.x += d.x; pan.y += d.y
            updateLayout()
        } else {
            input.scroll(dx: d.x, dy: d.y)
        }
        if g.state == .ended || g.state == .cancelled { input.endScroll() }
    }

    @objc private func handlePinch(_ g: UIPinchGestureRecognizer) {
        guard g.state == .changed || g.state == .began else { return }
        let anchorView = g.location(in: self)
        let anchorFB = viewToFramebuffer(anchorView)
        zoom = min(max(1, zoom * g.scale), 6)
        g.scale = 1
        // Keep the framebuffer point under the fingers stationary.
        let after = framebufferToView(anchorFB)
        pan.x += anchorView.x - after.x
        pan.y += anchorView.y - after.y
        updateLayout()
    }

    @objc private func handleLongPress(_ g: UILongPressGestureRecognizer) {
        switch pointerMode {
        case .direct:
            if g.state == .began {
                input.moveAbsolute(to: viewToFramebuffer(g.location(in: self)))
                input.click(4)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }
        case .trackpad:
            // Press-and-hold, then move: click-drag (e.g. move windows, select text).
            switch g.state {
            case .began:
                lastPanTranslation = g.location(in: self)
                input.press(1)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            case .changed:
                let p = g.location(in: self)
                input.moveRelative(dx: (p.x - lastPanTranslation.x) / fitScale, dy: (p.y - lastPanTranslation.y) / fitScale, velocity: 0)
                lastPanTranslation = p
            default:
                input.release(1)
            }
        }
    }

    // MARK: Pointer device handlers (absolute)

    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        guard g.state == .began || g.state == .changed else { return }
        input.moveAbsolute(to: viewToFramebuffer(g.location(in: self)))
    }

    @objc private func handlePointerDrag(_ g: UIPanGestureRecognizer) {
        let p = viewToFramebuffer(g.location(in: self))
        switch g.state {
        case .began: input.moveAbsolute(to: p); input.press(1)
        case .changed: input.moveAbsolute(to: p)
        default: input.moveAbsolute(to: p); input.release(1)
        }
    }

    @objc private func handlePointerSecondary(_ g: UITapGestureRecognizer) {
        input.moveAbsolute(to: viewToFramebuffer(g.location(in: self)))
        input.click(4)
    }

    private var lastScrollTranslation = CGPoint.zero
    @objc private func handlePointerScroll(_ g: UIPanGestureRecognizer) {
        if g.state == .began { lastScrollTranslation = .zero }
        let t = g.translation(in: self)
        input.scroll(dx: t.x - lastScrollTranslation.x, dy: t.y - lastScrollTranslation.y)
        lastScrollTranslation = t
        if g.state == .ended { input.endScroll() }
    }

    // Primary click from a pointer device without movement arrives as a touch; handle it directly.
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        if let t = touches.first, t.type == .indirectPointer, pointerPrimary.state == .possible || pointerPrimary.state == .failed,
           event?.buttonMask.contains(.secondary) != true {
            input.moveAbsolute(to: viewToFramebuffer(t.location(in: self)))
            input.click(1)
        }
    }

    // MARK: Hardware keyboard

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for p in presses {
            if let key = p.key, input.hardwareKey(usage: key.keyCode.rawValue, down: true) { continue }
            unhandled.insert(p)
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for p in presses {
            if let key = p.key, input.hardwareKey(usage: key.keyCode.rawValue, down: false) { continue }
            unhandled.insert(p)
        }
        if !unhandled.isEmpty { super.pressesEnded(unhandled, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for p in presses { if let key = p.key { _ = input.hardwareKey(usage: key.keyCode.rawValue, down: false) } }
        super.pressesCancelled(presses, with: event)
    }
}

/// SwiftUI wrapper.
struct RemoteDisplay: UIViewRepresentable {
    @ObservedObject var session: RemoteSession
    @ObservedObject var settings: AppSettings
    let input: InputManager
    @Binding var softKeyboard: Bool
    let accessory: UIView?
    let onViewCreated: (RemoteDisplayView) -> Void

    func makeUIView(context: Context) -> RemoteDisplayView {
        let v = RemoteDisplayView(session: session, input: input)
        v.keyboardAccessory = accessory
        v.renderer?.onFramePresented = { [weak perf = session.performance] in perf?.frameRendered() }
        v.applySettings(settings)
        onViewCreated(v)
        return v
    }

    func updateUIView(_ v: RemoteDisplayView, context: Context) {
        v.applySettings(settings)
        v.softKeyboardVisible = softKeyboard
        if v.renderer?.framebuffer !== session.client?.framebuffer { v.renderer?.framebuffer = session.client?.framebuffer }
        v.updateLayout()
    }
}
