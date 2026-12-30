import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum TransportError: Error, CustomStringConvertible {
    case resolve(String)
    case connect(String)
    case timeout
    case closed
    case io(String)

    public var description: String {
        switch self {
        case .resolve(let s): return "Could not resolve host: \(s)"
        case .connect(let s): return "Connection failed: \(s)"
        case .timeout: return "Connection timed out"
        case .closed: return "Connection closed by remote host"
        case .io(let s): return "Network I/O error: \(s)"
        }
    }
}

/// Blocking TCP transport built on BSD sockets (works identically on iOS, macOS and Linux).
/// Reads happen on the client's dedicated network thread; writes are serialized with a lock.
public final class TCPTransport {
    private var fd: Int32 = -1
    private let writeLock = NSLock()
    private var buffer = [UInt8](repeating: 0, count: 256 * 1024)
    private var bufStart = 0
    private var bufEnd = 0
    public private(set) var bytesReceived: UInt64 = 0
    public private(set) var bytesSent: UInt64 = 0
    public private(set) var remoteAddress: String = ""

    public init() {}

    public func connect(host: String, port: UInt16, timeout: TimeInterval) throws {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        #if canImport(Glibc)
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #else
        hints.ai_socktype = SOCK_STREAM
        #endif
        var res: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, String(port), &hints, &res)
        guard rc == 0, let first = res else {
            throw TransportError.resolve("\(host) (\(String(cString: gai_strerror(rc))))")
        }
        defer { freeaddrinfo(first) }

        var lastError = "no addresses"
        var ai: UnsafeMutablePointer<addrinfo>? = first
        while let a = ai {
            let s = socket(a.pointee.ai_family, a.pointee.ai_socktype, a.pointee.ai_protocol)
            if s < 0 { lastError = String(cString: strerror(errno)); ai = a.pointee.ai_next; continue }
            do {
                try connectWithTimeout(s, a.pointee.ai_addr, a.pointee.ai_addrlen, timeout)
                fd = s
                remoteAddress = Self.describe(a.pointee.ai_addr)
                configureSocket()
                return
            } catch TransportError.timeout {
                sysClose(s); lastError = "timed out"
            } catch TransportError.connect(let m) {
                sysClose(s); lastError = m
            } catch {
                sysClose(s); lastError = "\(error)"
            }
            ai = a.pointee.ai_next
        }
        if lastError == "timed out" { throw TransportError.timeout }
        throw TransportError.connect(lastError)
    }

    private func connectWithTimeout(_ s: Int32, _ addr: UnsafeMutablePointer<sockaddr>?, _ len: socklen_t, _ timeout: TimeInterval) throws {
        let flags = fcntl(s, F_GETFL, 0)
        _ = fcntl(s, F_SETFL, flags | O_NONBLOCK)
        let r = Glibc_or_Darwin_connect(s, addr, len)
        if r != 0 && errno != EINPROGRESS {
            throw TransportError.connect(String(cString: strerror(errno)))
        }
        if r != 0 {
            var pfd = pollfd(fd: s, events: Int16(POLLOUT), revents: 0)
            let pr = poll(&pfd, 1, Int32(timeout * 1000))
            if pr == 0 { throw TransportError.timeout }
            if pr < 0 { throw TransportError.connect(String(cString: strerror(errno))) }
            var err: Int32 = 0
            var errLen = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &errLen)
            if err != 0 { throw TransportError.connect(String(cString: strerror(err))) }
        }
        _ = fcntl(s, F_SETFL, flags & ~O_NONBLOCK)
    }

    private func configureSocket() {
        var one: Int32 = 1
        setsockopt(fd, Int32(IPPROTO_TCP), TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
        #if canImport(Darwin)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        var rcvbuf: Int32 = 2 * 1024 * 1024
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvbuf, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func describe(_ addr: UnsafeMutablePointer<sockaddr>?) -> String {
        guard let addr else { return "" }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let len: socklen_t = addr.pointee.sa_family == sa_family_t(AF_INET6)
            ? socklen_t(MemoryLayout<sockaddr_in6>.size) : socklen_t(MemoryLayout<sockaddr_in>.size)
        if getnameinfo(addr, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
            return String(cString: host)
        }
        return ""
    }

    public func close() {
        if fd >= 0 {
            _ = shutdown(fd, Int32(SHUT_RDWR))
            #if canImport(Darwin)
            _ = Darwin.close(fd)
            #else
            _ = Glibc.close(fd)
            #endif
            fd = -1
        }
    }

    /// Unblocks a pending read from another thread without racing on the descriptor.
    public func shutdownForDisconnect() {
        if fd >= 0 { _ = shutdown(fd, Int32(SHUT_RDWR)) }
    }

    deinit { close() }

    // MARK: Writing

    public func send(_ bytes: [UInt8]) throws {
        writeLock.lock(); defer { writeLock.unlock() }
        guard fd >= 0 else { throw TransportError.closed }
        var off = 0
        while off < bytes.count {
            #if canImport(Darwin)
            let n = bytes.withUnsafeBytes { Darwin.send(fd, $0.baseAddress! + off, bytes.count - off, 0) }
            #else
            let n = bytes.withUnsafeBytes { Glibc.send(fd, $0.baseAddress! + off, bytes.count - off, Int32(MSG_NOSIGNAL)) }
            #endif
            if n < 0 {
                if errno == EINTR { continue }
                throw TransportError.io(String(cString: strerror(errno)))
            }
            off += n
        }
        bytesSent += UInt64(bytes.count)
    }

    // MARK: Buffered reading

    private func fill() throws {
        if bufStart == bufEnd { bufStart = 0; bufEnd = 0 }
        if bufEnd == buffer.count {
            // compact
            let live = bufEnd - bufStart
            buffer.withUnsafeMutableBytes { p in
                _ = memmove(p.baseAddress!, p.baseAddress! + bufStart, live)
            }
            bufStart = 0; bufEnd = live
        }
        guard fd >= 0 else { throw TransportError.closed }
        let n = buffer.withUnsafeMutableBytes { p in
            recv(fd, p.baseAddress! + bufEnd, p.count - bufEnd, 0)
        }
        if n == 0 { throw TransportError.closed }
        if n < 0 {
            if errno == EINTR { return }
            throw TransportError.io(String(cString: strerror(errno)))
        }
        bufEnd += n
        bytesReceived += UInt64(n)
    }

    @inline(__always) private func ensure(_ n: Int) throws {
        precondition(n <= buffer.count)
        while bufEnd - bufStart < n { try fill() }
    }

    public func readU8() throws -> UInt8 {
        try ensure(1)
        defer { bufStart += 1 }
        return buffer[bufStart]
    }

    public func readU16() throws -> UInt16 {
        try ensure(2)
        defer { bufStart += 2 }
        return UInt16(buffer[bufStart]) << 8 | UInt16(buffer[bufStart + 1])
    }

    public func readU32() throws -> UInt32 {
        try ensure(4)
        defer { bufStart += 4 }
        return UInt32(buffer[bufStart]) << 24 | UInt32(buffer[bufStart + 1]) << 16
            | UInt32(buffer[bufStart + 2]) << 8 | UInt32(buffer[bufStart + 3])
    }

    public func readS32() throws -> Int32 { Int32(bitPattern: try readU32()) }

    public func skip(_ n: Int) throws {
        var left = n
        while left > 0 {
            if bufEnd == bufStart { try fill() }
            let take = min(left, bufEnd - bufStart)
            bufStart += take; left -= take
        }
    }

    /// Reads exactly `n` bytes into `dest`.
    public func read(into dest: UnsafeMutableRawPointer, count n: Int) throws {
        var off = 0
        while off < n {
            if bufEnd == bufStart { try fill() }
            let take = min(n - off, bufEnd - bufStart)
            buffer.withUnsafeBytes { p in
                _ = memcpy(dest + off, p.baseAddress! + bufStart, take)
            }
            bufStart += take; off += take
        }
    }

    public func readBytes(_ n: Int) throws -> [UInt8] {
        var out = [UInt8](repeating: 0, count: n)
        if n > 0 { try out.withUnsafeMutableBytes { try read(into: $0.baseAddress!, count: n) } }
        return out
    }
}

@inline(__always)
private func Glibc_or_Darwin_connect(_ s: Int32, _ addr: UnsafeMutablePointer<sockaddr>?, _ len: socklen_t) -> Int32 {
    #if canImport(Darwin)
    return Darwin.connect(s, addr, len)
    #else
    return Glibc.connect(s, addr, len)
    #endif
}

@inline(__always)
private func sysClose(_ s: Int32) {
    #if canImport(Darwin)
    _ = Darwin.close(s)
    #else
    _ = Glibc.close(s)
    #endif
}
