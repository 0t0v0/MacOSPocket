import Foundation
import UIKit
import PocketCore

/// One live connection to a real macOS desktop. Bridges RFBClient callbacks (network thread)
/// to SwiftUI state (main actor) and owns the boot tracker, performance monitor and clipboard sync.
@MainActor
final class RemoteSession: ObservableObject, Identifiable {
    let id = UUID()
    let profile: MacProfile
    let settings: AppSettings
    let boot = BootManager()
    let performance = PerformanceMonitor()

    @Published private(set) var phase: RFBConnectionPhase = .idle
    @Published private(set) var desktopName = ""
    @Published private(set) var framebufferSize = CGSize(width: 1, height: 1)
    @Published private(set) var cursor: CursorImage?
    @Published private(set) var hasFirstFrame = false
    @Published private(set) var lastClipboardFromMac: String?
    @Published var errorMessage: String?

    private(set) var client: RFBClient?
    private let delegateProxy = DelegateProxy()

    /// Set by the display view so network updates can trigger an on-demand redraw.
    var onFramebufferUpdate: (() -> Void)?
    var onCursorUpdate: (() -> Void)?

    init(profile: MacProfile, settings: AppSettings) {
        self.profile = profile
        self.settings = settings
        delegateProxy.session = self
    }

    var isRunning: Bool { phase == .running }
    var isDisconnected: Bool { if case .disconnected = phase { return true }; return false }

    func start() {
        let wakeEnabled = !profile.macAddress.isEmpty
        boot.reset(wakeEnabled: wakeEnabled)
        hasFirstFrame = false
        errorMessage = nil
        Task {
            if wakeEnabled {
                // If the Mac already answers, skip waking.
                if await BootManager.portOpen(host: profile.host, port: profile.port) {
                    boot.set(BootManager.wake, .done, detail: "Already awake")
                } else {
                    _ = await boot.wake(profile: profile)
                }
            }
            openConnection()
        }
    }

    private func openConnection() {
        let c = RFBClient(configuration: profile.rfbConfiguration(settings: settings))
        c.delegate = delegateProxy
        client = c
        performance.attach(client: c, requestedFPS: Double(settings.maxFPS), adaptive: settings.adaptiveQuality)
        c.connect()
    }

    func reconnect() {
        client?.disconnect()
        client = nil
        start()
    }

    func disconnect() {
        client?.disconnect()
        performance.detach()
    }

    // MARK: Actions used by the UI

    func sendShortcut(_ s: MacShortcut) {
        client?.sendKeyCombo(s.keysyms(cmd: settings.commandKey.keysym))
    }

    /// Puts text on the Mac's clipboard via RFB ClientCutText.
    func sendClipboard(_ text: String) { client?.sendClipboard(text) }

    /// Types text as keystrokes (works with every server, including ones that ignore ClientCutText).
    func typeText(_ text: String) { client?.type(text) }

    func applyQuality(_ q: ColorQuality) { client?.setQuality(q) }

    // MARK: Delegate callbacks (already on main actor)

    fileprivate func handle(phase p: RFBConnectionPhase) {
        phase = p
        boot.apply(p)
        if case .disconnected(let reason) = p {
            errorMessage = reason
            performance.detach()
        }
    }

    fileprivate func handleInit(name: String, width: Int, height: Int) {
        desktopName = name
        framebufferSize = CGSize(width: width, height: height)
        boot.set(BootManager.initialize, .done, detail: "\(name) — \(width)×\(height)")
    }

    fileprivate func handleResize(width: Int, height: Int) {
        framebufferSize = CGSize(width: width, height: height)
    }

    fileprivate func handleFrame() {
        if !hasFirstFrame {
            hasFirstFrame = true
            boot.firstFrameArrived()
        }
        onFramebufferUpdate?()
    }

    fileprivate func handleCursor(_ c: CursorImage?) {
        cursor = c
        onCursorUpdate?()
    }

    fileprivate func handleClipboard(_ text: String) {
        lastClipboardFromMac = text
        if settings.syncClipboardFromMac { UIPasteboard.general.string = text }
    }

    /// Network-thread delegate that forwards to the main actor, coalescing framebuffer updates.
    private final class DelegateProxy: RFBClientDelegate {
        weak var session: RemoteSession?
        private let lock = NSLock()
        private var framePending = false

        func rfbClient(_ client: RFBClient, phaseChanged phase: RFBConnectionPhase) {
            Task { @MainActor [weak session] in session?.handle(phase: phase) }
        }
        func rfbClient(_ client: RFBClient, didInitializeWithName name: String, width: Int, height: Int, serverFormat: PixelFormat) {
            Task { @MainActor [weak session] in session?.handleInit(name: name, width: width, height: height) }
        }
        func rfbClient(_ client: RFBClient, didResize width: Int, height: Int) {
            Task { @MainActor [weak session] in session?.handleResize(width: width, height: height) }
        }
        func rfbClientDidUpdateFramebuffer(_ client: RFBClient) {
            lock.lock()
            let alreadyPending = framePending
            framePending = true
            lock.unlock()
            if alreadyPending { return }
            Task { @MainActor [weak self, weak session] in
                self?.lock.lock(); self?.framePending = false; self?.lock.unlock()
                session?.handleFrame()
            }
        }
        func rfbClient(_ client: RFBClient, didUpdateCursor cursor: CursorImage?) {
            Task { @MainActor [weak session] in session?.handleCursor(cursor) }
        }
        func rfbClient(_ client: RFBClient, didReceiveClipboard text: String) {
            Task { @MainActor [weak session] in session?.handleClipboard(text) }
        }
        func rfbClientDidRingBell(_ client: RFBClient) {
            DispatchQueue.main.async { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
        }
    }
}

/// Owns the list of Macs / macOS VMs and the active session.
@MainActor
final class VirtualMachineManager: ObservableObject {
    @Published var profiles: [MacProfile] = []
    @Published var activeSession: RemoteSession?

    private let storage = StorageManager.shared

    init() { profiles = storage.loadProfiles() }

    func save(_ profile: MacProfile) {
        if let i = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[i] = profile } else { profiles.append(profile) }
        storage.saveProfiles(profiles)
    }

    func delete(_ profile: MacProfile) {
        Keychain.delete(account: profile.id.uuidString)
        profiles.removeAll { $0.id == profile.id }
        storage.saveProfiles(profiles)
    }

    func connect(_ profile: MacProfile, settings: AppSettings) {
        activeSession?.disconnect()
        var p = profile
        p.lastConnected = Date()
        save(p)
        let s = RemoteSession(profile: p, settings: settings)
        activeSession = s
        s.start()
    }

    func endSession() {
        activeSession?.disconnect()
        activeSession = nil
    }
}
