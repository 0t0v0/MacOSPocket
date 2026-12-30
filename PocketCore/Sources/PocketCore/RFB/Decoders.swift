import Foundation
import CZlib

public enum RFBDecodeError: Error, CustomStringConvertible {
    case zlib(Int32)
    case malformed(String)
    case unsupportedEncoding(Int32)

    public var description: String {
        switch self {
        case .zlib(let c): return "zlib inflate error \(c)"
        case .malformed(let s): return "Malformed server data: \(s)"
        case .unsupportedEncoding(let e): return "Server sent unsupported encoding \(e)"
        }
    }
}

/// Persistent zlib inflate stream (ZRLE uses one stream for the whole connection).
final class ZlibInflater {
    private var stream = z_stream()
    private var initialized = false
    private var out = [UInt8](repeating: 0, count: 1 << 20)

    init() throws {
        let rc = inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard rc == Z_OK else { throw RFBDecodeError.zlib(rc) }
        initialized = true
    }

    deinit { if initialized { inflateEnd(&stream) } }

    /// Inflates all of `input` and returns the produced bytes.
    func inflate(_ input: [UInt8]) throws -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(input.count * 4)
        try input.withUnsafeBytes { inBuf in
            stream.next_in = UnsafeMutablePointer(mutating: inBuf.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            repeat {
                let produced: Int = try out.withUnsafeMutableBytes { outBuf in
                    stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(outBuf.count)
                    let rc = CZlib.inflate(&stream, Z_SYNC_FLUSH)
                    if rc != Z_OK && rc != Z_STREAM_END && rc != Z_BUF_ERROR { throw RFBDecodeError.zlib(rc) }
                    return outBuf.count - Int(stream.avail_out)
                }
                result.append(contentsOf: out[0..<produced])
                if produced == 0 && stream.avail_in == 0 { break }
                if produced < out.count && stream.avail_in == 0 { break }
            } while true
        }
        return result
    }
}

/// Cursor over a decompressed byte buffer.
struct ByteCursor {
    let data: [UInt8]
    var pos = 0
    init(_ d: [UInt8]) { data = d }

    mutating func u8() throws -> UInt8 {
        guard pos < data.count else { throw RFBDecodeError.malformed("ZRLE data truncated") }
        defer { pos += 1 }
        return data[pos]
    }

    mutating func pixel(_ pf: PixelFormat, size: Int) throws -> UInt32 {
        guard pos + size <= data.count else { throw RFBDecodeError.malformed("ZRLE pixel truncated") }
        let v = data.withUnsafeBufferPointer { pf.readPixel($0.baseAddress! + pos, size: size) }
        pos += size
        return v
    }
}

/// Rectangle decoders. Each reads exactly the bytes for one rectangle from the transport.
final class RectDecoders {
    let transport: TCPTransport
    var zrle: ZlibInflater?
    private var scratch = [UInt8]()
    private var tile = [UInt32](repeating: 0, count: 64 * 64)

    init(transport: TCPTransport) { self.transport = transport }

    // MARK: Raw (0)
    func raw(_ r: RFBRect, pf: PixelFormat, fb: Framebuffer) throws {
        let bpp = pf.bytesPerPixel
        let total = r.width * r.height * bpp
        if scratch.count < total { scratch = [UInt8](repeating: 0, count: total) }
        try scratch.withUnsafeMutableBytes { try transport.read(into: $0.baseAddress!, count: total) }
        fb.lock(); defer { fb.unlock() }
        guard let c = fb.clip(r), c == r else { return }
        scratch.withUnsafeBytes { src in
            let base = src.bindMemory(to: UInt8.self).baseAddress!
            for row in 0..<r.height {
                let dst = fb.pixels + (r.y + row) * fb.width + r.x
                let s = base + row * r.width * bpp
                if pf == .bgra32 {
                    memcpy(dst, s, r.width * 4)
                } else {
                    for col in 0..<r.width { dst[col] = pf.readPixel(s + col * bpp, size: bpp) }
                }
            }
        }
        fb.markDirty(r)
    }

    // MARK: CopyRect (1)
    func copyRect(_ r: RFBRect, fb: Framebuffer) throws {
        let sx = Int(try transport.readU16())
        let sy = Int(try transport.readU16())
        fb.lock(); defer { fb.unlock() }
        fb.copyRect(from: sx, sy, to: r)
        fb.markDirty(r)
    }

    // MARK: Hextile (5)
    func hextile(_ r: RFBRect, pf: PixelFormat, fb: Framebuffer) throws {
        let bpp = pf.bytesPerPixel
        var bg: UInt32 = 0xFF00_0000, fg: UInt32 = 0xFFFF_FFFF
        var pixBuf = [UInt8](repeating: 0, count: 16 * 16 * 4)
        func readPixel() throws -> UInt32 {
            try pixBuf.withUnsafeMutableBytes { try transport.read(into: $0.baseAddress!, count: bpp) }
            return pixBuf.withUnsafeBufferPointer { pf.readPixel($0.baseAddress!, size: bpp) }
        }
        var ty = r.y
        while ty < r.y + r.height {
            let th = min(16, r.y + r.height - ty)
            var tx = r.x
            while tx < r.x + r.width {
                let tw = min(16, r.x + r.width - tx)
                let tileRect = RFBRect(x: tx, y: ty, width: tw, height: th)
                let sub = try transport.readU8()
                if sub & 1 != 0 { // Raw tile
                    let n = tw * th * bpp
                    try pixBuf.withUnsafeMutableBytes { try transport.read(into: $0.baseAddress!, count: n) }
                    fb.lock()
                    if let c = fb.clip(tileRect), c == tileRect {
                        pixBuf.withUnsafeBufferPointer { p in
                            for row in 0..<th {
                                let dst = fb.pixels + (ty + row) * fb.width + tx
                                for col in 0..<tw { dst[col] = pf.readPixel(p.baseAddress! + (row * tw + col) * bpp, size: bpp) }
                            }
                        }
                    }
                    fb.unlock()
                } else {
                    if sub & 2 != 0 { bg = try readPixel() }
                    if sub & 4 != 0 { fg = try readPixel() }
                    var subrects: [(UInt32, UInt8, UInt8)] = []
                    if sub & 8 != 0 {
                        let count = Int(try transport.readU8())
                        let coloured = sub & 16 != 0
                        subrects.reserveCapacity(count)
                        for _ in 0..<count {
                            let color = coloured ? try readPixel() : fg
                            let xy = try transport.readU8()
                            let wh = try transport.readU8()
                            subrects.append((color, xy, wh))
                        }
                    }
                    fb.lock()
                    fb.fill(tileRect, color: bg)
                    for (color, xy, wh) in subrects {
                        let sx = Int(xy >> 4), sy = Int(xy & 0xF)
                        let sw = Int(wh >> 4) + 1, sh = Int(wh & 0xF) + 1
                        fb.fill(RFBRect(x: tx + sx, y: ty + sy, width: min(sw, tw - sx), height: min(sh, th - sy)), color: color)
                    }
                    fb.unlock()
                }
                tx += 16
            }
            ty += 16
        }
        fb.lock(); fb.markDirty(r); fb.unlock()
    }

    // MARK: ZRLE (16)
    func zrleRect(_ r: RFBRect, pf: PixelFormat, fb: Framebuffer) throws {
        let length = Int(try transport.readU32())
        let compressed = try transport.readBytes(length)
        if zrle == nil { zrle = try ZlibInflater() }
        let data = try zrle!.inflate(compressed)
        var c = ByteCursor(data)
        let cps = pf.compactPixelSize

        var ty = r.y
        while ty < r.y + r.height {
            let th = min(64, r.y + r.height - ty)
            var tx = r.x
            while tx < r.x + r.width {
                let tw = min(64, r.x + r.width - tx)
                let n = tw * th
                let sub = Int(try c.u8())
                switch sub {
                case 0:
                    for i in 0..<n { tile[i] = try c.pixel(pf, size: cps) }
                case 1:
                    let color = try c.pixel(pf, size: cps)
                    for i in 0..<n { tile[i] = color }
                case 2...16:
                    var palette = [UInt32](repeating: 0, count: sub)
                    for i in 0..<sub { palette[i] = try c.pixel(pf, size: cps) }
                    let bits = sub == 2 ? 1 : (sub <= 4 ? 2 : 4)
                    let mask = (1 << bits) - 1
                    for row in 0..<th {
                        var byte = 0, bitsLeft = 0
                        for col in 0..<tw {
                            if bitsLeft == 0 { byte = Int(try c.u8()); bitsLeft = 8 }
                            bitsLeft -= bits
                            let idx = (byte >> bitsLeft) & mask
                            guard idx < sub else { throw RFBDecodeError.malformed("ZRLE palette index") }
                            tile[row * tw + col] = palette[idx]
                        }
                    }
                case 128:
                    var i = 0
                    while i < n {
                        let color = try c.pixel(pf, size: cps)
                        var run = 1
                        var b: UInt8
                        repeat { b = try c.u8(); run += Int(b) } while b == 255
                        guard i + run <= n else { throw RFBDecodeError.malformed("ZRLE run overflow") }
                        for k in 0..<run { tile[i + k] = color }
                        i += run
                    }
                case 130...255:
                    let psize = sub - 128
                    var palette = [UInt32](repeating: 0, count: psize)
                    for k in 0..<psize { palette[k] = try c.pixel(pf, size: cps) }
                    var i = 0
                    while i < n {
                        let v = Int(try c.u8())
                        let idx = v & 0x7F
                        guard idx < psize else { throw RFBDecodeError.malformed("ZRLE palette RLE index") }
                        var run = 1
                        if v & 0x80 != 0 {
                            var b: UInt8
                            repeat { b = try c.u8(); run += Int(b) } while b == 255
                        }
                        guard i + run <= n else { throw RFBDecodeError.malformed("ZRLE palette run overflow") }
                        for k in 0..<run { tile[i + k] = palette[idx] }
                        i += run
                    }
                default:
                    throw RFBDecodeError.malformed("ZRLE subencoding \(sub)")
                }
                fb.lock()
                let tr = RFBRect(x: tx, y: ty, width: tw, height: th)
                if let cr = fb.clip(tr), cr == tr {
                    tile.withUnsafeBufferPointer { t in
                        for row in 0..<th {
                            memcpy(fb.pixels + (ty + row) * fb.width + tx, t.baseAddress! + row * tw, tw * 4)
                        }
                    }
                }
                fb.unlock()
                tx += 64
            }
            ty += 64
        }
        fb.lock(); fb.markDirty(r); fb.unlock()
    }

    // MARK: Cursor pseudo-encoding (-239)
    func cursor(_ r: RFBRect, pf: PixelFormat) throws -> CursorImage? {
        let bpp = pf.bytesPerPixel
        let pix = try transport.readBytes(r.width * r.height * bpp)
        let rowBytes = (r.width + 7) / 8
        let mask = try transport.readBytes(rowBytes * r.height)
        if r.width == 0 || r.height == 0 { return nil }
        var out = [UInt32](repeating: 0, count: r.width * r.height)
        pix.withUnsafeBufferPointer { p in
            for y in 0..<r.height {
                for x in 0..<r.width {
                    let visible = (mask[y * rowBytes + x / 8] >> (7 - UInt8(x % 8))) & 1 == 1
                    if visible { out[y * r.width + x] = pf.readPixel(p.baseAddress! + (y * r.width + x) * bpp, size: bpp) | 0xFF00_0000 }
                }
            }
        }
        return CursorImage(width: r.width, height: r.height, hotspotX: r.x, hotspotY: r.y, bgra: out)
    }
}
