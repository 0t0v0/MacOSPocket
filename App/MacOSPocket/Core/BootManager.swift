import Foundation
import PocketCore

/// Drives the "boot" of a remote macOS session and reports only real, observed progress:
/// Wake-on-LAN (optional) → host reachable → RFB handshake → authentication → display init → first frame.
/// Nothing here is simulated; every step completes only when the corresponding network event happens.
@MainActor
final class BootManager: ObservableObject {
    enum StepState: Equatable { case pending, active, done, failed(String), skipped }

    struct Step: Identifiable, Equatable {
        let id: Int
        let title: String
        var detail: String = ""
        var state: StepState = .pending
    }

    @Published private(set) var steps: [Step] = []
    @Published private(set) var startedAt = Date()

    static let wake = 0, reach = 1, handshake = 2, auth = 3, initialize = 4, firstFrame = 5

    func reset(wakeEnabled: Bool) {
        startedAt = Date()
        steps = [
            Step(id: Self.wake, title: "Wake Mac (Wake-on-LAN)", state: wakeEnabled ? .pending : .skipped),
            Step(id: Self.reach, title: "Reach host"),
            Step(id: Self.handshake, title: "RFB protocol handshake"),
            Step(id: Self.auth, title: "Authenticate"),
            Step(id: Self.initialize, title: "Display configuration"),
            Step(id: Self.firstFrame, title: "First frame from macOS"),
        ]
    }

    func set(_ id: Int, _ state: StepState, detail: String? = nil) {
        guard let i = steps.firstIndex(where: { $0.id == id }) else { return }
        // Complete any earlier active steps when a later one starts (phases are strictly ordered).
        if state == .active || state == .done {
            for j in 0..<i where steps[j].state == .active || steps[j].state == .pending {
                if steps[j].state != .skipped { steps[j].state = .done }
            }
        }
        steps[i].state = state
        if let detail { steps[i].detail = detail }
    }

    /// Maps a live protocol phase reported by the RFB client onto the boot steps.
    func apply(_ phase: RFBConnectionPhase) {
        switch phase {
        case .idle: break
        case .connecting(let h): set(Self.reach, .active, detail: h)
        case .negotiatingProtocol: set(Self.reach, .done); set(Self.handshake, .active)
        case .authenticating(let m): set(Self.auth, .active, detail: m)
        case .initializing: set(Self.initialize, .active)
        case .running: set(Self.firstFrame, .active)
        case .disconnected(let reason):
            if let active = steps.first(where: { $0.state == .active || $0.state == .pending }) {
                set(active.id, .failed(reason ?? "Disconnected"))
            }
        }
    }

    func firstFrameArrived() {
        let elapsed = Date().timeIntervalSince(startedAt)
        set(Self.firstFrame, .done, detail: String(format: "%.2f s since start", elapsed))
    }

    /// Sends a Wake-on-LAN packet and waits (up to `timeout`) for the Mac's Screen Sharing port to accept TCP.
    func wake(profile: MacProfile, timeout: TimeInterval = 45) async -> Bool {
        set(Self.wake, .active, detail: profile.macAddress)
        do {
            try WakeOnLAN.send(mac: profile.macAddress)
        } catch {
            set(Self.wake, .failed("\(error)"))
            return false
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await Self.portOpen(host: profile.host, port: profile.port) {
                set(Self.wake, .done, detail: "Mac is awake")
                return true
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            // Re-send periodically; magic packets are fire-and-forget UDP.
            try? WakeOnLAN.send(mac: profile.macAddress)
        }
        set(Self.wake, .failed("No response within \(Int(timeout)) s"))
        return false
    }

    nonisolated static func portOpen(host: String, port: UInt16) async -> Bool {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let t = TCPTransport()
                do { try t.connect(host: host, port: port, timeout: 1.5); t.close(); cont.resume(returning: true) }
                catch { cont.resume(returning: false) }
            }
        }
    }
}
