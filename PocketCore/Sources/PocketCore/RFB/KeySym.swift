// X11 keysyms used by the RFB KeyEvent message, plus mapping tables from USB HID usages
// (what iOS reports for hardware keyboards via UIKey.keyCode) and Unicode scalars.

public enum KeySym {
    public static let backspace: UInt32 = 0xFF08
    public static let tab: UInt32 = 0xFF09
    public static let returnKey: UInt32 = 0xFF0D
    public static let escape: UInt32 = 0xFF1B
    public static let delete: UInt32 = 0xFFFF
    public static let home: UInt32 = 0xFF50
    public static let left: UInt32 = 0xFF51
    public static let up: UInt32 = 0xFF52
    public static let right: UInt32 = 0xFF53
    public static let down: UInt32 = 0xFF54
    public static let pageUp: UInt32 = 0xFF55
    public static let pageDown: UInt32 = 0xFF56
    public static let end: UInt32 = 0xFF57
    public static let insert: UInt32 = 0xFF63
    public static let f1: UInt32 = 0xFFBE
    public static let shiftL: UInt32 = 0xFFE1
    public static let shiftR: UInt32 = 0xFFE2
    public static let controlL: UInt32 = 0xFFE3
    public static let controlR: UInt32 = 0xFFE4
    public static let capsLock: UInt32 = 0xFFE5
    public static let metaL: UInt32 = 0xFFE7
    public static let metaR: UInt32 = 0xFFE8
    public static let altL: UInt32 = 0xFFE9   // macOS: Option
    public static let altR: UInt32 = 0xFFEA
    public static let superL: UInt32 = 0xFFEB // macOS: Command (most servers)
    public static let superR: UInt32 = 0xFFEC
    public static let space: UInt32 = 0x0020

    public static func function(_ n: Int) -> UInt32 { f1 + UInt32(n - 1) }

    /// Keysym for a Unicode scalar: Latin-1 maps directly, everything else uses the 0x01000000 Unicode range.
    public static func forScalar(_ s: Unicode.Scalar) -> UInt32 {
        switch s {
        case "\n", "\r": return returnKey
        case "\t": return tab
        case "\u{8}": return backspace
        case "\u{1B}": return escape
        default: break
        }
        let v = s.value
        if (0x20...0x7E).contains(v) || (0xA0...0xFF).contains(v) { return v }
        return 0x0100_0000 | v
    }

    /// USB HID keyboard usage (page 0x07) -> unshifted keysym. Letters map to lowercase; the server applies Shift.
    public static func forHIDUsage(_ usage: Int, commandKeysym: UInt32 = superL) -> UInt32? {
        switch usage {
        case 0x04...0x1D: return UInt32(0x61 + usage - 0x04)            // a-z
        case 0x1E...0x26: return UInt32(0x31 + usage - 0x1E)            // 1-9
        case 0x27: return 0x30                                         // 0
        case 0x28: return returnKey
        case 0x29: return escape
        case 0x2A: return backspace
        case 0x2B: return tab
        case 0x2C: return space
        case 0x2D: return 0x2D  // -
        case 0x2E: return 0x3D  // =
        case 0x2F: return 0x5B  // [
        case 0x30: return 0x5D  // ]
        case 0x31: return 0x5C  // backslash
        case 0x32: return 0x5C  // non-US #
        case 0x33: return 0x3B  // ;
        case 0x34: return 0x27  // '
        case 0x35: return 0x60  // `
        case 0x36: return 0x2C  // ,
        case 0x37: return 0x2E  // .
        case 0x38: return 0x2F  // /
        case 0x39: return capsLock
        case 0x3A...0x45: return function(usage - 0x3A + 1)            // F1-F12
        case 0x49: return insert
        case 0x4A: return home
        case 0x4B: return pageUp
        case 0x4C: return delete
        case 0x4D: return end
        case 0x4E: return pageDown
        case 0x4F: return right
        case 0x50: return left
        case 0x51: return down
        case 0x52: return up
        case 0x54: return 0xFFAF // KP /
        case 0x55: return 0xFFAA // KP *
        case 0x56: return 0xFFAD // KP -
        case 0x57: return 0xFFAB // KP +
        case 0x58: return 0xFF8D // KP Enter
        case 0x59...0x61: return UInt32(0xFFB1 + usage - 0x59)        // KP 1-9
        case 0x62: return 0xFFB0 // KP 0
        case 0x63: return 0xFFAE // KP .
        case 0x64: return 0x3C   // non-US backslash (ISO key)
        case 0x67: return 0xFFBD // KP =
        case 0x68...0x6F: return function(usage - 0x68 + 13)           // F13-F20
        case 0xE0: return controlL
        case 0xE1: return shiftL
        case 0xE2: return altL
        case 0xE3: return commandKeysym
        case 0xE4: return controlR
        case 0xE5: return shiftR
        case 0xE6: return altR
        case 0xE7: return commandKeysym == superL ? superR : metaR
        default: return nil
        }
    }
}

/// Named macOS actions mapped to the real keyboard shortcuts that trigger them on the remote Mac.
public enum MacShortcut: String, CaseIterable, Identifiable {
    case spotlight, missionControl, appSwitcher, appExposé, showDesktop, launchpadFinder, forceQuit
    case screenshotArea, quitApp, closeWindow, newWindow, copy, paste, cut, undo, selectAll, find
    case lockScreen, preferences, hideApp, minimize, fullScreen

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .spotlight: return "Spotlight"
        case .missionControl: return "Mission Control"
        case .appSwitcher: return "App Switcher"
        case .appExposé: return "App Exposé"
        case .showDesktop: return "Show Desktop"
        case .launchpadFinder: return "Applications Folder"
        case .forceQuit: return "Force Quit"
        case .screenshotArea: return "Screenshot Area"
        case .quitApp: return "Quit App"
        case .closeWindow: return "Close Window"
        case .newWindow: return "New Window"
        case .copy: return "Copy"
        case .paste: return "Paste"
        case .cut: return "Cut"
        case .undo: return "Undo"
        case .selectAll: return "Select All"
        case .find: return "Find"
        case .lockScreen: return "Lock Screen"
        case .preferences: return "App Settings"
        case .hideApp: return "Hide App"
        case .minimize: return "Minimize"
        case .fullScreen: return "Full Screen"
        }
    }

    public var symbol: String {
        switch self {
        case .spotlight: return "magnifyingglass"
        case .missionControl: return "rectangle.3.group"
        case .appSwitcher: return "square.on.square"
        case .appExposé: return "rectangle.stack"
        case .showDesktop: return "menubar.dock.rectangle"
        case .launchpadFinder: return "square.grid.3x3"
        case .forceQuit: return "xmark.octagon"
        case .screenshotArea: return "camera.viewfinder"
        case .quitApp: return "power"
        case .closeWindow: return "xmark.square"
        case .newWindow: return "plus.square"
        case .copy: return "doc.on.doc"
        case .paste: return "doc.on.clipboard"
        case .cut: return "scissors"
        case .undo: return "arrow.uturn.backward"
        case .selectAll: return "selection.pin.in.out"
        case .find: return "text.magnifyingglass"
        case .lockScreen: return "lock"
        case .preferences: return "gearshape"
        case .hideApp: return "eye.slash"
        case .minimize: return "minus.square"
        case .fullScreen: return "arrow.up.left.and.arrow.down.right"
        }
    }

    /// Key sequence (modifiers first). `cmd` is the keysym the user's Mac interprets as Command.
    public func keysyms(cmd: UInt32) -> [UInt32] {
        let ctrl = KeySym.controlL, opt = KeySym.altL, shift = KeySym.shiftL
        switch self {
        case .spotlight: return [cmd, KeySym.space]
        case .missionControl: return [ctrl, KeySym.up]
        case .appSwitcher: return [cmd, KeySym.tab]
        case .appExposé: return [ctrl, KeySym.down]
        case .showDesktop: return [KeySym.function(11)]
        case .launchpadFinder: return [cmd, shift, 0x61] // ⌘⇧A opens /Applications in Finder
        case .forceQuit: return [cmd, opt, KeySym.escape]
        case .screenshotArea: return [cmd, shift, 0x34]
        case .quitApp: return [cmd, 0x71]
        case .closeWindow: return [cmd, 0x77]
        case .newWindow: return [cmd, 0x6E]
        case .copy: return [cmd, 0x63]
        case .paste: return [cmd, 0x76]
        case .cut: return [cmd, 0x78]
        case .undo: return [cmd, 0x7A]
        case .selectAll: return [cmd, 0x61]
        case .find: return [cmd, 0x66]
        case .lockScreen: return [ctrl, cmd, 0x71]
        case .preferences: return [cmd, 0x2C]
        case .hideApp: return [cmd, 0x68]
        case .minimize: return [cmd, 0x6D]
        case .fullScreen: return [ctrl, cmd, 0x66]
        }
    }
}
