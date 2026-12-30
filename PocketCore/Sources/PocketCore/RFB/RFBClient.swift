import Foundation

public enum RFBEncoding: Int32 {
    case raw = 0
    case copyRect = 1
    case hextile = 5
    case zrle = 16
    case cursor = -239
    case desktopSize = -223
    case lastRect = -224
}

public enum RFBError: Error, CustomStringConvertible, Equatable {
    case notRFBServer(String)
    case unsupportedVersion(String)
    case serverRefused(String)
    case noSupportedSecurity([UInt8])
    case authenticationFailed(String)
    case credentialsRequired(SecurityType)
    case protocolViolation(String)

    public var description: String {
        switch self {
        case .notRFBServer(let s): return "The remote service is not a VNC/Screen Sharing server (got \"\(s)\")."
        case .unsupportedVersion(let v): return "Unsupported RFB protocol version \(v)."
        case .serverRefused(let r): return "The server refused the connection: \(r)"
        case .noSupportedSecurity(let t):
            return "No supported authentication method. Server offered: \(t.map(String.init).joined(separator: ", ")). "
                + "On the Mac, enable Screen Sharing (macOS account login) or \"VNC viewers may control screen with password\"."
        case .authenticationFailed(let r): return "Authentication failed: \(r)"
        case .credentialsRequired(let t): return "\(t) requires credentials."
        case .protocolViolation(let s): return "Protocol error: \(s)"
        }
    }
}

public enum ColorQuality: String, CaseIterable, Codable, Identifiable {
    case full = "Millions of colors (32-bit)"
    case medium = "Thousands of colors (16-bit)"
    case low = "256 colors (8-bit)"
    public var id: String { rawValue }
    public var pixelFormat: PixelFormat {
        switch self {
        case .full: return .bgra32
        case .medium: return .rgb565
        case .low: return .bgr233
        }
    }
}

public struct RFBConfiguration {
    public var host: String
    public var port: UInt16 = 5900
    public var username: String = ""
    public var password: String = ""
    public var shared: Bool = true
    public var quality: ColorQuality = .full
    public var encodings: [RFBEncoding] = [.zrle, .hextile, .copyRect, .raw, .cursor, .desktopSize, .lastRect]
    /// Upper bound on framebuffer update requests per second (frame pacing saves battery and bandwidth).
    public var maxUpdatesPerSecond: Double = 60
    public var connectTimeout: TimeInterval = 10

    public init(host: String, port: UInt16 = 5900) { self.host = host; self.port = port }
}

public enum RFBConnectionPhase: Equatable, CustomStringConvertible {
    case idle
    case connecting(String)
    case negotiatingProtocol
    case authenticating(String)
    case initializing
    case running
    case disconnected(String?)

    public var description: String {
        switch self {
        case .idle: return "Idle"
        case .connecting(let h): return "Opening TCP connection to \(h)…"
        case .negotiatingProtocol: return "Negotiating RFB protocol…"
        case .authenticating(let m): return "Authenticating (\(m))…"
        case .initializing: return "Receiving display configuration…"
        case .running: return "Connected"
        case .disconnected(let r): return r.map { "Disconnected: \($0)" } ?? "Disconnected"
        }
    }
}

public protocol RFBClientDelegate: AnyObject {
    func rfbClient(_ client: RFBClient, phaseChanged phase: RFBConnectionPhase)
    func rfbClient(_ client: RFBClient, didInitializeWithName name: String, width: Int, height: Int, serverFormat: PixelFormat)
    func rfbClient(_ client: RFBClient, didResize width: Int, height: Int)
    /// Called on the network thread after a complete FramebufferUpdate has been applied.
    func rfbClientDidUpdateFramebuffer(_ client: RFBClient)
    func rfbClient(_ client: RFBClient, didUpdateCursor cursor: CursorImage?)
    func rfbClient(_ client: RFBClient, didReceiveClipboard text: String)
    func rfbClientDidRingBell(_ client: RFBClient)
}

public extension RFBClientDelegate {
    func rfbClient(_ client: RFBClient, didInitializeWithName name: String, width: Int, height: Int, serverFormat: PixelFormat) {}
    func rfbClient(_ client: RFBClient, didResize width: Int, height: Int) {}
    func rfbClient(_ client: RFBClient, didUpdateCursor cursor: CursorImage?) {}
    func rfbClient(_ client: RFBClient, didReceiveClipboard text: String) {}
    func rfbClientDidRingBell(_ client: RFBClient) {}
}

/// Live protocol statistics for the performance monitor.
public struct RFBStatistics {
    public var bytesReceived: UInt64 = 0
    public var bytesSent: UInt64 = 0
    public var framebufferUpdates: UInt64 = 0
    public var rectangles: UInt64 = 0
    public var rectsByEncoding: [Int32: UInt64] = [:]
    /// Time between sending an update request and the server's reply starting, in seconds (EWMA).
    public var updateLatency: Double = 0
    /// Time spent decoding the last update, in seconds (EWMA).
    public var decodeTime: Double = 0
}

/// A complete RFB (VNC) client: RFB 3.3 / 3.7 / 3.8 and Apple's 3.889 variant used by macOS Screen Sharing.
public final class RFBClient {
    public let configuration: RFBConfiguration
    static let debug = ProcessInfo.processInfo.environment["POCKET_RFB_DEBUG"] != nil
    public weak var delegate: RFBClientDelegate?
    public private(set) var phase: RFBConnectionPhase = .idle
    public private(set) var framebuffer = Framebuffer(width: 1, height: 1)
    public private(set) var serverName = ""
    public private(set) var serverVersion = ""
    public private(set) var negotiatedSecurity: SecurityType = .invalid
    public private(set) var pixelFormat: PixelFormat = .bgra32
    public private(set) var serverPixelFormat: PixelFormat = .bgra32

    private let transport = TCPTransport()
    private lazy var decoders = RectDecoders(transport: transport)
    private var thread: Thread?
    private let stateLock = NSLock()
    private var stopping = false
    private var pendingPixelFormat: PixelFormat?
    private var requestSentAt: TimeInterval = 0
    private var _stats = RFBStatistics()
    private var buttonMask: UInt8 = 0
    private var fullRefreshRequested = false

    private var _maxUpdatesPerSecond: Double = 60

    public init(configuration: RFBConfiguration) {
        self.configuration = configuration
        pixelFormat = configuration.quality.pixelFormat
        _maxUpdatesPerSecond = configuration.maxUpdatesPerSecond
    }

    /// Frame-pacing limit; can be changed at runtime (e.g. on thermal pressure or Low Power Mode).
    public var maxUpdatesPerSecond: Double {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _maxUpdatesPerSecond }
        set { stateLock.lock(); _maxUpdatesPerSecond = max(1, newValue); stateLock.unlock() }
    }

    public var statistics: RFBStatistics {
        stateLock.lock(); defer { stateLock.unlock() }
        var s = _stats
        s.bytesReceived = transport.bytesReceived
        s.bytesSent = transport.bytesSent
        return s
    }

    public var remoteAddress: String { transport.remoteAddress }

    // MARK: Lifecycle

    public func connect() {
        precondition(thread == nil, "connect() may only be called once per client")
        let t = Thread { [weak self] in self?.run() }
        t.name = "RFBClient.network"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
    }

    public func disconnect() {
        stateLock.lock(); stopping = true; stateLock.unlock()
        transport.shutdownForDisconnect()
    }

    private var isStopping: Bool { stateLock.lock(); defer { stateLock.unlock() }; return stopping }

    private func setPhase(_ p: RFBConnectionPhase) {
        phase = p
        delegate?.rfbClient(self, phaseChanged: p)
    }

    private func run() {
        do {
            setPhase(.connecting("\(configuration.host):\(configuration.port)"))
            try transport.connect(host: configuration.host, port: configuration.port, timeout: configuration.connectTimeout)
            setPhase(.negotiatingProtocol)
            let minor = try negotiateVersion()
            try negotiateSecurity(minor: minor)
            setPhase(.initializing)
            try initialize()
            setPhase(.running)
            try messageLoop()
        } catch {
            transport.close()
            if isStopping {
                setPhase(.disconnected(nil))
            } else {
                setPhase(.disconnected("\(error)"))
            }
            return
        }
        transport.close()
        setPhase(.disconnected(nil))
    }

    // MARK: Handshake

    /// Returns the minor version we will speak (3, 7 or 8).
    private func negotiateVersion() throws -> Int {
        let v = try transport.readBytes(12)
        let s = String(decoding: v, as: UTF8.self)
        guard s.hasPrefix("RFB "), v[11] == 0x0A else { throw RFBError.notRFBServer(s.trimmingCharacters(in: .controlCharacters)) }
        serverVersion = String(s.dropFirst(4).dropLast())
        let parts = serverVersion.split(separator: ".")
        guard parts.count == 2, let major = Int(parts[0]), let minorRaw = Int(parts[1]) else {
            throw RFBError.unsupportedVersion(serverVersion)
        }
        guard major >= 3 else { throw RFBError.unsupportedVersion(serverVersion) }
        // Apple's macOS Screen Sharing advertises 3.889; it speaks 3.8 semantics when the client answers 3.8.
        let minor: Int
        if major > 3 || minorRaw >= 8 { minor = 8 } else if minorRaw == 7 { minor = 7 } else { minor = 3 }
        try transport.send(Array(String(format: "RFB 003.%03d\n", minor).utf8))
        return minor
    }

    private func readReason() throws -> String {
        let len = Int(try transport.readU32())
        guard len < 1 << 20 else { throw RFBError.protocolViolation("reason string too long") }
        return String(decoding: try transport.readBytes(len), as: UTF8.self)
    }

    private func chooseSecurity(_ offered: [UInt8]) throws -> SecurityType {
        let hasUser = !configuration.username.isEmpty
        if hasUser && offered.contains(SecurityType.appleRemoteDesktop.rawValue) { return .appleRemoteDesktop }
        if offered.contains(SecurityType.vncAuth.rawValue) && !configuration.password.isEmpty { return .vncAuth }
        if offered.contains(SecurityType.none.rawValue) { return .none }
        if offered.contains(SecurityType.appleRemoteDesktop.rawValue) { throw RFBError.credentialsRequired(.appleRemoteDesktop) }
        if offered.contains(SecurityType.vncAuth.rawValue) { throw RFBError.credentialsRequired(.vncAuth) }
        throw RFBError.noSupportedSecurity(offered)
    }

    private func negotiateSecurity(minor: Int) throws {
        var type: SecurityType
        if minor == 3 {
            let t = try transport.readU32()
            if t == 0 { throw RFBError.serverRefused(try readReason()) }
            guard t <= 255, let st = SecurityType(rawValue: UInt8(t)) else { throw RFBError.noSupportedSecurity([UInt8(truncatingIfNeeded: t)]) }
            if st == .vncAuth && configuration.password.isEmpty { throw RFBError.credentialsRequired(.vncAuth) }
            type = st
        } else {
            let count = Int(try transport.readU8())
            if count == 0 { throw RFBError.serverRefused(try readReason()) }
            let offered = try transport.readBytes(count)
            type = try chooseSecurity(offered)
            try transport.send([type.rawValue])
        }
        negotiatedSecurity = type
        setPhase(.authenticating(type.description))

        switch type {
        case .none:
            break
        case .vncAuth:
            let challenge = try transport.readBytes(16)
            try transport.send(DES.vncResponse(challenge: challenge, password: configuration.password))
        case .appleRemoteDesktop:
            let generator = try transport.readBytes(2)
            let keyLength = Int(try transport.readU16())
            guard keyLength > 0, keyLength <= 1024 else { throw RFBError.protocolViolation("ARD key length \(keyLength)") }
            let prime = try transport.readBytes(keyLength)
            let serverKey = try transport.readBytes(keyLength)
            let response = ARDAuth.response(generator: generator, prime: prime, serverPublicKey: serverKey,
                                            username: configuration.username, password: configuration.password)
            try transport.send(response)
        case .invalid:
            throw RFBError.noSupportedSecurity([0])
        }

        // SecurityResult: always present in 3.8; in 3.3/3.7 absent for "None".
        if type != .none || minor >= 8 {
            let result = try transport.readU32()
            if result != 0 {
                let reason = minor >= 8 ? (try? readReason()) ?? "" : ""
                throw RFBError.authenticationFailed(reason.isEmpty ? "wrong username or password" : reason)
            }
        }
    }

    private func initialize() throws {
        try transport.send([configuration.shared ? 1 : 0])
        let w = Int(try transport.readU16())
        let h = Int(try transport.readU16())
        serverPixelFormat = PixelFormat.decode(try transport.readBytes(16))
        let nameLen = Int(try transport.readU32())
        guard nameLen < 1 << 16 else { throw RFBError.protocolViolation("desktop name too long") }
        serverName = String(decoding: try transport.readBytes(nameLen), as: UTF8.self)

        framebuffer.lock()
        framebuffer.resize(width: w, height: h)
        framebuffer.unlock()
        delegate?.rfbClient(self, didInitializeWithName: serverName, width: w, height: h, serverFormat: serverPixelFormat)

        try sendSetPixelFormat(pixelFormat)
        try sendSetEncodings(configuration.encodings)
        try requestUpdate(incremental: false)
    }

    // MARK: Client -> server messages

    private func sendSetPixelFormat(_ pf: PixelFormat) throws {
        try transport.send([0, 0, 0, 0] + pf.encoded())
    }

    private func sendSetEncodings(_ encs: [RFBEncoding]) throws {
        var msg: [UInt8] = [2, 0, UInt8(encs.count >> 8), UInt8(encs.count & 0xFF)]
        for e in encs {
            let v = UInt32(bitPattern: e.rawValue)
            msg += [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
        }
        try transport.send(msg)
    }

    private func requestUpdate(incremental: Bool) throws {
        let w = framebuffer.width, h = framebuffer.height
        stateLock.lock(); requestSentAt = Date.timeIntervalSinceReferenceDate; stateLock.unlock()
        try transport.send([3, incremental ? 1 : 0, 0, 0, 0, 0,
                            UInt8(w >> 8), UInt8(w & 0xFF), UInt8(h >> 8), UInt8(h & 0xFF)])
    }

    /// Pointer event. `x`/`y` are framebuffer coordinates; `buttons` is the RFB button mask
    /// (bit0 left, bit1 middle, bit2 right, bit3/4 wheel up/down, bit5/6 wheel left/right).
    public func sendPointer(x: Int, y: Int, buttons: UInt8) {
        let cx = UInt16(clamping: max(0, min(x, framebuffer.width - 1)))
        let cy = UInt16(clamping: max(0, min(y, framebuffer.height - 1)))
        stateLock.lock(); buttonMask = buttons; stateLock.unlock()
        try? transport.send([5, buttons, UInt8(cx >> 8), UInt8(cx & 0xFF), UInt8(cy >> 8), UInt8(cy & 0xFF)])
    }

    public var currentButtonMask: UInt8 { stateLock.lock(); defer { stateLock.unlock() }; return buttonMask }

    /// Scroll by `steps` wheel clicks (positive = down/right).
    public func sendScroll(x: Int, y: Int, verticalSteps: Int, horizontalSteps: Int = 0) {
        let base = currentButtonMask & 0x07
        func click(_ bit: UInt8, _ n: Int) {
            for _ in 0..<n {
                sendPointer(x: x, y: y, buttons: base | bit)
                sendPointer(x: x, y: y, buttons: base)
            }
        }
        if verticalSteps < 0 { click(1 << 3, -verticalSteps) } else if verticalSteps > 0 { click(1 << 4, verticalSteps) }
        if horizontalSteps < 0 { click(1 << 5, -horizontalSteps) } else if horizontalSteps > 0 { click(1 << 6, horizontalSteps) }
    }

    /// X11 keysym key event.
    public func sendKey(_ keysym: UInt32, down: Bool) {
        try? transport.send([4, down ? 1 : 0, 0, 0,
                             UInt8(keysym >> 24), UInt8((keysym >> 16) & 0xFF), UInt8((keysym >> 8) & 0xFF), UInt8(keysym & 0xFF)])
    }

    /// Sends a press+release for each keysym (modifiers pressed in order, released in reverse).
    public func sendKeyCombo(_ keysyms: [UInt32]) {
        for k in keysyms { sendKey(k, down: true) }
        for k in keysyms.reversed() { sendKey(k, down: false) }
    }

    /// Types a string via keysyms (Latin-1 and Unicode keysyms 0x01000000+codepoint).
    public func type(_ text: String) {
        for scalar in text.unicodeScalars {
            let ks = KeySym.forScalar(scalar)
            sendKey(ks, down: true)
            sendKey(ks, down: false)
        }
    }

    /// ClientCutText (Latin-1 per the RFB spec; unrepresentable characters become "?").
    public func sendClipboard(_ text: String) {
        let latin1 = text.unicodeScalars.map { $0.value <= 0xFF ? UInt8($0.value) : UInt8(ascii: "?") }
        let n = UInt32(latin1.count)
        try? transport.send([6, 0, 0, 0, UInt8(n >> 24), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)] + latin1)
    }

    /// Changes color depth at runtime (applied before the next update request).
    public func setQuality(_ q: ColorQuality) {
        stateLock.lock(); pendingPixelFormat = q.pixelFormat; stateLock.unlock()
    }

    /// Requests a full (non-incremental) refresh on the next cycle.
    public func requestFullRefresh() {
        stateLock.lock(); fullRefreshRequested = true; stateLock.unlock()
    }

    // MARK: Server -> client messages

    private func messageLoop() throws {
        while !isStopping {
            let type = try transport.readU8()
            if RFBClient.debug { print("[rfb] server message \(type)") }
            switch type {
            case 0: try handleFramebufferUpdate()
            case 1: // SetColourMapEntries (we always request true colour, so just consume)
                try transport.skip(1)
                _ = try transport.readU16()
                let count = Int(try transport.readU16())
                try transport.skip(count * 6)
            case 2:
                delegate?.rfbClientDidRingBell(self)
            case 3:
                try transport.skip(3)
                let len = Int(try transport.readU32())
                guard len < 16 << 20 else { throw RFBError.protocolViolation("clipboard too large") }
                let bytes = try transport.readBytes(len)
                let text = String(bytes.map { Character(Unicode.Scalar($0)) })
                delegate?.rfbClient(self, didReceiveClipboard: text)
            default:
                throw RFBError.protocolViolation("unknown server message type \(type)")
            }
        }
    }

    private func handleFramebufferUpdate() throws {
        let start = Date.timeIntervalSinceReferenceDate
        stateLock.lock()
        let latency = start - requestSentAt
        _stats.updateLatency = _stats.updateLatency == 0 ? latency : _stats.updateLatency * 0.8 + latency * 0.2
        stateLock.unlock()

        try transport.skip(1)
        let count = Int(try transport.readU16())
        var i = 0
        rectLoop: while i < count || count == 0xFFFF {
            let r = RFBRect(x: Int(try transport.readU16()), y: Int(try transport.readU16()),
                            width: Int(try transport.readU16()), height: Int(try transport.readU16()))
            let enc = try transport.readS32()
            if RFBClient.debug { print("[rfb] rect \(i)/\(count) \(r) enc=\(enc)") }
            stateLock.lock(); _stats.rectangles += 1; _stats.rectsByEncoding[enc, default: 0] += 1; stateLock.unlock()
            switch RFBEncoding(rawValue: enc) {
            case .raw: try decoders.raw(r, pf: pixelFormat, fb: framebuffer)
            case .copyRect: try decoders.copyRect(r, fb: framebuffer)
            case .hextile: try decoders.hextile(r, pf: pixelFormat, fb: framebuffer)
            case .zrle: try decoders.zrleRect(r, pf: pixelFormat, fb: framebuffer)
            case .cursor:
                let c = try decoders.cursor(r, pf: pixelFormat)
                delegate?.rfbClient(self, didUpdateCursor: c)
            case .desktopSize:
                framebuffer.lock(); framebuffer.resize(width: r.width, height: r.height); framebuffer.unlock()
                delegate?.rfbClient(self, didResize: r.width, height: r.height)
            case .lastRect:
                break rectLoop
            case .none:
                throw RFBDecodeError.unsupportedEncoding(enc)
            }
            i += 1
        }

        let end = Date.timeIntervalSinceReferenceDate
        stateLock.lock()
        _stats.framebufferUpdates += 1
        _stats.decodeTime = _stats.decodeTime == 0 ? (end - start) : _stats.decodeTime * 0.8 + (end - start) * 0.2
        let newPF = pendingPixelFormat
        pendingPixelFormat = nil
        let full = fullRefreshRequested
        fullRefreshRequested = false
        stateLock.unlock()

        delegate?.rfbClientDidUpdateFramebuffer(self)

        // Frame pacing: don't ask for the next update sooner than 1/maxUpdatesPerSecond after the last request.
        let minInterval = 1.0 / max(1, maxUpdatesPerSecond)
        stateLock.lock(); let sentAt = requestSentAt; stateLock.unlock()
        let wait = sentAt + minInterval - Date.timeIntervalSinceReferenceDate
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }

        if let pf = newPF, pf != pixelFormat {
            try sendSetPixelFormat(pf)
            pixelFormat = pf
            try requestUpdate(incremental: false)
        } else {
            try requestUpdate(incremental: !full)
        }
    }
}
