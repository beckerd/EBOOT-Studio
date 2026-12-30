//
//  PortableFrameworks.swift
//  EBOOT Studio
//
//  Stand-ins for the parts of Apple's frameworks the engine uses. They go by
//  the same names, so the rest of the engine reads the same on every system.
//

import Foundation

#if !canImport(Darwin)

// Only the Mac's sandbox needs to be asked before opening a chosen file.
extension URL {
    func startAccessingSecurityScopedResource() -> Bool { false }
    func stopAccessingSecurityScopedResource() {}
}

func autoreleasepool<Result>(invoking body: () throws -> Result) rethrows -> Result {
    try body()
}

#endif

// Package.swift sets this where Compression, Accelerate and CryptoKit don't
// exist, and on a Mac when these versions are to be tested.
#if EBOOT_PORTABLE

import CZlib

// MARK: Compression

nonisolated let COMPRESSION_ZLIB = 0x205

// Raw DEFLATE, at the level Apple's encoder is fixed to.
nonisolated func compression_encode_buffer(
    _ output: UnsafeMutablePointer<UInt8>, _ capacity: Int, _ input: UnsafePointer<UInt8>, _ count: Int,
    _ scratch: UnsafeMutableRawPointer?, _ algorithm: Int
) -> Int {
    var stream = z_stream()
    guard deflateInit2_(&stream, 5, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION,
                        Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return 0 }
    defer { deflateEnd(&stream) }
    stream.next_in = UnsafeMutablePointer(mutating: input)
    stream.avail_in = uInt(count)
    stream.next_out = output
    stream.avail_out = uInt(capacity)
    guard deflate(&stream, Z_FINISH) == Z_STREAM_END else { return 0 }
    return capacity - Int(stream.avail_out)
}

// As much as fits in `capacity`, or as could be unpacked before the data
// turned out to be damaged.
nonisolated func compression_decode_buffer(
    _ output: UnsafeMutablePointer<UInt8>, _ capacity: Int, _ input: UnsafePointer<UInt8>, _ count: Int,
    _ scratch: UnsafeMutableRawPointer?, _ algorithm: Int
) -> Int {
    var stream = z_stream()
    guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return 0 }
    defer { inflateEnd(&stream) }
    stream.next_in = UnsafeMutablePointer(mutating: input)
    stream.avail_in = uInt(count)
    stream.next_out = output
    stream.avail_out = uInt(capacity)
    let status = inflate(&stream, Z_SYNC_FLUSH)
    guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else { return 0 }
    return capacity - Int(stream.avail_out)
}

// MARK: Accelerate

// A matrix times one column, which is all the encoder asks for.
nonisolated func vDSP_mmul(
    _ matrix: UnsafePointer<Float>, _ matrixStride: Int, _ column: UnsafePointer<Float>, _ columnStride: Int,
    _ result: UnsafeMutablePointer<Float>, _ resultStride: Int, _ rows: UInt, _ columns: UInt, _ width: UInt
) {
    precondition(matrixStride == 1 && columnStride == 1 && resultStride == 1 && columns == 1 && width % 8 == 0)
    let width = Int(width)
    let right = UnsafeRawPointer(column)
    for row in 0..<Int(rows) {
        let left = UnsafeRawPointer(matrix + row * width)
        var sum = SIMD8<Float>()
        for offset in stride(from: 0, to: width * MemoryLayout<Float>.stride, by: MemoryLayout<SIMD8<Float>>.stride) {
            sum += left.loadUnaligned(fromByteOffset: offset, as: SIMD8<Float>.self)
                * right.loadUnaligned(fromByteOffset: offset, as: SIMD8<Float>.self)
        }
        result[row] = sum.sum()
    }
}

// MARK: CryptoKit

nonisolated enum Insecure {
    enum SHA1 {
        static func hash(data: Data) -> [UInt8] {
            var state: [UInt32] = [0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0]
            var words = [UInt32](repeating: 0, count: 80)
            forEachHashBlock(of: data) { block in
                state.withUnsafeMutableBufferPointer { state in
                    words.withUnsafeMutableBufferPointer { words in
                        for i in 0..<16 { words[i] = bigEndianWord(block, i) }
                        for i in 16..<80 {
                            let mixed = words[i - 3] ^ words[i - 8] ^ words[i - 14] ^ words[i - 16]
                            words[i] = mixed << 1 | mixed >> 31
                        }
                        var (a, b, c, d, e) = (state[0], state[1], state[2], state[3], state[4])
                        for i in 0..<80 {
                            let choice: UInt32
                            let constant: UInt32
                            switch i {
                            case 0..<20: (choice, constant) = ((b & c) | (~b & d), 0x5A827999)
                            case 20..<40: (choice, constant) = (b ^ c ^ d, 0x6ED9EBA1)
                            case 40..<60: (choice, constant) = ((b & c) | (b & d) | (c & d), 0x8F1BBCDC)
                            default: (choice, constant) = (b ^ c ^ d, 0xCA62C1D6)
                            }
                            let next = (a << 5 | a >> 27) &+ choice &+ e &+ constant &+ words[i]
                            (e, d, c, b, a) = (d, c, b << 30 | b >> 2, a, next)
                        }
                        state[0] &+= a
                        state[1] &+= b
                        state[2] &+= c
                        state[3] &+= d
                        state[4] &+= e
                    }
                }
            }
            return bigEndianBytes(state)
        }
    }
}

nonisolated enum SHA256 {
    private static let constants: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    static func hash(data: Data) -> [UInt8] {
        func rotate(_ word: UInt32, _ count: UInt32) -> UInt32 { word >> count | word << (32 - count) }
        var state: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var words = [UInt32](repeating: 0, count: 64)
        forEachHashBlock(of: data) { block in
            for i in 0..<16 { words[i] = bigEndianWord(block, i) }
            for i in 16..<64 {
                let early = rotate(words[i - 15], 7) ^ rotate(words[i - 15], 18) ^ (words[i - 15] >> 3)
                let late = rotate(words[i - 2], 17) ^ rotate(words[i - 2], 19) ^ (words[i - 2] >> 10)
                words[i] = words[i - 16] &+ early &+ words[i - 7] &+ late
            }
            var v = state
            for i in 0..<64 {
                let mixedE = rotate(v[4], 6) ^ rotate(v[4], 11) ^ rotate(v[4], 25)
                let choice = (v[4] & v[5]) ^ (~v[4] & v[6])
                let first = v[7] &+ mixedE &+ choice &+ constants[i] &+ words[i]
                let mixedA = rotate(v[0], 2) ^ rotate(v[0], 13) ^ rotate(v[0], 22)
                let majority = (v[0] & v[1]) ^ (v[0] & v[2]) ^ (v[1] & v[2])
                v = [first &+ mixedA &+ majority, v[0], v[1], v[2], v[3] &+ first, v[4], v[5], v[6]]
            }
            for i in 0..<8 { state[i] &+= v[i] }
        }
        return bigEndianBytes(state)
    }
}

// Both hashes read 64 bytes at a time and end with a one bit, zeros, and the
// data's length in bits.
private nonisolated func forEachHashBlock(of data: Data, _ body: (UnsafeRawBufferPointer) -> Void) {
    let whole = data.count / 64 * 64
    data.withUnsafeBytes { bytes in
        for start in stride(from: 0, to: whole, by: 64) {
            body(UnsafeRawBufferPointer(rebasing: bytes[start..<start + 64]))
        }
    }
    var ending = [UInt8](data.dropFirst(whole))
    ending.append(0x80)
    while ending.count % 64 != 56 { ending.append(0) }
    withUnsafeBytes(of: UInt64(data.count * 8).bigEndian) { ending.append(contentsOf: $0) }
    ending.withUnsafeBytes { bytes in
        for start in stride(from: 0, to: bytes.count, by: 64) {
            body(UnsafeRawBufferPointer(rebasing: bytes[start..<start + 64]))
        }
    }
}

private nonisolated func bigEndianWord(_ block: UnsafeRawBufferPointer, _ index: Int) -> UInt32 {
    UInt32(bigEndian: block.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self))
}

private nonisolated func bigEndianBytes(_ words: [UInt32]) -> [UInt8] {
    words.flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> (24 - 8 * $0)) } }
}

#endif
