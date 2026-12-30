import Foundation

public struct PixelFormat: Equatable, CustomStringConvertible {
    public var bitsPerPixel: UInt8
    public var depth: UInt8
    public var bigEndian: Bool
    public var trueColor: Bool
    public var redMax: UInt16, greenMax: UInt16, blueMax: UInt16
    public var redShift: UInt8, greenShift: UInt8, blueShift: UInt8

    public init(bitsPerPixel: UInt8, depth: UInt8, bigEndian: Bool, trueColor: Bool,
                redMax: UInt16, greenMax: UInt16, blueMax: UInt16,
                redShift: UInt8, greenShift: UInt8, blueShift: UInt8) {
        self.bitsPerPixel = bitsPerPixel; self.depth = depth; self.bigEndian = bigEndian; self.trueColor = trueColor
        self.redMax = redMax; self.greenMax = greenMax; self.blueMax = blueMax
        self.redShift = redShift; self.greenShift = greenShift; self.blueShift = blueShift
    }

    /// 32-bit little-endian xRGB: memory layout B,G,R,X == Metal .bgra8Unorm. Zero-conversion path.
    public static let bgra32 = PixelFormat(bitsPerPixel: 32, depth: 24, bigEndian: false, trueColor: true,
                                           redMax: 255, greenMax: 255, blueMax: 255, redShift: 16, greenShift: 8, blueShift: 0)
    /// 16-bit RGB565 little-endian: half the bandwidth.
    public static let rgb565 = PixelFormat(bitsPerPixel: 16, depth: 16, bigEndian: false, trueColor: true,
                                           redMax: 31, greenMax: 63, blueMax: 31, redShift: 11, greenShift: 5, blueShift: 0)
    /// 8-bit BGR233: lowest bandwidth for slow cellular links.
    public static let bgr233 = PixelFormat(bitsPerPixel: 8, depth: 8, bigEndian: false, trueColor: true,
                                           redMax: 7, greenMax: 7, blueMax: 3, redShift: 0, greenShift: 3, blueShift: 6)

    public var bytesPerPixel: Int { Int(bitsPerPixel) / 8 }

    /// ZRLE "CPIXEL" size: 3 bytes when 32bpp true colour with depth <= 24 and all colour bits fit in 3 bytes.
    public var compactPixelSize: Int {
        if bitsPerPixel == 32 && trueColor && depth <= 24 {
            let fitsLow = (UInt32(redMax) << redShift | UInt32(greenMax) << greenShift | UInt32(blueMax) << blueShift) <= 0xFFFFFF
            if fitsLow { return 3 }
        }
        return bytesPerPixel
    }

    public func encoded() -> [UInt8] {
        [bitsPerPixel, depth, bigEndian ? 1 : 0, trueColor ? 1 : 0,
         UInt8(redMax >> 8), UInt8(redMax & 0xFF), UInt8(greenMax >> 8), UInt8(greenMax & 0xFF),
         UInt8(blueMax >> 8), UInt8(blueMax & 0xFF), redShift, greenShift, blueShift, 0, 0, 0]
    }

    public static func decode(_ b: [UInt8]) -> PixelFormat {
        PixelFormat(bitsPerPixel: b[0], depth: b[1], bigEndian: b[2] != 0, trueColor: b[3] != 0,
                    redMax: UInt16(b[4]) << 8 | UInt16(b[5]), greenMax: UInt16(b[6]) << 8 | UInt16(b[7]),
                    blueMax: UInt16(b[8]) << 8 | UInt16(b[9]), redShift: b[10], greenShift: b[11], blueShift: b[12])
    }

    public var description: String {
        "\(bitsPerPixel)bpp depth \(depth) \(bigEndian ? "BE" : "LE") rgb max(\(redMax),\(greenMax),\(blueMax)) shift(\(redShift),\(greenShift),\(blueShift))"
    }

    /// Converts a raw pixel value in this format to 0xFFRRGGBB (BGRA bytes in little-endian memory).
    @inline(__always)
    public func toBGRA(_ v: UInt32) -> UInt32 {
        if self == .bgra32 { return v | 0xFF00_0000 }
        let r = (v >> UInt32(redShift)) & UInt32(redMax)
        let g = (v >> UInt32(greenShift)) & UInt32(greenMax)
        let b = (v >> UInt32(blueShift)) & UInt32(blueMax)
        let r8 = redMax == 255 ? r : (r * 255 + UInt32(redMax) / 2) / UInt32(max(redMax, 1))
        let g8 = greenMax == 255 ? g : (g * 255 + UInt32(greenMax) / 2) / UInt32(max(greenMax, 1))
        let b8 = blueMax == 255 ? b : (b * 255 + UInt32(blueMax) / 2) / UInt32(max(blueMax, 1))
        return 0xFF00_0000 | r8 << 16 | g8 << 8 | b8
    }

    /// Reads one pixel of `size` bytes (bytesPerPixel or compactPixelSize) at `p`.
    @inline(__always)
    public func readPixel(_ p: UnsafePointer<UInt8>, size: Int) -> UInt32 {
        var v: UInt32 = 0
        switch size {
        case 1: v = UInt32(p[0])
        case 2: v = bigEndian ? (UInt32(p[0]) << 8 | UInt32(p[1])) : (UInt32(p[0]) | UInt32(p[1]) << 8)
        case 3:
            // CPIXEL: the three least-significant bytes of the pixel value
            v = bigEndian ? (UInt32(p[0]) << 16 | UInt32(p[1]) << 8 | UInt32(p[2]))
                          : (UInt32(p[0]) | UInt32(p[1]) << 8 | UInt32(p[2]) << 16)
        default:
            v = bigEndian ? (UInt32(p[0]) << 24 | UInt32(p[1]) << 16 | UInt32(p[2]) << 8 | UInt32(p[3]))
                          : (UInt32(p[0]) | UInt32(p[1]) << 8 | UInt32(p[2]) << 16 | UInt32(p[3]) << 24)
        }
        return toBGRA(v)
    }
}

public struct RFBRect: Equatable, CustomStringConvertible {
    public var x: Int, y: Int, width: Int, height: Int
    public init(x: Int, y: Int, width: Int, height: Int) { self.x = x; self.y = y; self.width = width; self.height = height }
    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public func union(_ o: RFBRect) -> RFBRect {
        if isEmpty { return o }
        if o.isEmpty { return self }
        let x0 = min(x, o.x), y0 = min(y, o.y)
        let x1 = max(x + width, o.x + o.width), y1 = max(y + height, o.y + o.height)
        return RFBRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
    public var description: String { "(\(x),\(y) \(width)x\(height))" }
}

/// Client-side copy of the remote screen, always stored as 32-bit BGRA (0xFFRRGGBB per pixel).
/// Written by the network thread, read by the renderer; guard access with `lock`/`unlock`.
public final class Framebuffer {
    public private(set) var width: Int
    public private(set) var height: Int
    public private(set) var pixels: UnsafeMutablePointer<UInt32>
    private let mutex = NSLock()
    private var dirty = RFBRect(x: 0, y: 0, width: 0, height: 0)
    /// Incremented every time the framebuffer is reallocated.
    public private(set) var generation = 0

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = .allocate(capacity: max(1, width * height))
        pixels.initialize(repeating: 0xFF00_0000, count: max(1, width * height))
    }

    deinit { pixels.deallocate() }

    public func lock() { mutex.lock() }
    public func unlock() { mutex.unlock() }

    /// Must be called with the lock held.
    public func resize(width w: Int, height h: Int) {
        pixels.deallocate()
        width = w; height = h
        pixels = .allocate(capacity: max(1, w * h))
        pixels.initialize(repeating: 0xFF00_0000, count: max(1, w * h))
        generation += 1
        dirty = RFBRect(x: 0, y: 0, width: w, height: h)
    }

    /// Must be called with the lock held.
    public func markDirty(_ r: RFBRect) { dirty = dirty.union(r) }

    /// Returns and clears the accumulated dirty region. Must be called with the lock held.
    public func takeDirty() -> RFBRect {
        let d = dirty
        dirty = RFBRect(x: 0, y: 0, width: 0, height: 0)
        return d
    }

    @inline(__always) public func fill(_ r: RFBRect, color: UInt32) {
        guard let r = clip(r) else { return }
        for row in r.y..<(r.y + r.height) {
            (pixels + row * width + r.x).update(repeating: color, count: r.width)
        }
    }

    public func copyRect(from sx: Int, _ sy: Int, to r: RFBRect) {
        guard let d = clip(r), sx >= 0, sy >= 0, sx + d.width <= width, sy + d.height <= height else { return }
        if sy < d.y {
            var row = d.height - 1
            while row >= 0 {
                memmove(pixels + (d.y + row) * width + d.x, pixels + (sy + row) * width + sx, d.width * 4)
                row -= 1
            }
        } else {
            for row in 0..<d.height {
                memmove(pixels + (d.y + row) * width + d.x, pixels + (sy + row) * width + sx, d.width * 4)
            }
        }
    }

    public func clip(_ r: RFBRect) -> RFBRect? {
        let x0 = max(0, r.x), y0 = max(0, r.y)
        let x1 = min(width, r.x + r.width), y1 = min(height, r.y + r.height)
        if x1 <= x0 || y1 <= y0 { return nil }
        return RFBRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Thread-safe snapshot of one pixel (for tests/diagnostics).
    public func pixel(x: Int, y: Int) -> UInt32 {
        lock(); defer { unlock() }
        return pixels[y * width + x]
    }
}

/// Remote cursor shape from the Cursor pseudo-encoding (premultiplied BGRA).
public struct CursorImage {
    public var width: Int
    public var height: Int
    public var hotspotX: Int
    public var hotspotY: Int
    public var bgra: [UInt32]
}
