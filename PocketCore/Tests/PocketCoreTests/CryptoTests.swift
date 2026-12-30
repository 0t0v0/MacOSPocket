import XCTest
@testable import PocketCore

private func hex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

private func toHex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined() }

final class CryptoTests: XCTestCase {
    func testDESKnownVector() {
        // Classic DES test vector (Stinson / FIPS 46 worked example)
        let c = DES.encryptBlock(hex("0123456789abcdef"), key: hex("133457799bbcdff1"))
        XCTAssertEqual(toHex(c), "85e813540f0ab405")
    }

    func testDESZeroKey() {
        XCTAssertEqual(toHex(DES.encryptBlock(hex("0000000000000000"), key: hex("0000000000000000"))), "8ca64de9c1b123a7")
    }

    func testVNCResponseUsesBitReversedKey() {
        // Equivalent to DES with key = bit-reversed password bytes, padded with zeros.
        let challenge = Array(0..<16).map { UInt8($0) }
        let resp = DES.vncResponse(challenge: challenge, password: "password")
        let key = Array("password".utf8).map { DES.reverseBits($0) }
        XCTAssertEqual(resp, DES.encryptBlock(Array(challenge[0..<8]), key: key) + DES.encryptBlock(Array(challenge[8..<16]), key: key))
        XCTAssertEqual(DES.reverseBits(0x01), 0x80)
        XCTAssertEqual(DES.reverseBits(0b1100_1010), 0b0101_0011)
    }

    func testMD5() {
        XCTAssertEqual(toHex(MD5.digest([])), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(toHex(MD5.digest(Array("abc".utf8))), "900150983cd24fb0d6963f7d28e17f72")
        XCTAssertEqual(toHex(MD5.digest(Array("The quick brown fox jumps over the lazy dog".utf8))), "9e107d9d372bb6826bd81d3542a419d6")
        XCTAssertEqual(toHex(MD5.digest([UInt8](repeating: 0x61, count: 1000))), "cabe45dcc9ae5b66ba86600cca6b8ba8")
    }

    func testAES128FIPS197() {
        let aes = AES128(key: hex("000102030405060708090a0b0c0d0e0f"))
        XCTAssertEqual(toHex(aes.encryptBlock(hex("00112233445566778899aabbccddeeff"))), "69c4e0d86a7b0430d8cdb78070b4c55a")
        let aes2 = AES128(key: hex("2b7e151628aed2a6abf7158809cf4f3c"))
        XCTAssertEqual(toHex(aes2.encryptBlock(hex("6bc1bee22e409f96e93d7e117393172a"))), "3ad77bb40d7a3660a89ecaf32466ef97")
    }

    func testModPowSmall() {
        XCTAssertEqual(BigUInt.modPow(BigUInt(4), BigUInt(13), BigUInt(497)), BigUInt(445))
        XCTAssertEqual(BigUInt.modPow(BigUInt(2), BigUInt(10), BigUInt(1_000_000_007)), BigUInt(1024))
        XCTAssertEqual(BigUInt.modPow(BigUInt(3), BigUInt(0), BigUInt(7)), BigUInt(1))
    }

    func testBigUIntBytesRoundTrip() {
        let b: [UInt8] = [0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08]
        XCTAssertEqual(BigUInt(bytes: b).bytes(length: 9), b)
        XCTAssertEqual(BigUInt(bytes: [0, 0, 5]).bytes(length: 2), [0, 5])
    }
}

final class KeySymTests: XCTestCase {
    func testHIDLetters() {
        XCTAssertEqual(KeySym.forHIDUsage(0x04), 0x61) // a
        XCTAssertEqual(KeySym.forHIDUsage(0x1D), 0x7A) // z
        XCTAssertEqual(KeySym.forHIDUsage(0x27), 0x30) // 0
        XCTAssertEqual(KeySym.forHIDUsage(0x28), KeySym.returnKey)
        XCTAssertEqual(KeySym.forHIDUsage(0x3A), 0xFFBE) // F1
        XCTAssertEqual(KeySym.forHIDUsage(0x45), 0xFFC9) // F12
        XCTAssertEqual(KeySym.forHIDUsage(0xE3), KeySym.superL)
        XCTAssertEqual(KeySym.forHIDUsage(0xE3, commandKeysym: KeySym.metaL), KeySym.metaL)
        XCTAssertNil(KeySym.forHIDUsage(0x00))
    }

    func testScalars() {
        XCTAssertEqual(KeySym.forScalar("A"), 0x41)
        XCTAssertEqual(KeySym.forScalar("é"), 0xE9)
        XCTAssertEqual(KeySym.forScalar("€"), 0x0100_20AC)
        XCTAssertEqual(KeySym.forScalar("\n"), KeySym.returnKey)
    }

    func testShortcuts() {
        XCTAssertEqual(MacShortcut.spotlight.keysyms(cmd: KeySym.superL), [KeySym.superL, 0x20])
        XCTAssertEqual(MacShortcut.missionControl.keysyms(cmd: KeySym.superL), [KeySym.controlL, KeySym.up])
    }
}

final class MiscTests: XCTestCase {
    func testWakeOnLANPacket() throws {
        let mac = try WakeOnLAN.parseMAC("a4:83:e7:01:02:03")
        XCTAssertEqual(mac, [0xa4, 0x83, 0xe7, 0x01, 0x02, 0x03])
        let p = WakeOnLAN.magicPacket(mac: mac)
        XCTAssertEqual(p.count, 102)
        XCTAssertEqual(Array(p[0..<6]), [UInt8](repeating: 0xFF, count: 6))
        XCTAssertEqual(Array(p[96..<102]), mac)
        XCTAssertThrowsError(try WakeOnLAN.parseMAC("zz:00"))
    }

    func testPixelFormats() {
        XCTAssertEqual(PixelFormat.bgra32.compactPixelSize, 3)
        XCTAssertEqual(PixelFormat.rgb565.compactPixelSize, 2)
        XCTAssertEqual(PixelFormat.decode(PixelFormat.rgb565.encoded()), .rgb565)
        // RGB565 pure red (0xF800) -> 0xFFFF0000
        XCTAssertEqual(PixelFormat.rgb565.toBGRA(0xF800), 0xFFFF_0000)
        XCTAssertEqual(PixelFormat.bgr233.toBGRA(0xFF), 0xFFFF_FFFF)
    }

    func testFramebufferCopyRectOverlap() {
        let fb = Framebuffer(width: 4, height: 4)
        fb.lock()
        for i in 0..<16 { fb.pixels[i] = UInt32(i) }
        fb.copyRect(from: 0, 0, to: RFBRect(x: 1, y: 1, width: 3, height: 3))
        fb.unlock()
        XCTAssertEqual(fb.pixel(x: 1, y: 1), 0)
        XCTAssertEqual(fb.pixel(x: 3, y: 3), 10)
    }
}
