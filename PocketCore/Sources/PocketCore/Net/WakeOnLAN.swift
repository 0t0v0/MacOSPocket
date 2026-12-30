import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Wake-on-LAN "magic packet" sender, used to power up a sleeping Mac before connecting.
/// Note: on iOS, sending to broadcast addresses requires the
/// `com.apple.developer.networking.multicast` entitlement (granted by Apple on request).
public enum WakeOnLAN {
    public enum WOLError: Error, CustomStringConvertible {
        case invalidMAC(String)
        case socket(String)
        public var description: String {
            switch self {
            case .invalidMAC(let m): return "Invalid MAC address \"\(m)\" (expected aa:bb:cc:dd:ee:ff)"
            case .socket(let s): return "Wake-on-LAN send failed: \(s)"
            }
        }
    }

    public static func parseMAC(_ s: String) throws -> [UInt8] {
        let hex = s.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: ".", with: "")
        guard hex.count == 12 else { throw WOLError.invalidMAC(s) }
        var out: [UInt8] = []
        var idx = hex.startIndex
        for _ in 0..<6 {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else { throw WOLError.invalidMAC(s) }
            out.append(b)
            idx = next
        }
        return out
    }

    public static func magicPacket(mac: [UInt8]) -> [UInt8] {
        precondition(mac.count == 6)
        var p = [UInt8](repeating: 0xFF, count: 6)
        for _ in 0..<16 { p += mac }
        return p
    }

    /// Sends the magic packet to `address` (default: limited broadcast) on UDP port 9.
    public static func send(mac: String, address: String = "255.255.255.255", port: UInt16 = 9) throws {
        let packet = magicPacket(mac: try parseMAC(mac))
        #if canImport(Glibc)
        let s = socket(AF_INET, Int32(SOCK_DGRAM.rawValue), 0)
        #else
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        #endif
        guard s >= 0 else { throw WOLError.socket(String(cString: strerror(errno))) }
        defer { _ = close(s) }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_BROADCAST, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, address, &addr.sin_addr) == 1 else { throw WOLError.socket("bad address \(address)") }
        let n = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                sendto(s, packet, packet.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if n < 0 { throw WOLError.socket(String(cString: strerror(errno))) }
    }
}
