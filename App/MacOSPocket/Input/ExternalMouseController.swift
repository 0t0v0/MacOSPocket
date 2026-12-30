import Foundation
import GameController

/// Bridges external Bluetooth/USB mice on iPhone via GameController's `GCMouse` API.
/// On iOS, standard pointer interactions work automatically when AssistiveTouch is enabled,
/// while `GCMouse` also delivers raw delta movement, secondary/middle buttons, and scroll wheels
/// directly to the app whenever a mouse is paired.
@MainActor
final class ExternalMouseController: ObservableObject {
    @Published private(set) var connectedMouseName: String?

    private weak var input: InputManager?
    private var observers: [NSObjectProtocol] = []

    func start(input: InputManager) {
        self.input = input
        stopObservers()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .GCMouseDidConnect, object: nil, queue: .main) { [weak self] note in
            guard let mouse = note.object as? GCMouse else { return }
            Task { @MainActor in self?.attach(mouse) }
        })
        observers.append(nc.addObserver(forName: .GCMouseDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                if let current = GCMouse.current { self?.attach(current) }
                else { self?.connectedMouseName = nil }
            }
        })
        if let current = GCMouse.current { attach(current) }
    }

    func stop() {
        stopObservers()
        if let current = GCMouse.current, let mi = current.mouseInput {
            mi.mouseMovedHandler = nil
            mi.leftButton.pressedChangedHandler = nil
            mi.rightButton?.pressedChangedHandler = nil
            mi.middleButton?.pressedChangedHandler = nil
            mi.scroll.valueChangedHandler = nil
        }
        connectedMouseName = nil
        input = nil
    }

    private func stopObservers() {
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
    }

    private func attach(_ mouse: GCMouse) {
        connectedMouseName = mouse.vendorName ?? "External Mouse"
        guard let mi = mouse.mouseInput else { return }

        mi.mouseMovedHandler = { [weak self] _, dx, dy in
            // GCMouse y-axis is +up; framebuffer y-axis is +down.
            Task { @MainActor [weak self] in
                self?.input?.moveRelative(dx: CGFloat(dx), dy: CGFloat(-dy), velocity: 0)
            }
        }
        mi.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
            Task { @MainActor [weak self] in
                if pressed { self?.input?.press(1) } else { self?.input?.release(1) }
            }
        }
        mi.middleButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            Task { @MainActor [weak self] in
                if pressed { self?.input?.press(2) } else { self?.input?.release(2) }
            }
        }
        mi.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            Task { @MainActor [weak self] in
                if pressed { self?.input?.press(4) } else { self?.input?.release(4) }
            }
        }
        mi.scroll.valueChangedHandler = { [weak self] _, xValue, yValue in
            Task { @MainActor [weak self] in
                self?.input?.scroll(dx: CGFloat(xValue) * 14, dy: CGFloat(yValue) * 14)
            }
        }
    }
}
