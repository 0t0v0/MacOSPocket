// Minimal unsigned big integer with modular exponentiation (Montgomery/CIOS), sufficient for the
// Diffie-Hellman exchange in Apple Remote Desktop authentication. Requires an odd modulus.

public struct BigUInt: Equatable {
    /// Little-endian 32-bit limbs, no trailing zero limbs (except value zero = []).
    public private(set) var limbs: [UInt32]

    public init(limbs: [UInt32]) {
        self.limbs = limbs
        normalize()
    }

    public init(_ v: UInt64) {
        self.init(limbs: [UInt32(truncatingIfNeeded: v), UInt32(truncatingIfNeeded: v >> 32)])
    }

    /// Big-endian bytes.
    public init(bytes: [UInt8]) {
        var l: [UInt32] = []
        var i = bytes.count
        while i > 0 {
            var v: UInt32 = 0
            let start = max(0, i - 4)
            for b in bytes[start..<i] { v = (v << 8) | UInt32(b) }
            l.append(v)
            i = start
        }
        self.init(limbs: l)
    }

    private mutating func normalize() {
        while let last = limbs.last, last == 0 { limbs.removeLast() }
    }

    public var isZero: Bool { limbs.isEmpty }

    /// Big-endian bytes left-padded to `length`.
    public func bytes(length: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: length)
        for (i, limb) in limbs.enumerated() {
            for b in 0..<4 {
                let idx = length - 1 - (i * 4 + b)
                if idx >= 0 { out[idx] = UInt8((limb >> UInt32(8 * b)) & 0xFF) }
            }
        }
        return out
    }

    static func compare(_ a: [UInt32], _ b: [UInt32], n: Int) -> Int {
        var i = n - 1
        while i >= 0 {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x < y ? -1 : 1 }
            i -= 1
        }
        return 0
    }

    /// a -= b in place (requires a >= b), both length n.
    static func subInPlace(_ a: inout [UInt32], _ b: [UInt32], n: Int) {
        var borrow: UInt64 = 0
        for i in 0..<n {
            let bi = UInt64(i < b.count ? b[i] : 0)
            let ai = UInt64(a[i])
            let diff = ai &- bi &- borrow
            a[i] = UInt32(truncatingIfNeeded: diff)
            borrow = (ai < bi + borrow) ? 1 : 0
        }
    }

    /// x mod m using shift-and-subtract (only used for reducing inputs; not performance critical).
    static func slowMod(_ x: BigUInt, _ m: BigUInt) -> BigUInt {
        let n = m.limbs.count
        if compare(x.limbs, m.limbs, n: max(x.limbs.count, n)) < 0 { return x }
        var r = [UInt32](repeating: 0, count: n + 1)
        let totalBits = x.limbs.count * 32
        var bit = totalBits - 1
        while bit >= 0 {
            // r = r*2 + bit
            var carry: UInt32 = (x.limbs[bit / 32] >> UInt32(bit % 32)) & 1
            for i in 0..<(n + 1) {
                let v = r[i]
                r[i] = (v << 1) | carry
                carry = v >> 31
            }
            if compare(r, m.limbs, n: n + 1) >= 0 { subInPlace(&r, m.limbs, n: n + 1) }
            bit -= 1
        }
        return BigUInt(limbs: r)
    }

    /// (base ^ exponent) mod modulus. modulus must be odd.
    public static func modPow(_ base: BigUInt, _ exponent: BigUInt, _ modulus: BigUInt) -> BigUInt {
        precondition(!modulus.isZero && (modulus.limbs[0] & 1) == 1, "Montgomery requires an odd modulus")
        let m = modulus.limbs
        let n = m.count

        // n0inv = -m^-1 mod 2^32 (Newton iteration)
        var inv: UInt32 = 1
        for _ in 0..<5 { inv = inv &* (2 &- m[0] &* inv) }
        let n0inv = 0 &- inv

        func monMul(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
            var t = [UInt32](repeating: 0, count: n + 2)
            for i in 0..<n {
                var c: UInt64 = 0
                let bi = UInt64(b[i])
                for j in 0..<n {
                    let s = UInt64(t[j]) + UInt64(a[j]) * bi + c
                    t[j] = UInt32(truncatingIfNeeded: s)
                    c = s >> 32
                }
                var s = UInt64(t[n]) + c
                t[n] = UInt32(truncatingIfNeeded: s)
                t[n + 1] = UInt32(truncatingIfNeeded: s >> 32)

                let mm = UInt64(t[0] &* n0inv)
                s = UInt64(t[0]) + mm * UInt64(m[0])
                c = s >> 32
                for j in 1..<max(n, 1) where n > 1 {
                    s = UInt64(t[j]) + mm * UInt64(m[j]) + c
                    t[j - 1] = UInt32(truncatingIfNeeded: s)
                    c = s >> 32
                }
                s = UInt64(t[n]) + c
                t[n - 1] = UInt32(truncatingIfNeeded: s)
                t[n] = t[n + 1] &+ UInt32(truncatingIfNeeded: s >> 32)
                t[n + 1] = 0
            }
            var r = Array(t[0...n])
            if compare(r, m, n: n + 1) >= 0 { subInPlace(&r, m, n: n + 1) }
            return Array(r[0..<n])
        }

        // R^2 mod m by doubling 1, 2*n*32 times.
        var r2 = [UInt32](repeating: 0, count: n + 1)
        r2[0] = 1
        for _ in 0..<(2 * n * 32) {
            var carry: UInt32 = 0
            for i in 0..<(n + 1) {
                let v = r2[i]
                r2[i] = (v << 1) | carry
                carry = v >> 31
            }
            if compare(r2, m, n: n + 1) >= 0 { subInPlace(&r2, m, n: n + 1) }
        }
        let rr = Array(r2[0..<n])

        func pad(_ x: [UInt32]) -> [UInt32] { x + [UInt32](repeating: 0, count: max(0, n - x.count)) }

        let b = pad(slowMod(base, modulus).limbs)
        let one = pad([1])
        var acc = monMul(one, rr)       // 1 in Montgomery form
        let bm = monMul(b, rr)          // base in Montgomery form

        let e = exponent.limbs
        var i = e.count * 32 - 1
        while i >= 0 {
            acc = monMul(acc, acc)
            if (e[i / 32] >> UInt32(i % 32)) & 1 == 1 { acc = monMul(acc, bm) }
            i -= 1
        }
        return BigUInt(limbs: monMul(acc, one))
    }
}
