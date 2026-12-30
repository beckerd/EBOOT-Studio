//
//  CSOImage.swift
//  EBOOT Studio
//
//  Reads a CSO, a compressed PSP ISO, and writes an edited copy of one.
//

import Foundation
#if !EBOOT_PORTABLE
import Compression
#endif

// A CSO is an ISO cut into blocks that are deflated one by one, behind a table
// of where each block starts. The blocks sit back to back, so one that changes
// size can't be rewritten where it is. Changes are kept in memory instead, and
// `write(to:)` produces a new CSO in which every block that didn't change is
// copied exactly as it was stored. Nothing else is recompressed.
final class CSOImage: ImageStorage {
    private static let magic = Data("CISO".utf8)
    private static let headerSize = 24
    // Marks a table entry whose block is stored without compression.
    private static let plainFlag: UInt32 = 0x8000_0000
    // Sanity limits, so a corrupt header can't ask for a huge block or table.
    private static let maxBlockSize = 1024 * 1024
    private static let maxBlockCount = 1 << 23

    private let handle: FileHandle
    // Kept whole, so fields this app doesn't use are carried over on saving.
    private let header: Data
    private let blockSize: Int
    // Table entries count in units of 2^shift bytes.
    private let shift: UInt8
    // Where each stored block starts, and a last entry for where they end.
    private let table: [UInt32]
    private let storedLength: UInt64

    // The image's length in bytes, which grows when something is written past
    // its end.
    private(set) var length: UInt64
    // Blocks that differ from the stored ones, or lie past them, by number.
    private var changes: [Int: Data] = [:]

    private var storedBlockCount: Int { table.count - 1 }

    // Nil if the file isn't a CSO at all.
    init?(handle: FileHandle) throws {
        try handle.seek(toOffset: 0)
        guard let header = try handle.read(upToCount: CSOImage.headerSize),
              header.count == CSOImage.headerSize,
              header.prefix(4) == CSOImage.magic else { return nil }

        let totalBytes = UInt64(header.readUInt32LE(at: 8)) | UInt64(header.readUInt32LE(at: 12)) << 32
        let blockSize = Int(header.readUInt32LE(at: 16))
        let version = header[20]
        let shift = header[21]
        // Version 2 marks its blocks differently and can pack them with LZ4.
        guard version <= 1, shift <= 16,
              blockSize > 0, blockSize % 2048 == 0, blockSize <= CSOImage.maxBlockSize else {
            throw PSPISOError.unsupportedLayout("This CSO")
        }
        // Bound the length before rounding up. A corrupt 64-bit length can
        // overflow even when adding just one block.
        guard totalBytes > 0, totalBytes <= UInt64(blockSize * CSOImage.maxBlockCount) else {
            throw PSPISOError.damaged
        }
        let blockCount = (totalBytes + UInt64(blockSize) - 1) / UInt64(blockSize)

        // The table follows the header, whatever the header says its size is:
        // the first CSO tools left that field at zero.
        let tableSize = (Int(blockCount) + 1) * 4
        guard let raw = try handle.read(upToCount: tableSize), raw.count == tableSize else {
            throw PSPISOError.damaged
        }
        let table = raw.withUnsafeBytes { bytes in
            (0...Int(blockCount)).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
        }

        // Blocks have to follow one another and stay inside the file.
        var previous = UInt64(CSOImage.headerSize + tableSize)
        for entry in table {
            let offset = UInt64(entry & ~CSOImage.plainFlag) << shift
            guard offset >= previous else { throw PSPISOError.damaged }
            previous = offset
        }
        guard previous <= (try handle.seekToEnd()) else { throw PSPISOError.damaged }

        self.handle = handle
        self.header = header
        self.blockSize = blockSize
        self.shift = shift
        self.table = table
        storedLength = totalBytes
        length = totalBytes
    }

    // MARK: Reading and changing

    func read(_ count: Int, at offset: UInt64) throws -> Data {
        guard count >= 0, offset <= length, UInt64(count) <= length - offset else {
            throw PSPISOError.damaged
        }
        var data = Data(capacity: count)
        while data.count < count {
            let position = offset + UInt64(data.count)
            let start = Int(position % UInt64(blockSize))
            let end = min(blockSize, start + count - data.count)
            data.append(try block(Int(position / UInt64(blockSize)))[start..<end])
        }
        return data
    }

    func write(_ data: Data, at offset: UInt64) throws {
        let limit = UInt64(blockSize * CSOImage.maxBlockCount)
        guard offset <= limit, UInt64(data.count) <= limit - offset else { throw PSPISOError.imageFull }
        if offset + UInt64(data.count) > length {
            try grow(to: offset + UInt64(data.count))
        }
        var written = 0
        while written < data.count {
            let position = offset + UInt64(written)
            let number = Int(position / UInt64(blockSize))
            let start = Int(position % UInt64(blockSize))
            let count = min(blockSize - start, data.count - written)
            var block = try block(number)
            let source = data.startIndex + written
            block.replaceSubrange(start..<start + count, with: data[source..<source + count])
            changes[number] = block
            written += count
        }
    }

    // Lengthens the image to hold `end` bytes, in whole blocks.
    private func grow(to end: UInt64) throws {
        // A stored last block that was cut short by the old end of the image
        // is no longer the last one, so it has to be stored again in full.
        let last = storedBlockCount - 1
        if storedLength % UInt64(blockSize) != 0, changes[last] == nil {
            changes[last] = try storedBlock(last)
        }
        length = (end + UInt64(blockSize) - 1) / UInt64(blockSize) * UInt64(blockSize)
    }

    // Block `number` as it now stands, always a full block long.
    private func block(_ number: Int) throws -> Data {
        if let changed = changes[number] { return changed }
        // Past the stored blocks there's nothing yet.
        guard number < storedBlockCount else { return Data(count: blockSize) }
        return try storedBlock(number)
    }

    private func offset(ofBlock number: Int) -> UInt64 {
        UInt64(table[number] & ~CSOImage.plainFlag) << shift
    }

    // Block `number` unpacked from the file.
    private func storedBlock(_ number: Int) throws -> Data {
        let start = offset(ofBlock: number)
        let size = Int(offset(ofBlock: number + 1) - start)
        guard size > 0, size <= 2 * blockSize + (1 << shift) else { throw PSPISOError.damaged }
        try handle.seek(toOffset: start)
        guard let stored = try handle.read(upToCount: size), stored.count == size else {
            throw PSPISOError.damaged
        }

        var block = table[number] & CSOImage.plainFlag != 0
            ? stored.prefix(blockSize)
            : CSOImage.inflate(stored, upTo: blockSize)
        // Only the image's last block can come up short of a full one.
        let expected = min(UInt64(blockSize), storedLength - UInt64(number) * UInt64(blockSize))
        guard block.count >= Int(expected) else { throw PSPISOError.damaged }
        block.append(Data(count: blockSize - block.count))
        return block
    }

    // MARK: Saving

    // Writes the image as it now stands to a new CSO at `url`, which can't be
    // the file being read from.
    func write(to url: URL, progress: (Double) -> Void, isCancelled: () -> Bool) throws {
        let blockCount = Int((length + UInt64(blockSize) - 1) / UInt64(blockSize))
        let unit = UInt64(1) << shift
        func aligned(_ offset: UInt64) -> UInt64 { (offset + unit - 1) / unit * unit }
        // A table entry has 31 bits to say where its block is.
        func entry(for offset: UInt64) throws -> UInt32 {
            guard offset >> shift <= UInt64(~CSOImage.plainFlag) else { throw PSPISOError.imageFull }
            return UInt32(offset >> shift)
        }

        // Unchanged blocks have a known encoded size. Budget the raw size
        // for edited blocks until we know how well they compress.
        let frontSize = aligned(UInt64(CSOImage.headerSize + (blockCount + 1) * 4))
        var required = frontSize + (offset(ofBlock: storedBlockCount) - offset(ofBlock: 0))
        for number in changes.keys where number < storedBlockCount {
            required -= offset(ofBlock: number + 1) - offset(ofBlock: number)
            required += aligned(UInt64(blockSize))
        }
        required += UInt64(blockCount - storedBlockCount) * aligned(UInt64(blockSize))
        try SafeOutput.requireSpace(bytes: required, at: url)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let output = try FileHandle(forWritingTo: url)
        defer { try? output.close() }

        // The header and table go in last, once every block's place is known.
        var position = frontSize
        try output.seek(toOffset: position)
        var newTable: [UInt32] = []
        newTable.reserveCapacity(blockCount + 1)
        let storedEnd = offset(ofBlock: storedBlockCount)

        var number = 0
        while number < blockCount {
            if isCancelled() { throw CancellationError() }
            if number < storedBlockCount, changes[number] == nil {
                // A run of untouched blocks is copied across as it's stored,
                // each block keeping its distance from the others.
                var end = number + 1
                while end < storedBlockCount, changes[end] == nil { end += 1 }
                let moved = Int64(position) - Int64(offset(ofBlock: number))
                for block in number..<end {
                    let place = try entry(for: UInt64(Int64(offset(ofBlock: block)) + moved))
                    newTable.append(place | table[block] & CSOImage.plainFlag)
                }

                var source = offset(ofBlock: number)
                let sourceEnd = offset(ofBlock: end)
                try handle.seek(toOffset: source)
                while source < sourceEnd {
                    if isCancelled() { throw CancellationError() }
                    let copied = try autoreleasepool { () throws -> Int in
                        let want = Int(min(4 * 1024 * 1024, sourceEnd - source))
                        guard let chunk = try handle.read(upToCount: want), !chunk.isEmpty else {
                            throw PSPISOError.damaged
                        }
                        try output.write(contentsOf: chunk)
                        return chunk.count
                    }
                    source += UInt64(copied)
                    position += UInt64(copied)
                    progress(Double(source) / Double(storedEnd))
                }
                number = end
            } else {
                // A changed or new block. The image's last block holds only
                // what's left of the image.
                let valid = min(UInt64(blockSize), length - UInt64(number) * UInt64(blockSize))
                let block = (changes[number] ?? Data(count: blockSize)).prefix(Int(valid))
                // Stored as it is unless deflating it saves room, counting the
                // padding up to where the next block can start.
                var stored = block
                var flag = CSOImage.plainFlag
                if let packed = CSOImage.deflate(block), aligned(UInt64(packed.count)) < UInt64(block.count) {
                    stored = packed
                    flag = 0
                }
                newTable.append(try entry(for: position) | flag)
                stored.append(Data(count: Int(aligned(UInt64(stored.count))) - stored.count))
                try output.write(contentsOf: stored)
                position += UInt64(stored.count)
                number += 1
            }
        }
        newTable.append(try entry(for: position))

        var front = header
        withUnsafeBytes(of: length.littleEndian) { front.replaceSubrange(8..<16, with: $0) }
        front.append(newTable.map(\.littleEndian).withUnsafeBufferPointer { Data(buffer: $0) })
        try output.seek(toOffset: 0)
        try output.write(contentsOf: front)
        try output.synchronize()
        progress(1)
    }

    // MARK: Compression

    // CSO blocks are raw DEFLATE streams (RFC 1951), which is what the
    // Compression framework calls ZLIB.

    // As much of `input` unpacked as fits in `capacity` bytes; empty if it
    // isn't a valid stream.
    private static func inflate(_ input: Data, upTo capacity: Int) -> Data {
        var output = Data(count: capacity)
        let count = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            input.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let to = destination.bindMemory(to: UInt8.self).baseAddress,
                      let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(to, capacity, from, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        return output.prefix(count)
    }

    // `input` packed, or nil if that wouldn't make it any smaller.
    private static func deflate(_ input: Data) -> Data? {
        var output = Data(count: input.count)
        let count = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            input.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let to = destination.bindMemory(to: UInt8.self).baseAddress,
                      let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(to, input.count, from, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        return count > 0 ? output.prefix(count) : nil
    }
}
