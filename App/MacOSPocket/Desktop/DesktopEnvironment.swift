import SwiftUI
import UIKit
import PocketCore

/// Hosts the live remote macOS desktop on iPhone (portrait and landscape, full-screen),
/// paired with real boot-progress telemetry, a collapsible pocket control bar,
/// keyboard accessory, external mouse controller, clipboard sync, file transfers, and performance HUD.
struct DesktopEnvironment: View {
    @ObservedObject var session: RemoteSession
    @ObservedObject var settings: AppSettings
    let onDisconnect: () -> Void

    @StateObject private var input: InputManager
    @StateObject private var externalMouse = ExternalMouseController()
    @StateObject private var fileManager = PocketFileManager()

    @State private var softKeyboard = false
    @State private var toolbarExpanded = true
    @State private var showShortcuts = false
    @State private var showClipboard = false
    @State private var showFiles = false
    @State private var showDisplayControls = false
    @State private var displayView: RemoteDisplayView?
    @State private var accessoryHost: KeyboardAccessoryHost?
    @State private var statusBanner: String?

    @Environment(\.scenePhase) private var scenePhase

    init(session: RemoteSession, settings: AppSettings, onDisconnect: @escaping () -> Void) {
        self.session = session
        self.settings = settings
        self.onDisconnect = onDisconnect
        let mgr = InputManager(settings: settings)
        mgr.session = session
        _input = StateObject(wrappedValue: mgr)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Live Metal surface displaying the genuine macOS framebuffer.
            RemoteDisplay(
                session: session,
                settings: settings,
                input: input,
                softKeyboard: $softKeyboard,
                accessory: accessoryHost?.view,
                onViewCreated: { view in
                    displayView = view
                }
            )
            .ignoresSafeArea()

            // Real boot / connection phase overlay (shown until the first genuine frame arrives or on disconnect).
            if !session.hasFirstFrame || session.isDisconnected {
                BootProgressOverlay(
                    profile: session.profile,
                    boot: session.boot,
                    errorMessage: session.errorMessage,
                    isDisconnected: session.isDisconnected,
                    onRetry: { session.reconnect() },
                    onClose: { disconnectAndClose() }
                )
            }

            // Live performance HUD (top-left) when enabled.
            if session.hasFirstFrame && !session.isDisconnected && settings.showPerformanceHUD {
                VStack {
                    HStack {
                        PerformanceHUD(monitor: session.performance, externalMouse: externalMouse.connectedMouseName)
                        Spacer()
                    }
                    Spacer()
                }
                .padding(.top, 8)
                .padding(.horizontal, 12)
                .allowsHitTesting(false)
            }

            // Transient confirmation toast (e.g. clipboard sent).
            if let banner = statusBanner {
                VStack {
                    Text(banner)
                        .font(.caption.weight(.medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 12)
                    Spacer()
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }

            // Collapsible floating control bar (stays out of the way of macOS's real menu bar and Dock).
            if session.hasFirstFrame && !session.isDisconnected {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        pocketControlBar
                        Spacer()
                    }
                    .padding(.bottom, 8)
                }
            }
        }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            if accessoryHost == nil {
                accessoryHost = KeyboardAccessoryHost(input: input) {
                    softKeyboard = false
                }
            }
            externalMouse.start(input: input)
            UIApplication.shared.isIdleTimerDisabled = settings.keepAwake
        }
        .onDisappear {
            input.releaseAllKeys()
            externalMouse.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: session.hasFirstFrame) { arrived in
            if arrived { input.resetCursorToCenter() }
        }
        .onChange(of: settings.colorQuality) { newQuality in
            session.applyQuality(newQuality)
        }
        .onChange(of: settings.maxFPS) { newFPS in
            session.performance.update(requestedFPS: Double(newFPS), adaptive: settings.adaptiveQuality)
        }
        .onChange(of: settings.adaptiveQuality) { adaptive in
            session.performance.update(requestedFPS: Double(settings.maxFPS), adaptive: adaptive)
        }
        .onChange(of: settings.keepAwake) { keep in
            UIApplication.shared.isIdleTimerDisabled = keep
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active { input.releaseAllKeys() }
        }
        .sheet(isPresented: $showShortcuts) {
            MacShortcutsSheet(session: session)
        }
        .sheet(isPresented: $showClipboard) {
            ClipboardSheet(session: session) { msg in flashBanner(msg) }
        }
        .sheet(isPresented: $showFiles) {
            FileTransferSheet(fileManager: fileManager, host: session.profile.host, username: session.profile.username)
        }
        .sheet(isPresented: $showDisplayControls) {
            LiveDisplaySheet(
                session: session,
                settings: settings,
                onResetZoom: { displayView?.resetZoom() },
                onFullRefresh: { session.client?.requestFullRefresh(); flashBanner("Full refresh requested") }
            )
        }
    }

    // MARK: Floating Control Bar

    private var pocketControlBar: some View {
        Group {
            if toolbarExpanded {
                HStack(spacing: 2) {
                    barButton(softKeyboard ? "keyboard.fill" : "keyboard", label: "Keyboard", active: softKeyboard) {
                        softKeyboard.toggle()
                    }
                    barButton(settings.pointerMode == .trackpad ? "hand.draw" : "hand.tap",
                              label: settings.pointerMode == .trackpad ? "Trackpad" : "Direct") {
                        settings.pointerMode = settings.pointerMode == .trackpad ? .direct : .trackpad
                        flashBanner(settings.pointerMode == .trackpad ? "Trackpad mode" : "Direct touch mode")
                    }
                    barButton("command", label: "Shortcuts") {
                        showShortcuts = true
                    }
                    barButton("doc.on.clipboard", label: "Clipboard") {
                        showClipboard = true
                    }
                    barButton("folder", label: "Files") {
                        showFiles = true
                    }
                    barButton("slider.horizontal.3", label: "Display") {
                        showDisplayControls = true
                    }
                    barButton("xmark.circle", label: "Disconnect", tint: .red) {
                        disconnectAndClose()
                    }
                    Divider().frame(height: 22).padding(.horizontal, 2)
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { toolbarExpanded = false }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 28, height: 34)
                    }
                    .accessibilityLabel("Hide toolbar")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
            } else {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { toolbarExpanded = true }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 11, weight: .bold))
                        Text(session.desktopName.isEmpty ? session.profile.name : session.desktopName)
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                    }
                    .foregroundColor(.white.opacity(0.9))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
                }
                .accessibilityLabel("Show controls")
            }
        }
    }

    private func barButton(_ systemName: String, label: String, active: Bool = false, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(tint ?? (active ? .white : .primary))
                .frame(width: 38, height: 34)
                .background(active ? Color.accentColor : Color.clear, in: Circle())
        }
        .accessibilityLabel(label)
    }

    private func disconnectAndClose() {
        softKeyboard = false
        session.disconnect()
        onDisconnect()
    }

    private func flashBanner(_ text: String) {
        withAnimation { statusBanner = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            if statusBanner == text { withAnimation { statusBanner = nil } }
        }
    }
}

// MARK: - Real Boot / Connection Progress Overlay

private struct BootProgressOverlay: View {
    let profile: MacProfile
    @ObservedObject var boot: BootManager
    let errorMessage: String?
    let isDisconnected: Bool
    let onRetry: () -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.88).ignoresSafeArea()
            VStack(spacing: 20) {
                VStack(spacing: 6) {
                    Image(systemName: profile.kind.symbol)
                        .font(.system(size: 40, weight: .light))
                        .foregroundColor(.white)
                    Text(profile.name)
                        .font(.title3.weight(.semibold))
                        .foregroundColor(.white)
                    Text("\(profile.host):\(profile.port)")
                        .font(.caption.monospaced())
                        .foregroundColor(.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(boot.steps) { step in
                        HStack(spacing: 10) {
                            stepIcon(step.state)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(step.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundColor(step.state == .skipped ? .secondary : .white)
                                if !step.detail.isEmpty {
                                    Text(step.detail)
                                        .font(.caption2.monospaced())
                                        .foregroundColor(.secondary)
                                        .lineLimit(2)
                                }
                                if case .failed(let msg) = step.state {
                                    Text(msg)
                                        .font(.caption)
                                        .foregroundColor(.red)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer()
                        }
                    }
                }
                .padding(16)
                .background(Color(.secondarySystemBackground).opacity(0.18), in: RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: 420)

                HStack(spacing: 12) {
                    Button(role: .cancel, action: onClose) {
                        Text(isDisconnected ? "Close" : "Cancel")
                            .frame(minWidth: 100)
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)

                    if isDisconnected {
                        Button(action: onRetry) {
                            Label("Retry", systemImage: "arrow.clockwise")
                                .frame(minWidth: 100)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(24)
        }
    }

    @ViewBuilder
    private func stepIcon(_ state: BootManager.StepState) -> some View {
        switch state {
        case .pending:
            Image(systemName: "circle").foregroundColor(.secondary).font(.caption)
        case .active:
            ProgressView().tint(.white).scaleEffect(0.8)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundColor(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundColor(.red)
        case .skipped:
            Image(systemName: "minus.circle").foregroundColor(.secondary)
        }
    }
}

// MARK: - Live Performance HUD

private struct PerformanceHUD: View {
    @ObservedObject var monitor: PerformanceMonitor
    let externalMouse: String?

    var body: some View {
        let s = monitor.snapshot
        VStack(alignment: .leading, spacing: 3) {
            Text(s.framebuffer.isEmpty ? "Connecting…" : s.framebuffer)
                .font(.caption2.bold().monospaced())
            Text(String(format: "FPS %.0f · Server %.1f/s (cap %.0f)", s.renderFPS, s.serverUpdatesPerSecond, s.effectiveMaxFPS))
            Text(String(format: "Net ↓%.0f ↑%.0f kbps · RTT %.0f ms", s.downlinkKbps, s.uplinkKbps, s.latencyMs))
            Text(String(format: "Decode %.1f ms · CPU %.0f%% · RAM %.0f MB", s.decodeMs, s.cpuPercent, s.memoryMB))
            HStack(spacing: 6) {
                Text("Thermal: \(thermalLabel(s.thermal))")
                if s.battery >= 0 { Text(String(format: "Bat %.0f%%", s.battery * 100)) }
                if s.lowPower { Text("LPM").foregroundColor(.yellow) }
            }
            if let mouse = externalMouse {
                Text("Mouse: \(mouse)").foregroundColor(.green)
            }
        }
        .font(.system(size: 10, design: .monospaced))
        .foregroundColor(.white)
        .padding(8)
        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 8))
    }

    private func thermalLabel(_ t: ProcessInfo.ThermalState) -> String {
        switch t {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Serious"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
}

// MARK: - macOS Shortcuts Sheet (sends genuine key combos to macOS)

private struct MacShortcutsSheet: View {
    @ObservedObject var session: RemoteSession
    @Environment(\.dismiss) private var dismiss

    private let systemShortcuts: [MacShortcut] = [
        .spotlight, .missionControl, .appSwitcher, .appExposé, .showDesktop,
        .launchpadFinder, .screenshotArea, .forceQuit, .lockScreen,
    ]
    private let windowShortcuts: [MacShortcut] = [
        .newWindow, .closeWindow, .minimize, .fullScreen, .hideApp, .preferences, .quitApp,
    ]
    private let editShortcuts: [MacShortcut] = [
        .copy, .paste, .cut, .undo, .selectAll, .find,
    ]

    var body: some View {
        NavigationStack {
            List {
                Section("macOS System") {
                    ForEach(systemShortcuts) { shortcutRow($0) }
                }
                Section("Windows & Apps") {
                    ForEach(windowShortcuts) { shortcutRow($0) }
                }
                Section("Editing") {
                    ForEach(editShortcuts) { shortcutRow($0) }
                }
            }
            .navigationTitle("macOS Shortcuts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func shortcutRow(_ s: MacShortcut) -> some View {
        Button {
            session.sendShortcut(s)
            dismiss()
        } label: {
            Label(s.title, systemImage: s.symbol)
        }
    }
}

// MARK: - Clipboard Sheet

private struct ClipboardSheet: View {
    @ObservedObject var session: RemoteSession
    let onAction: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = UIPasteboard.general.string ?? ""

    var body: some View {
        NavigationStack {
            Form {
                Section("iPhone → Mac") {
                    TextEditor(text: $draft)
                        .frame(minHeight: 100)
                        .font(.body.monospaced())

                    Button {
                        session.sendClipboard(draft)
                        onAction("Sent to Mac clipboard")
                        dismiss()
                    } label: {
                        Label("Send to Mac Clipboard (RFB)", systemImage: "arrow.up.doc")
                    }
                    .disabled(draft.isEmpty)

                    Button {
                        session.typeText(draft)
                        onAction("Typed into Mac")
                        dismiss()
                    } label: {
                        Label("Type Directly as Keystrokes", systemImage: "keyboard")
                    }
                    .disabled(draft.isEmpty)
                }

                Section("Last Received from Mac") {
                    if let remote = session.lastClipboardFromMac, !remote.isEmpty {
                        Text(remote)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                        Button {
                            UIPasteboard.general.string = remote
                            onAction("Copied to iPhone")
                            dismiss()
                        } label: {
                            Label("Copy to iPhone Clipboard", systemImage: "doc.on.doc")
                        }
                    } else {
                        Text("No clipboard text received from macOS yet.")
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle("Clipboard Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Live Display Controls Sheet

private struct LiveDisplaySheet: View {
    @ObservedObject var session: RemoteSession
    @ObservedObject var settings: AppSettings
    let onResetZoom: () -> Void
    let onFullRefresh: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Stream Quality") {
                    Picker("Color Depth", selection: $settings.colorQuality) {
                        ForEach(ColorQuality.allCases) { q in
                            Text(q.rawValue).tag(q)
                        }
                    }
                    Picker("Max Frame Rate", selection: $settings.maxFPS) {
                        Text("15 FPS").tag(15)
                        Text("30 FPS").tag(30)
                        Text("60 FPS").tag(60)
                    }
                    Toggle("Smooth Scaling (Bilinear)", isOn: $settings.smoothScaling)
                    Toggle("Adaptive Battery/Thermal Pacing", isOn: $settings.adaptiveQuality)
                }

                Section("Viewport & Diagnostics") {
                    Toggle("Show Performance HUD", isOn: $settings.showPerformanceHUD)
                    Button("Reset Zoom to Fit") {
                        onResetZoom()
                        dismiss()
                    }
                    Button("Force Full Framebuffer Refresh") {
                        onFullRefresh()
                        dismiss()
                    }
                }

                Section("Session Info") {
                    LabeledContent("Host", value: "\(session.profile.host):\(session.profile.port)")
                    LabeledContent("Desktop", value: session.desktopName.isEmpty ? "—" : session.desktopName)
                    LabeledContent("Resolution", value: "\(Int(session.framebufferSize.width)) × \(Int(session.framebufferSize.height))")
                    if let client = session.client {
                        LabeledContent("RFB Version", value: client.serverVersion)
                        LabeledContent("Security", value: client.negotiatedSecurity.description)
                    }
                }
            }
            .navigationTitle("Display & Performance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
