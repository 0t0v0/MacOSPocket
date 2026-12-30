import Foundation
import Security
import PocketCore

/// A Mac (or macOS virtual machine running on a Mac) that the iPhone can drive.
struct MacProfile: Identifiable, Codable, Hashable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case physicalMac = "Mac"
        case virtualMachine = "macOS VM (Tart/UTM on a Mac)"
        var id: String { rawValue }
        var symbol: String { self == .physicalMac ? "desktopcomputer" : "shippingbox" }
    }

    enum Auth: String, Codable, CaseIterable, Identifiable {
        case macAccount = "macOS user account"
        case vncPassword = "VNC password"
        case none = "No authentication"
        var id: String { rawValue }
    }

    var id = UUID()
    var name: String
    var host: String
    var port: UInt16 = 5900
    var kind: Kind = .physicalMac
    var auth: Auth = .macAccount
    var username: String = ""
    /// Optional MAC address for Wake-on-LAN.
    var macAddress: String = ""
    var lastConnected: Date?

    var password: String {
        get { Keychain.read(account: id.uuidString) ?? "" }
        nonmutating set { Keychain.write(account: id.uuidString, value: newValue) }
    }

    func rfbConfiguration(settings: AppSettings) -> RFBConfiguration {
        var c = RFBConfiguration(host: host.trimmingCharacters(in: .whitespaces), port: port)
        switch auth {
        case .macAccount: c.username = username; c.password = password
        case .vncPassword: c.password = password
        case .none: break
        }
        c.quality = settings.colorQuality
        c.maxUpdatesPerSecond = Double(settings.maxFPS)
        c.encodings = settings.preferredEncodings
        return c
    }
}

/// Minimal Keychain wrapper (generic passwords, this-device-only, available after first unlock).
enum Keychain {
    private static let service = "com.macospocket.credentials"

    static func write(account: String, value: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func read(account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(account: String) { write(account: account, value: "") }
}
