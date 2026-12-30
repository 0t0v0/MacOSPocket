// RFB authentication schemes.

public enum ARDAuth {
    /// Builds the client response for Apple Remote Desktop authentication (RFB security type 30).
    ///
    /// Server sends: generator(u16) keyLength(u16) prime[keyLength] serverPublicKey[keyLength].
    /// Client replies: AES-128-ECB(MD5(sharedSecret), credentials[128]) ++ clientPublicKey[keyLength],
    /// where credentials = username (NUL-terminated, 64 bytes) ++ password (NUL-terminated, 64 bytes).
    public static func response(generator: [UInt8], prime: [UInt8], serverPublicKey: [UInt8],
                                username: String, password: String,
                                privateKey: [UInt8]? = nil,
                                padding: (() -> UInt8)? = nil) -> [UInt8] {
        let keyLength = prime.count
        let p = BigUInt(bytes: prime)
        let g = BigUInt(bytes: generator)
        var rng = SystemRandomNumberGenerator()
        let priv = privateKey ?? (0..<keyLength).map { _ in UInt8.random(in: 0...255, using: &rng) }
        let x = BigUInt(bytes: priv)
        let clientPublic = BigUInt.modPow(g, x, p).bytes(length: keyLength)
        let shared = BigUInt.modPow(BigUInt(bytes: serverPublicKey), x, p).bytes(length: keyLength)
        let aesKey = MD5.digest(shared)

        let pad = padding ?? { UInt8.random(in: 0...255) }
        var creds = (0..<128).map { _ in pad() }
        let u = Array(username.utf8.prefix(63))
        let pw = Array(password.utf8.prefix(63))
        for (i, b) in u.enumerated() { creds[i] = b }
        creds[u.count] = 0
        for (i, b) in pw.enumerated() { creds[64 + i] = b }
        creds[64 + pw.count] = 0

        let cipher = AES128(key: aesKey).encryptECB(creds)
        return cipher + clientPublic
    }
}

public enum SecurityType: UInt8, CustomStringConvertible {
    case invalid = 0
    case none = 1
    case vncAuth = 2
    case appleRemoteDesktop = 30

    public var description: String {
        switch self {
        case .invalid: return "Invalid"
        case .none: return "None"
        case .vncAuth: return "VNC Password"
        case .appleRemoteDesktop: return "Apple Remote Desktop (macOS account)"
        }
    }
}
