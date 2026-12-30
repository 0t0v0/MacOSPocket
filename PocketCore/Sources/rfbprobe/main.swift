// rfbprobe: command-line driver for PocketCore. Connects to a real VNC / macOS Screen Sharing server,
// reports every protocol phase, waits for framebuffer updates, optionally injects input, and dumps
// the received screen to a PPM image. Used to verify the protocol stack end-to-end off-device.
//
// usage: rfbprobe <host> [port] [--user U] [--password P] [--quality full|medium|low]
//                 [--updates N] [--out file.ppm] [--type "text"] [--click x,y] [--encodings zrle,hextile,raw]

import Foundation
import PocketCore

final class Probe: RFBClientDelegate {
    let done = DispatchSemaphore(value: 0)
    var updates = 0
    var target = 3
    var finished = false
    var failed: String?
    var cursorSeen = false
    var clipboard: String?

    func rfbClient(_ client: RFBClient, phaseChanged phase: RFBConnectionPhase) {
        print("[phase] \(phase)")
        if case .disconnected(let reason) = phase {
            failed = reason
            if !finished { finished = true; done.signal() }
        }
    }

    func rfbClient(_ client: RFBClient, didInitializeWithName name: String, width: Int, height: Int, serverFormat: PixelFormat) {
        print("[init] server \"\(name)\" RFB \(client.serverVersion) \(width)x\(height) security=\(client.negotiatedSecurity)")
        print("[init] server pixel format: \(serverFormat)")
    }

    func rfbClientDidUpdateFramebuffer(_ client: RFBClient) {
        updates += 1
        let s = client.statistics
        print(String(format: "[update %d] rects=%llu bytes=%llu latency=%.1fms decode=%.2fms encodings=%@",
                     updates, s.rectangles, s.bytesReceived, s.updateLatency * 1000, s.decodeTime * 1000,
                     s.rectsByEncoding.map { "\($0.key):\($0.value)" }.sorted().joined(separator: ",")))
        if updates >= target && !finished { finished = true; done.signal() }
    }

    func rfbClient(_ client: RFBClient, didUpdateCursor cursor: CursorImage?) {
        cursorSeen = true
        if let c = cursor { print("[cursor] \(c.width)x\(c.height) hotspot \(c.hotspotX),\(c.hotspotY)") }
    }

    func rfbClient(_ client: RFBClient, didReceiveClipboard text: String) {
        clipboard = text
        print("[clipboard] \(text.prefix(80))")
    }
}

func writePPM(_ fb: Framebuffer, path: String) throws {
    fb.lock(); defer { fb.unlock() }
    var data = Data("P6\n\(fb.width) \(fb.height)\n255\n".utf8)
    data.reserveCapacity(fb.width * fb.height * 3 + 32)
    for i in 0..<(fb.width * fb.height) {
        let p = fb.pixels[i]
        data.append(UInt8((p >> 16) & 0xFF)); data.append(UInt8((p >> 8) & 0xFF)); data.append(UInt8(p & 0xFF))
    }
    try data.write(to: URL(fileURLWithPath: path))
}

var args = Array(CommandLine.arguments.dropFirst())
guard !args.isEmpty else {
    print("usage: rfbprobe <host> [port] [--user U] [--password P] [--quality full|medium|low] [--updates N] [--out f.ppm] [--type text] [--click x,y] [--clipboard text] [--encodings list]")
    exit(2)
}
let host = args.removeFirst()
var config = RFBConfiguration(host: host)
if let first = args.first, let p = UInt16(first) { config.port = p; args.removeFirst() }
let probe = Probe()
var out: String?
var typeText: String?
var click: (Int, Int)?
var clip: String?
while !args.isEmpty {
    let a = args.removeFirst()
    let v = args.isEmpty ? "" : args.removeFirst()
    switch a {
    case "--user": config.username = v
    case "--password": config.password = v
    case "--quality": config.quality = v == "low" ? .low : (v == "medium" ? .medium : .full)
    case "--updates": probe.target = Int(v) ?? 3
    case "--out": out = v
    case "--type": typeText = v
    case "--clipboard": clip = v
    case "--click":
        let parts = v.split(separator: ",").compactMap { Int($0) }
        if parts.count == 2 { click = (parts[0], parts[1]) }
    case "--encodings":
        let map: [String: RFBEncoding] = ["zrle": .zrle, "hextile": .hextile, "raw": .raw, "copyrect": .copyRect]
        config.encodings = v.split(separator: ",").compactMap { map[String($0)] } + [.cursor, .desktopSize, .lastRect]
    default: print("unknown option \(a)"); exit(2)
    }
}

let client = RFBClient(configuration: config)
client.delegate = probe
client.connect()
if probe.done.wait(timeout: .now() + 30) == .timedOut {
    print("[result] TIMEOUT after 30s, updates=\(probe.updates)")
    exit(1)
}
if let f = probe.failed, probe.updates == 0 {
    print("[result] FAILED: \(f)")
    exit(1)
}

if let c = clip { client.sendClipboard(c); print("[input] clipboard sent (\(c.count) chars)") }
if let (x, y) = click {
    client.sendPointer(x: x, y: y, buttons: 0)
    client.sendPointer(x: x, y: y, buttons: 1)
    client.sendPointer(x: x, y: y, buttons: 0)
    print("[input] click at \(x),\(y)")
}
if let t = typeText {
    client.type(t)
    print("[input] typed \(t.count) chars")
}
if click != nil || typeText != nil || clip != nil {
    // Let the server render the result of our input, then capture further updates.
    let before = probe.updates
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
    print("[input] updates after input: \(probe.updates - before)")
}

if let o = out {
    try writePPM(client.framebuffer, path: o)
    print("[result] wrote \(client.framebuffer.width)x\(client.framebuffer.height) framebuffer to \(o)")
}
let s = client.statistics
print("[result] OK updates=\(probe.updates) rects=\(s.rectangles) rx=\(s.bytesReceived) tx=\(s.bytesSent) cursor=\(probe.cursorSeen) peer=\(client.remoteAddress)")
client.disconnect()
Thread.sleep(forTimeInterval: 0.3)
exit(0)
