import SwiftUI
import PocketCore

/// Main launcher screen: saved Macs / macOS VMs, live Bonjour discovery on the LAN,
/// Wake-on-LAN, quick connect, and architecture / host setup guidance.
struct HostListView: View {
    @ObservedObject var vmManager: VirtualMachineManager
    @ObservedObject var network: NetworkManager
    @ObservedObject var settings: AppSettings

    @State private var showAddProfile = false
    @State private var editingProfile: MacProfile?
    @State private var showSettings = false
    @State private var showGuide = false
    @State private var resolvingID: String?
    @State private var alertMessage: String?

    var body: some View {
        NavigationStack {
            List {
                savedSection
                discoveredSection
                architectureSection
            }
            .navigationTitle("macOS Pocket")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showAddProfile = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Mac")
                }
            }
            .onAppear { network.startBrowsing() }
            .onDisappear { network.stopBrowsing() }
            .sheet(isPresented: $showAddProfile) {
                ProfileEditorView { profile, password in
                    vmManager.save(profile)
                    profile.password = password
                }
            }
            .sheet(item: $editingProfile) { existing in
                ProfileEditorView(profile: existing) { updated, password in
                    vmManager.save(updated)
                    updated.password = password
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(settings: settings)
            }
            .sheet(isPresented: $showGuide) {
                SetupGuideSheet()
            }
            .alert("Notice", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
        }
    }

    // MARK: Saved Macs & macOS VMs

    private var savedSection: some View {
        Section {
            if vmManager.profiles.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("No Macs configured yet")
                        .font(.headline)
                    Text("Add a Mac with Screen Sharing enabled, or a macOS Virtualization.framework VM (Tart/UTM) running on a Mac. Tap a discovered Mac below or press +.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Button {
                        showAddProfile = true
                    } label: {
                        Label("Add Mac or macOS VM", systemImage: "plus.circle.fill")
                    }
                    .padding(.top, 4)
                }
                .padding(.vertical, 6)
            } else {
                ForEach(vmManager.profiles) { profile in
                    Button {
                        vmManager.connect(profile, settings: settings)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: profile.kind.symbol)
                                .font(.title2)
                                .foregroundColor(.accentColor)
                                .frame(width: 34)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(profile.name)
                                    .font(.headline)
                                    .foregroundColor(.primary)
                                Text("\(profile.host):\(profile.port) · \(profile.auth.rawValue)")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                if let last = profile.lastConnected {
                                    Text("Last used \(last.formatted(.relative(presentation: .named)))")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                    .contextMenu {
                        Button {
                            vmManager.connect(profile, settings: settings)
                        } label: {
                            Label("Connect", systemImage: "play.fill")
                        }
                        if !profile.macAddress.isEmpty {
                            Button {
                                sendWake(profile)
                            } label: {
                                Label("Send Wake-on-LAN", systemImage: "bolt.horizontal")
                            }
                        }
                        Button {
                            editingProfile = profile
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            vmManager.delete(profile)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            vmManager.delete(profile)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            editingProfile = profile
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                }
            }
        } header: {
            Text("My Macs & macOS VMs")
        }
    }

    // MARK: Bonjour Local Network Discovery

    private var discoveredSection: some View {
        Section {
            if let err = network.browseError {
                Label(err, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundColor(.orange)
            } else if network.discovered.isEmpty {
                HStack(spacing: 10) {
                    if network.browsing {
                        ProgressView().scaleEffect(0.85)
                        Text("Scanning local network for macOS Screen Sharing (_rfb._tcp)…")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else {
                        Text("Local network discovery inactive.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
            } else {
                ForEach(network.discovered) { mac in
                    Button {
                        resolveAndAdd(mac)
                    } label: {
                        HStack {
                            Image(systemName: "bonjour")
                                .foregroundColor(.accentColor)
                            Text(mac.name)
                                .foregroundColor(.primary)
                            Spacer()
                            if resolvingID == mac.id {
                                ProgressView()
                            } else {
                                Text("Add")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.accentColor)
                            }
                        }
                    }
                    .disabled(resolvingID != nil)
                }
            }
        } header: {
            HStack {
                Text("Nearby Macs")
                Spacer()
                Text(network.interface.rawValue)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: Architecture & Setup Guide

    private var architectureSection: some View {
        Section {
            Button {
                showGuide = true
            } label: {
                Label("Mac & macOS VM Setup Guide", systemImage: "book")
            }
        } header: {
            Text("How It Works")
        } footer: {
            Text("Stock iPhones do not expose Hypervisor.framework or JIT to third-party apps, and Apple Silicon macOS requires Apple's Virtualization firmware. macOS Pocket drives a real macOS installation (physical Mac or a Virtualization.framework macOS VM on a Mac) directly from your iPhone via RFB/ARD and Metal.")
        }
    }

    // MARK: Helpers

    private func resolveAndAdd(_ mac: NetworkManager.DiscoveredMac) {
        resolvingID = mac.id
        Task {
            let resolved = await network.resolve(mac)
            resolvingID = nil
            if let (host, port) = resolved {
                editingProfile = MacProfile(name: mac.name, host: host, port: port)
            } else {
                alertMessage = "Could not resolve \(mac.name). Make sure your iPhone and Mac are on the same network and Local Network permission is enabled."
            }
        }
    }

    private func sendWake(_ profile: MacProfile) {
        do {
            try WakeOnLAN.send(mac: profile.macAddress)
            alertMessage = "Sent Wake-on-LAN packet to \(profile.macAddress)."
        } catch {
            alertMessage = "\(error)"
        }
    }
}

// MARK: - Setup Guide Sheet

private struct SetupGuideSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Option 1: Physical Mac (Built-in Screen Sharing)") {
                    step(1, "On your Mac, open System Settings → General → Sharing.")
                    step(2, "Turn on Screen Sharing (or Remote Management).")
                    step(3, "Click the (i) button and verify your macOS user account is allowed. Optionally enable 'VNC viewers may control screen with password'.")
                    step(4, "Optional: turn on File Sharing so you can browse your Mac's files directly in iOS Files via SMB.")
                    step(5, "In macOS Pocket, tap your Mac under Nearby Macs (or enter its hostname / Tailscale IP).")
                }

                Section("Option 2: Dedicated macOS VM (Tart / Virtualization.framework)") {
                    step(1, "On an Apple Silicon Mac, install Tart (brew install cirruslabs/cli/tart) or UTM.")
                    step(2, "Pull or create a real macOS VM image: tart clone ghcr.io/cirruslabs/macos-sequoia-base:latest pocket-mac")
                    step(3, "Run the VM with VNC exposed: tart run pocket-mac --vnc --no-graphics (or use host/tart_macos_vm.sh from this repo).")
                    step(4, "Connect from macOS Pocket to the Mac's IP and the printed VNC port to watch and drive a real macOS VM boot.")
                }

                Section("Remote Access Away From Home") {
                    Text("macOS Screen Sharing uses RFB over TCP 5900. Over the internet, never expose port 5900 directly; use a private WireGuard / Tailscale mesh between your iPhone and Mac, or an SSH tunnel.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section("Touch & Hardware Controls") {
                    Text("Trackpad mode: 1-finger drag moves pointer, tap clicks, 2-finger tap right-clicks, long-press + drag moves windows or selects text, 2-finger drag scrolls, pinch zooms.\nDirect touch mode: tap/drag directly on macOS UI, long-press right-clicks.\nHardware Bluetooth keyboards and mice work automatically.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Setup Guide")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(n)")
                .font(.caption.bold())
                .foregroundColor(.white)
                .frame(width: 20, height: 20)
                .background(Color.accentColor, in: Circle())
            Text(text).font(.subheadline)
        }
        .padding(.vertical, 2)
    }
}
