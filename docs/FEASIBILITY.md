# macOS Pocket — Technical Feasibility Analysis

Status date: 2026-12-29. Target: a standard, **non-jailbroken** iPhone with an App Store / developer-signed build.

## 1. iOS restrictions that matter

| Restriction | Effect on "run macOS on the iPhone" |
|---|---|
| **No Hypervisor.framework / Virtualization.framework on iOS.** The kernel contains hypervisor code (A15+/SPTM), but it is gated behind the private `com.apple.private.hypervisor` entitlement that Apple does not grant to third-party apps. | No hardware-assisted virtualization. That rules out the only way Apple Silicon macOS can run as a guest. |
| **No JIT (W^X, no `dynamic-codesigning` entitlement).** Workarounds (AltJIT, StikDebug, TrollStore) need sideloading plus a debugger attached per launch. iOS 26 broke the old method; the new mirror-mapping trick depends on the device and version. App Store apps never get JIT. | QEMU TCG has to fall back to an interpreter (UTM SE's "threaded interpreter"), which is 10–50× slower than JIT. |
| **Apple Silicon macOS guests need Apple's VZ firmware/boot chain** (`VZMacOSBootLoader`, AVP devices, SEP emulation). QEMU has no machine model for an Apple Silicon Mac. | There is no QEMU target that boots arm64 macOS (Big Sur+), with or without JIT. |
| **x86 macOS under QEMU** needs an OpenCore "Hackintosh" setup, ~4–8 GB of guest RAM, and runs without GPU acceleration. | Under TCG without JIT on an iPhone, booting takes hours (if it boots at all) and the result is unusable. UTM's own community reports macOS on UTM SE as "No". It also violates the macOS SLA (non-Apple-branded virtual hardware). |
| **Memory**: iOS jetsams apps above roughly 50–60 % of device RAM (about 3–5 GB on 6–8 GB devices) unless the increased-memory-limit entitlement is approved. | A modern macOS guest needs ≥ 4 GB on its own. |
| **Licensing**: the macOS SLA allows macOS VMs only on Apple-branded computers already running macOS. | Even a technically working guest on iOS would not be licensed. |

## 2. Engines evaluated

| Engine | Runs on stock iPhone? | Can boot real modern macOS there? | Verdict |
|---|---|---|---|
| Apple Virtualization.framework | **No** (macOS-only API) | — | Not available |
| Hypervisor.framework / ARM64 HV | **No** (private entitlement) | — | Not available |
| KVM | No (Linux kernel feature) | — | N/A |
| QEMU + JIT (UTM) | Only sideloaded with a JIT enabler; fragile on iOS 26 | No arm64 Mac machine model; x86 via OpenCore is impractical | Rejected |
| QEMU TCG interpreter (UTM SE) | Yes | No (orders of magnitude too slow, no Mac model) | Rejected |
| **Remote Mac backend (RFB/VNC → macOS Screen Sharing)** | **Yes** | **Yes: genuine macOS on Apple hardware** (physical Mac, or a macOS VM made with Virtualization.framework via Tart/UTM on that Mac) | **Selected** |

## 3. What runs where

**Runs locally on the iPhone (implemented in this project):**
- The complete RFB 3.3/3.7/3.8 client, including Apple's 3.889 variant
- Authentication: None, VNC (DES challenge), and Apple Remote Desktop (security type 30: Diffie-Hellman → MD5 → AES-128 credentials)
- Decoders: Raw, CopyRect, Hextile, ZRLE (zlib), plus the DesktopSize and Cursor pseudo-encodings
- Metal framebuffer renderer with dirty-region texture uploads, zoom/pan, and a locally composited cursor
- Input: touch-trackpad and direct-touch modes, tap/right-click/drag/scroll gestures, software keyboard, hardware keyboards (HID usage → X11 keysym), external mice/trackpads (pointer interaction plus GameController `GCMouse`)
- Clipboard sync (RFB cut-text), file import/export through the Files app, Bonjour discovery, Wake-on-LAN, and performance monitoring

**Requires the remote Mac (which is where macOS really runs):**
- The macOS kernel, WindowServer, Finder, Dock, menu bar, Safari, Terminal, System Settings, and every application
- Optional: a macOS **virtual machine** on that Mac (Tart/UTM on Virtualization.framework), which gives you a disposable "Mac in your pocket" that the iPhone boots and drives

## 4. Consequences for the requested feature list

- *Finder, Dock, menu bar, window management, Control Center, Notification Center, Spotlight, System Settings, Terminal, Safari*: **genuine**, because they are streamed from real macOS. The app does **not** reimplement any of them; doing so would be the "fake desktop" the brief forbids. The iPhone side adds a shortcut bar that sends the real key combinations (⌘Space → Spotlight, ⌃↑ → Mission Control, ⌘⇥ → app switcher, and so on).
- *"Boot process"*: the app shows real connection phases (resolve → TCP → protocol → auth → init → first frame) and can wake a sleeping Mac with Wake-on-LAN. If the Mac is booting, you see the real macOS boot/login screen once its VNC server is up. With a Tart VM, `tart run --vnc` starts a real VM boot.
- *File import/export*: RFB has no file transfer. The closest real alternative: iOS Files can mount the Mac's SMB share (macOS File Sharing), and the app's import/export uses the system document picker, which writes directly into that share.
- *Clipboard*: RFB cut-text is Latin-1. Apple's server forwards text with some restrictions, and non-Latin-1 characters may be lost.
- *Wake-on-LAN*: broadcast UDP from iOS needs the `com.apple.developer.networking.multicast` entitlement, which Apple must approve. Without it, only unicast to a known address works.

## 5. Plan
1. `PocketCore` Swift package (platform-independent): crypto, RFB protocol, decoders, keysyms. Tested on Linux against a real VNC server (TigerVNC/x11vnc).
2. iOS app (SwiftUI + UIKit + Metal) built on `PocketCore`.
3. Host setup scripts for a physical Mac and for a Tart macOS VM.
4. XcodeGen project plus a GitHub Actions workflow to build the app on a macOS runner.
