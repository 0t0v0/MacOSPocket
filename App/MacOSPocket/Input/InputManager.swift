import Foundation
import CoreGraphics
import PocketCore

/// Translates iPhone input (touch gestures, software keyboard, hardware keyboard, pointer devices)
/// into RFB pointer and key events for the real remote macOS session.
@MainActor
final class InputManager: ObservableObject {
    enum Modifier: String, CaseIterable, Identifiable {
        case control = "⌃", option = "⌥", command = "⌘", shift = "⇧"
        var id: String { rawValue }
        var name: String {
            switch self {
            case .control: return "Control"
            case .option: return "Option"
            case .command: return "Command"
            case .shift: return "Shift"
            }
        }
    }

    /// Modifiers latched from the on-screen bar; applied to the next key and then released.
    @Published private(set) var latched: Set<Modifier> = []
    /// Modifiers locked (double-tap) until tapped again.
    @Published private(set) var locked: Set<Modifier> = []

    /// Pointer position in framebuffer coordinates.
    private(set) var cursor = CGPoint(x: 100, y: 100)
    private(set) var buttons: UInt8 = 0
    private var scrollAccumulator = CGPoint.zero
    private var hardwareKeysDown: [Int: UInt32] = [:]

    weak var session: RemoteSession?
    let settings: AppSettings
    /// Notifies the view to move the local cursor / follow it when zoomed.
    var onCursorMoved: ((CGPoint) -> Void)?

    init(settings: AppSettings) { self.settings = settings }

    private var client: RFBClient? { session?.client }
    private var fbSize: CGSize { session?.framebufferSize ?? CGSize(width: 1, height: 1) }

    func keysym(for m: Modifier) -> UInt32 {
        switch m {
        case .control: return KeySym.controlL
        case .option: return KeySym.altL
        case .command: return settings.commandKey.keysym
        case .shift: return KeySym.shiftL
        }
    }

    // MARK: Pointer

    func resetCursorToCenter() {
        cursor = CGPoint(x: fbSize.width / 2, y: fbSize.height / 2)
        sendPointer()
    }

    func moveAbsolute(to p: CGPoint) {
        cursor = clamp(p)
        sendPointer()
    }

    /// Relative motion in framebuffer pixels, with velocity-based acceleration like a Mac trackpad.
    func moveRelative(dx: CGFloat, dy: CGFloat, velocity: CGFloat) {
        let accel = 1 + min(velocity / 900, 2.5)
        let k = CGFloat(settings.cursorSpeed) * accel
        cursor = clamp(CGPoint(x: cursor.x + dx * k, y: cursor.y + dy * k))
        sendPointer()
    }

    func press(_ button: UInt8) { buttons |= button; sendPointer() }
    func release(_ button: UInt8) { buttons &= ~button; sendPointer() }

    func click(_ button: UInt8 = 1) {
        press(button)
        release(button)
    }

    /// Accumulates scroll distance (points) and emits wheel clicks.
    func scroll(dx: CGFloat, dy: CGFloat) {
        let step = 14 / CGFloat(max(0.2, settings.scrollSpeed))
        let sign: CGFloat = settings.invertScroll ? 1 : -1
        scrollAccumulator.x += dx * sign
        scrollAccumulator.y += dy * sign
        let v = Int(scrollAccumulator.y / step)
        let h = Int(scrollAccumulator.x / step)
        if v != 0 || h != 0 {
            scrollAccumulator.y -= CGFloat(v) * step
            scrollAccumulator.x -= CGFloat(h) * step
            client?.sendScroll(x: Int(cursor.x), y: Int(cursor.y), verticalSteps: v, horizontalSteps: h)
        }
    }

    func endScroll() { scrollAccumulator = .zero }

    private func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(0, p.x), fbSize.width - 1), y: min(max(0, p.y), fbSize.height - 1))
    }

    private func sendPointer() {
        client?.sendPointer(x: Int(cursor.x.rounded()), y: Int(cursor.y.rounded()), buttons: buttons)
        onCursorMoved?(cursor)
    }

    // MARK: Modifier bar

    func toggle(_ m: Modifier) {
        if locked.contains(m) { locked.remove(m); latched.remove(m); return }
        if latched.contains(m) { locked.insert(m); return } // second tap locks
        latched.insert(m)
    }

    private var activeModifierKeysyms: [UInt32] {
        Modifier.allCases.filter { latched.contains($0) || locked.contains($0) }.map(keysym(for:))
    }

    private func consumeLatched() {
        latched = latched.intersection(locked)
    }

    /// Sends one key (keysym) wrapped in the currently active on-screen modifiers.
    func sendKey(_ keysym: UInt32) {
        guard let client else { return }
        let mods = activeModifierKeysyms
        for m in mods { client.sendKey(m, down: true) }
        client.sendKey(keysym, down: true)
        client.sendKey(keysym, down: false)
        for m in mods.reversed() { client.sendKey(m, down: false) }
        consumeLatched()
    }

    // MARK: Software keyboard

    func insertText(_ text: String) {
        if activeModifierKeysyms.isEmpty {
            client?.type(text)
        } else {
            // With ⌘/⌃/⌥ active, letters must be sent as their unshifted keys for shortcuts to work.
            for scalar in text.unicodeScalars {
                var ks = KeySym.forScalar(scalar)
                if (0x41...0x5A).contains(ks) { ks += 0x20 }
                sendKey(ks)
            }
        }
    }

    func deleteBackward() { sendKey(KeySym.backspace) }

    // MARK: Hardware keyboard (USB HID usages from UIKey.keyCode)

    /// Returns true if the key was forwarded to the Mac.
    func hardwareKey(usage: Int, down: Bool) -> Bool {
        guard let client else { return false }
        if down {
            guard let ks = KeySym.forHIDUsage(usage, commandKeysym: settings.commandKey.keysym) else { return false }
            hardwareKeysDown[usage] = ks
            client.sendKey(ks, down: true)
        } else {
            guard let ks = hardwareKeysDown.removeValue(forKey: usage) else { return false }
            client.sendKey(ks, down: false)
        }
        return true
    }

    /// Releases every key still held (e.g. when the app loses focus mid-shortcut).
    func releaseAllKeys() {
        for (_, ks) in hardwareKeysDown { client?.sendKey(ks, down: false) }
        hardwareKeysDown.removeAll()
        if buttons != 0 { buttons = 0; sendPointer() }
    }
}
