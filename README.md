# macOS Pocket — Real macOS Experience for iPhone

**macOS Pocket** is an iPhone application (Swift, SwiftUI, UIKit, Metal, and a tested pure-Swift RFB/ARD protocol engine) that boots into and drives a **real, genuine macOS operating system** directly from an iPhone — never a fake desktop, simulator, or shell mock.

---

## 1. Technical Feasibility Summary

Full analysis: [docs/FEASIBILITY.md](docs/FEASIBILITY.md).

Why macOS cannot execute locally inside a standard, non-jailbroken iPhone:

1. **No Hypervisor / Virtualization APIs on iOS** — `Virtualization.framework` is macOS-only, and `Hypervisor.framework` on iOS is gated behind `com.apple.private.hypervisor`, which Apple does not grant to third-party apps.
2. **No JIT on stock iOS** — W^X restrictions block dynamic code generation in App Store / standard developer builds. QEMU TCG must fall back to an interpreter (like UTM SE), which is 10–50× slower than JIT.
3. **No Apple Silicon Mac emulation target in QEMU** — Booting ARM64 macOS (Big Sur and newer) requires Apple's proprietary `VZMacOSBootLoader`, AVP paravirtualized devices, and SEP firmware. x86_64 macOS via OpenCore lacks GPU acceleration, requires 4–8 GB RAM (exceeding iOS jetsam limits), and cannot boot practically under a non-JIT interpreter.
4. **Licensing** — The macOS Software License Agreement restricts macOS virtualization to Apple-branded computers running macOS.

### Architecture Chosen

**Real macOS execution backend + native Metal iPhone client:**

- **Where macOS executes:** Either your physical Mac (built-in Screen Sharing / Apple Remote Desktop) **or** a dedicated genuine macOS virtual machine running on an Apple Silicon Mac via Apple's `Virtualization.framework` (e.g., via Tart or UTM).
- **What runs natively on iPhone:**
  - Complete RFB 3.3 / 3.7 / 3.8 / Apple `3.889` protocol client (`PocketCore`)
  - Authentication: **None**, **VNC Password (DES)**, and **Apple Remote Desktop (security type 30: Diffie-Hellman → MD5 → AES-128)**
  - Decoders: **ZRLE (persistent zlib)**, **Hextile**, **CopyRect**, **Raw**, **DesktopSize**, and **Cursor** pseudo-encoding
  - **Metal** GPU renderer with dirty-rectangle texture uploads, on-demand drawing, zoom/pan, and locally composited cursor
  - **iPhone Input:** Trackpad & Direct Touch gestures, software keyboard + macOS modifier/function accessory bar, hardware Bluetooth keyboards (USB HID → X11 keysyms), external Bluetooth/USB mice (`GCMouse` + UIKit indirect pointers), and one-tap real macOS shortcuts (Spotlight, Mission Control, App Switcher, Force Quit, etc.)
  - **Integration:** Clipboard sync (RFB `ClientCutText`/`ServerCutText`), file import/export + direct Files app SMB mounting, Bonjour `_rfb._tcp` LAN discovery, Wake-on-LAN, and live thermal/battery/network performance monitoring with adaptive FPS pacing.

Because every pixel and window comes from real macOS, **Finder, Dock, Menu Bar, WindowServer, Spotlight, Control Center, Notification Center, System Settings, Terminal, Safari, and every installed Mac app are 100% real.**

---

## 2. Project Structure

```text
MacOSPocket/
├── docs/
│   └── FEASIBILITY.md                # Full technical feasibility evaluation
├── PocketCore/                       # Cross-platform Swift Package (iOS, macOS, Linux)
│   ├── Package.swift
│   ├── Sources/
│   │   ├── CZlib/                    # System zlib shim
│   │   ├── PocketCore/
│   │   │   ├── Crypto/               # DES, MD5, AES128, BigUInt, ARDAuth (type 30)
│   │   │   ├── RFB/                  # TCPTransport, Framebuffer, Decoders, RFBClient, KeySym
│   │   │   └── Net/                  # WakeOnLAN
│   │   └── rfbprobe/                 # CLI driver for end-to-end testing against real VNC servers
│   ├── Tests/PocketCoreTests/        # 15 unit tests (FIPS/RFC vectors + Python ARD reference)
│   └── scripts/
│       ├── ard_reference.py          # Independent OpenSSL/Python ARD test vector generator
│       └── integration_test.sh       # End-to-end tests against real TigerVNC & x11vnc
├── App/                              # iPhone Xcode project (iOS 16+)
│   ├── MacOSPocket.xcodeproj/        # Ready-to-open Xcode project + shared scheme
│   ├── project.yml                   # XcodeGen specification (optional regeneration)
│   ├── ExportOptions.plist           # IPA export configuration
│   └── MacOSPocket/
│       ├── App/MacOSPocketApp.swift
│       ├── Core/
│       │   ├── MacProfile.swift      # Host profile + Keychain credentials
│       │   ├── StorageManager.swift  # Profile persistence + Files Transfers folder
│       │   ├── BootManager.swift     # Real observed boot/connection phases + Wake-on-LAN
│       │   ├── NetworkManager.swift  # Bonjour _rfb._tcp discovery + path monitor
│       │   ├── PerformanceMonitor.swift # Mach CPU/RAM, FPS, RTT, thermal/battery pacing
│       │   └── RemoteSession.swift   # RemoteSession + VirtualMachineManager
│       ├── Display/
│       │   ├── DisplayRenderer.swift # Metal dirty-rect framebuffer & cursor renderer
│       │   └── RemoteDisplayView.swift # MTKView + touch/pointer/keyboard handlers
│       ├── Input/
│       │   ├── InputManager.swift    # Pointer, scroll, latched/locked modifiers, HID keys
│       │   ├── KeyboardAccessoryBar.swift # Esc, Tab, ⌃⌥⌘⇧, arrows, F1–F12 bar
│       │   └── ExternalMouseController.swift # GameController GCMouse bridge
│       ├── Desktop/
│       │   └── DesktopEnvironment.swift # Full-screen desktop, boot HUD, control bar, sheets
│       ├── Files/
│       │   └── PocketFileManager.swift  # Document import/export + Files SMB share launcher
│       ├── UI/
│       │   ├── HostListView.swift    # Saved Macs/VMs, Nearby Macs, setup guide
│       │   ├── ProfileEditorView.swift # Add/edit profile + live TCP reachability test
│       │   ├── SettingsView.swift    # Quality, FPS, render scale, input, power settings
│       │   └── FileTransferSheet.swift
│       └── Resources/
│           ├── Info.plist
│           ├── MacOSPocket.entitlements
│           └── Assets.xcassets/
├── host/
│   ├── enable_screen_sharing.sh      # Configure physical Mac + print LAN/WOL info
│   └── tart_macos_vm.sh              # Boot real Apple Silicon macOS VM via Virtualization.framework
├── scripts/
│   └── build_ipa.sh                  # Build signed or unsigned sideloadable .ipa on macOS
└── .github/workflows/ci.yml          # Linux core tests + macOS iOS build & IPA artifact
```

---

## 3. Host Configuration (Real macOS Backend)

### Option A: Physical Mac (macOS Screen Sharing)

On your Mac, run:

```bash
bash host/enable_screen_sharing.sh
```

And ensure in **System Settings → General → Sharing**:
- **Screen Sharing** is **On** (click `(i)` and allow your macOS user account; optionally set a VNC password).
- **File Sharing** is **On** if you want direct SMB filesystem access from the iOS Files app.

For access outside your home Wi-Fi, connect both devices to a private mesh VPN such as **Tailscale** or **WireGuard** (never expose TCP port `5900` directly to the public internet).

### Option B: Dedicated Bootable macOS Virtual Machine (Apple Silicon Mac)

On an Apple Silicon Mac, run:

```bash
bash host/tart_macos_vm.sh pocket-mac
```

This uses **Tart** (built on Apple's `Virtualization.framework`) to clone and boot a genuine ARM64 macOS virtual machine with its live graphical boot and desktop served over VNC. Connect from macOS Pocket using the host IP, port, and VNC password printed by Tart.

---

## 4. Building & Installing on iPhone

### Requirements
- A Mac with **Xcode 15+** (iOS 16+ SDK)
- An iPhone running **iOS 16 or newer** (no jailbreak, no JIT required)

### Option 1: Run directly from Xcode
1. Open `App/MacOSPocket.xcodeproj` in Xcode (or regenerate it with `cd App && xcodegen generate`).
2. Select the **MacOSPocket** target → **Signing & Capabilities** → select your Apple Developer Team (a free Apple ID works for personal device installation).
3. Connect your iPhone and press **Run (`⌘R`)**.

### Option 2: Build an IPA (`scripts/build_ipa.sh`)
- **Signed IPA (Xcode / Apple Developer account):**
  ```bash
  DEVELOPMENT_TEAM=YOUR_TEAM_ID bash scripts/build_ipa.sh
  ```
- **Unsigned IPA (for AltStore / SideStore / Sideloadly):**
  ```bash
  UNSIGNED=1 bash scripts/build_ipa.sh
  # Output: build/MacOSPocket-unsigned.ipa
  ```

---

## 5. Testing & Verification

### Verified on Linux (Swift 6.0.3)
- **Unit tests (`cd PocketCore && swift test`):** 15/15 passing:
  - FIPS 46-3 DES block encryption & bit-reversed VNC challenge-response
  - RFC 1321 MD5
  - FIPS 197 AES-128 ECB
  - 1024-bit Montgomery modular exponentiation & complete Apple Remote Desktop (type 30) response cross-checked byte-for-byte against an independent Python + OpenSSL (`cryptography`) reference
  - USB HID → X11 keysym mapping, Unicode scalars, macOS shortcuts, pixel format conversion, overlapping CopyRect, and Wake-on-LAN magic packets
- **End-to-end integration tests (`cd PocketCore && ./scripts/integration_test.sh`):** 10/10 passing against real **TigerVNC (`Xvnc`)** and **x11vnc** servers:
  - VNC password auth (accepted on valid password, rejected on wrong password)
  - ZRLE, Hextile, and Raw decoding — verified non-empty and byte-for-byte identical across all three decoders
  - 32-bit, 16-bit (RGB565), and 8-bit (BGR233) color depth modes
  - Real pointer click + keyboard injection executing a shell command inside a live `xterm` session on the server
  - `RFB 3.8` Security Type `None` against `x11vnc`
  - Clipboard (`ClientCutText`) reaching the server's X11 cut buffer
- **iOS app Swift syntax verification:** All 18 Swift files under `App/MacOSPocket/` parsed cleanly with `swiftc -parse`.

> **Build environment note:** Because this workspace runs on Ubuntu Linux, full iOS SDK compilation and on-device Metal testing require running Xcode on macOS (automated via `.github/workflows/ci.yml` on `macos-15`).
