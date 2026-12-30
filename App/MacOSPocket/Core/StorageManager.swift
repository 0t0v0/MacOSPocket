import Foundation
import SwiftUI
import PocketCore

enum PointerMode: String, CaseIterable, Identifiable, Codable {
    case trackpad = "Trackpad (relative)"
    case direct = "Direct touch"
    var id: String { rawValue }
}

enum CommandKeyMapping: String, CaseIterable, Identifiable, Codable {
    case superKey = "Super (default)"
    case metaKey = "Meta"
    var id: String { rawValue }
    var keysym: UInt32 { self == .superKey ? KeySym.superL : KeySym.metaL }
}

/// User-tunable settings, persisted in UserDefaults.
final class AppSettings: ObservableObject {
    private let d = UserDefaults.standard

    @Published var pointerMode: PointerMode { didSet { d.set(pointerMode.rawValue, forKey: "pointerMode") } }
    @Published var colorQuality: ColorQuality { didSet { d.set(colorQuality.rawValue, forKey: "colorQuality") } }
    @Published var maxFPS: Int { didSet { d.set(maxFPS, forKey: "maxFPS") } }
    @Published var smoothScaling: Bool { didSet { d.set(smoothScaling, forKey: "smoothScaling") } }
    /// Fraction of native device pixels used for the Metal drawable (lower = less GPU/battery).
    @Published var renderScale: Double { didSet { d.set(renderScale, forKey: "renderScale") } }
    @Published var cursorSpeed: Double { didSet { d.set(cursorSpeed, forKey: "cursorSpeed") } }
    @Published var scrollSpeed: Double { didSet { d.set(scrollSpeed, forKey: "scrollSpeed") } }
    @Published var invertScroll: Bool { didSet { d.set(invertScroll, forKey: "invertScroll") } }
    @Published var commandKey: CommandKeyMapping { didSet { d.set(commandKey.rawValue, forKey: "commandKey") } }
    @Published var syncClipboardFromMac: Bool { didSet { d.set(syncClipboardFromMac, forKey: "syncClipboardFromMac") } }
    @Published var showPerformanceHUD: Bool { didSet { d.set(showPerformanceHUD, forKey: "showPerformanceHUD") } }
    @Published var keepAwake: Bool { didSet { d.set(keepAwake, forKey: "keepAwake") } }
    @Published var adaptiveQuality: Bool { didSet { d.set(adaptiveQuality, forKey: "adaptiveQuality") } }
    @Published var useZRLE: Bool { didSet { d.set(useZRLE, forKey: "useZRLE") } }

    init() {
        d.register(defaults: ["maxFPS": 60, "smoothScaling": true, "renderScale": 1.0, "cursorSpeed": 1.0,
                              "scrollSpeed": 1.0, "syncClipboardFromMac": true, "showPerformanceHUD": false,
                              "keepAwake": true, "adaptiveQuality": true, "useZRLE": true])
        pointerMode = PointerMode(rawValue: d.string(forKey: "pointerMode") ?? "") ?? .trackpad
        colorQuality = ColorQuality(rawValue: d.string(forKey: "colorQuality") ?? "") ?? .full
        maxFPS = d.integer(forKey: "maxFPS")
        smoothScaling = d.bool(forKey: "smoothScaling")
        renderScale = d.double(forKey: "renderScale")
        cursorSpeed = d.double(forKey: "cursorSpeed")
        scrollSpeed = d.double(forKey: "scrollSpeed")
        invertScroll = d.bool(forKey: "invertScroll")
        commandKey = CommandKeyMapping(rawValue: d.string(forKey: "commandKey") ?? "") ?? .superKey
        syncClipboardFromMac = d.bool(forKey: "syncClipboardFromMac")
        showPerformanceHUD = d.bool(forKey: "showPerformanceHUD")
        keepAwake = d.bool(forKey: "keepAwake")
        adaptiveQuality = d.bool(forKey: "adaptiveQuality")
        useZRLE = d.bool(forKey: "useZRLE")
    }

    var preferredEncodings: [RFBEncoding] {
        (useZRLE ? [.zrle, .hextile] : [.hextile]) + [.copyRect, .raw, .cursor, .desktopSize, .lastRect]
    }
}

/// Persists Mac profiles as JSON in Application Support (secrets live in the Keychain).
final class StorageManager {
    static let shared = StorageManager()

    private var profilesURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("profiles.json")
    }

    /// Folder exposed in the Files app (UIFileSharingEnabled) for files moved to/from the Mac.
    var transferFolder: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Transfers")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func loadProfiles() -> [MacProfile] {
        guard let data = try? Data(contentsOf: profilesURL) else { return [] }
        return (try? JSONDecoder().decode([MacProfile].self, from: data)) ?? []
    }

    func saveProfiles(_ profiles: [MacProfile]) {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        try? data.write(to: profilesURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
