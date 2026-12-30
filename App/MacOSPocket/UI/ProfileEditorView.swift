import SwiftUI
import PocketCore

/// Add or edit a Mac / macOS VM connection profile.
struct ProfileEditorView: View {
    @State var profile: MacProfile
    @State private var password: String
    @State private var testing = false
    @State private var testStatus: String?
    @State private var testSucceeded: Bool?

    let isNew: Bool
    let onSave: (MacProfile, String) -> Void
    @Environment(\.dismiss) private var dismiss

    init(profile: MacProfile? = nil, onSave: @escaping (MacProfile, String) -> Void) {
        let p = profile ?? MacProfile(name: "", host: "")
        _profile = State(initialValue: p)
        _password = State(initialValue: profile?.password ?? "")
        isNew = profile == nil
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Target Mac") {
                    TextField("Display Name (e.g. Studio Mac)", text: $profile.name)
                    Picker("Type", selection: $profile.kind) {
                        ForEach(MacProfile.Kind.allCases) { k in
                            Label(k.rawValue, systemImage: k.symbol).tag(k)
                        }
                    }
                    TextField("Hostname or IP (e.g. mac.local or 100.x.y.z)", text: $profile.host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    HStack {
                        Text("Port")
                        Spacer()
                        TextField("5900", value: $profile.port, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                }

                Section {
                    Picker("Method", selection: $profile.auth) {
                        ForEach(MacProfile.Auth.allCases) { a in
                            Text(a.rawValue).tag(a)
                        }
                    }
                    if profile.auth == .macAccount {
                        TextField("macOS Short Username", text: $profile.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    if profile.auth != .none {
                        SecureField(profile.auth == .macAccount ? "macOS Account Password" : "VNC Password", text: $password)
                    }
                } header: {
                    Text("Authentication")
                } footer: {
                    Text("Credentials are stored locally in the iOS Keychain (this-device-only). For macOS Screen Sharing, use your macOS account (ARD security type 30) or enable a VNC password.")
                }

                Section {
                    TextField("MAC Address (optional, aa:bb:cc:dd:ee:ff)", text: $profile.macAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.body.monospaced())
                } header: {
                    Text("Wake-on-LAN")
                } footer: {
                    Text("Used to wake a sleeping Mac on the local network before opening Screen Sharing. Requires Apple's multicast networking entitlement for broadcast packets.")
                }

                Section {
                    Button {
                        runReachabilityTest()
                    } label: {
                        HStack {
                            Label("Test TCP Reachability", systemImage: "network")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(testing || profile.host.trimmingCharacters(in: .whitespaces).isEmpty)

                    if let status = testStatus {
                        HStack(spacing: 8) {
                            Image(systemName: testSucceeded == true ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundColor(testSucceeded == true ? .green : .orange)
                            Text(status)
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "Add Mac" : "Edit Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var cleaned = profile
                        cleaned.host = cleaned.host.trimmingCharacters(in: .whitespacesAndNewlines)
                        cleaned.username = cleaned.username.trimmingCharacters(in: .whitespacesAndNewlines)
                        cleaned.macAddress = cleaned.macAddress.trimmingCharacters(in: .whitespacesAndNewlines)
                        if cleaned.name.trimmingCharacters(in: .whitespaces).isEmpty {
                            cleaned.name = cleaned.host
                        }
                        onSave(cleaned, password)
                        dismiss()
                    }
                    .disabled(profile.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func runReachabilityTest() {
        let host = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = profile.port
        testing = true
        testStatus = nil
        testSucceeded = nil
        Task {
            let reachable = await BootManager.portOpen(host: host, port: port)
            testing = false
            testSucceeded = reachable
            testStatus = reachable
                ? "TCP port \(port) on \(host) is open and accepting connections."
                : "Could not reach \(host):\(port). Verify Screen Sharing is enabled and both devices are on the same network or VPN (e.g. Tailscale)."
        }
    }
}
