#if canImport(EBOOTCore)
@testable import EBOOTCore
#endif
import Foundation
import Testing

// The engine's own versions of what Apple's frameworks do, as used on Windows.
// Run with EBOOT_PORTABLE=1 to test them on a Mac.
#if EBOOT_PORTABLE

#if canImport(CryptoKit)
import CryptoKit
#endif

struct PortableRegression {
    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    // Published results, and lengths around the 64-byte blocks both work in.
    @Test static func hashesMatchKnownResults() {
        #expect(hex(EBOOTCore.Insecure.SHA1.hash(data: Data())) == "da39a3ee5e6b4b0d3255bfef95601890afd80709")
        #expect(hex(EBOOTCore.Insecure.SHA1.hash(data: Data("abc".utf8))) == "a9993e364706816aba3e25717850c26c9cd0d89d")
        #expect(hex(EBOOTCore.SHA256.hash(data: Data())) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(hex(EBOOTCore.SHA256.hash(data: Data("abc".utf8))) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #if canImport(CryptoKit)
        for length in [1, 55, 56, 63, 64, 65, 119, 120, 128, 37_632] {
            // A slice, because the converter hashes parts of larger buffers.
            let data = Data((0..<length + 3).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).dropFirst(3)
            #expect(hex(EBOOTCore.Insecure.SHA1.hash(data: data)) == hex(CryptoKit.Insecure.SHA1.hash(data: data)))
            #expect(hex(EBOOTCore.SHA256.hash(data: data)) == hex(CryptoKit.SHA256.hash(data: data)))
        }
        #endif
    }

    @Test static func deflateRoundTripsAndStopsAtItsLimits() {
        let text = [UInt8](String(repeating: "A disc is mostly the same few sectors. ", count: 900).utf8)
        var packed = [UInt8](repeating: 0, count: text.count)
        let size = compression_encode_buffer(&packed, packed.count, text, text.count, nil, COMPRESSION_ZLIB)
        #expect(size > 0 && size < text.count / 20)
        var unpacked = [UInt8](repeating: 0, count: text.count)
        #expect(compression_decode_buffer(&unpacked, unpacked.count, packed, size, nil, COMPRESSION_ZLIB) == text.count)
        #expect(unpacked == text)
        // Only as much as there's room for, and nothing from data that isn't DEFLATE.
        #expect(compression_decode_buffer(&unpacked, 100, packed, size, nil, COMPRESSION_ZLIB) == 100)
        let noise = [UInt8](repeating: 0xFF, count: 64)
        #expect(compression_decode_buffer(&unpacked, unpacked.count, noise, noise.count, nil, COMPRESSION_ZLIB) == 0)
        #expect(compression_encode_buffer(&packed, 4, text, text.count, nil, COMPRESSION_ZLIB) == 0)
    }

    @Test static func matrixProductMatchesAPlainLoop() {
        let width = 256
        let matrix = (0..<width * width).map { Float(($0 * 37) % 101) / 50 - 1 }
        let column = (0..<width).map { Float(($0 * 53) % 89) / 44 - 1 }
        var result = [Float](repeating: 0, count: width)
        vDSP_mmul(matrix, 1, column, 1, &result, 1, UInt(width), 1, UInt(width))
        for row in 0..<width {
            let expected = (0..<width).reduce(0.0) { $0 + Double(matrix[row * width + $1]) * Double(column[$1]) }
            #expect(abs(Double(result[row]) - expected) < 0.001)
        }
    }
}

#endif
