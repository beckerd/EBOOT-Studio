//
//  SubchannelReader.swift
//  EBOOT Studio
//

import Foundation

enum SubchannelReader {
    // POPS regenerates ordinary track positions from the TOC. The table in
    // the disc header contains only overrides, keyed by zero-based sector.
    // See pop-fe's generate_subchannels and popstation's PSISO writer.
    static func table(from url: URL, imageBytes: Int, toc: Data, disc: Int,
                      isCancelled: () -> Bool) throws -> Data {
        let sectors = imageBytes / 2352
        let invalid = PSXConversionError.invalidSubchannel(disc: disc)
        guard imageBytes.isMultiple(of: 2352), (1...449850).contains(sectors) else { throw invalid }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let length = try input.seekToEnd()
        // A Q-only file can also be divisible by 96. Match against the actual
        // sector count after ECM expansion, before rounding to 16-sector blocks.
        guard let stride = [96, 16, 12].first(where: { length == UInt64($0 * sectors) }) else {
            throw PSXConversionError.subchannelMismatch(disc: disc, sectors: sectors)
        }
        try input.seek(toOffset: 0)
        guard let data = try input.read(upToCount: Int(length)), data.count == length else { throw invalid }

        let tracks = trackStarts(toc)
        guard tracks.first?.start == 0 else { throw invalid }
        let qOffset = stride == 96 ? 12 : 0
        return try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            // Some compact Q/PQ images omit the CRC throughout the file.
            let hasCRC = stride == 96 || (0..<sectors).contains { sector in
                let q = sector * stride
                return bytes[q + 10] != 0 || bytes[q + 11] != 0
            }
            var table = Data()
            var track = 0
            var lastPosition: Int?
            var aligned = false
            for lba in 0..<sectors {
                if lba.isMultiple(of: 1024), isCancelled() { throw CancellationError() }
                while track + 1 < tracks.count, tracks[track + 1].start <= lba { track += 1 }
                let q = lba * stride + qOffset
                if !hasCRC || validCRC(bytes, at: q) {
                    // ADR 2 and 3 carry catalog or recording IDs, not positions.
                    let adr = bytes[q] & 15
                    if adr == 2 || adr == 3 { continue }
                    guard adr == 1, bytes[q + 6] == 0,
                          bytes[q + 1] > 0, isBCD(bytes[q + 1]), isBCD(bytes[q + 2]),
                          validTime(bytes, at: q + 3), validTime(bytes, at: q + 7) else { throw invalid }
                    lastPosition = q
                }
                // On a failed Q checksum the drive retains its last readable
                // position. Never copy corrupt time or track bytes into POPS.
                guard let position = lastPosition else { throw invalid }
                let ordinary = tracks[track]
                if bytes[position + 1] == ordinary.number, bytes[position + 2] == 1,
                   matches(bytes, at: position + 3, frames: lba - ordinary.start),
                   matches(bytes, at: position + 7, frames: lba + 150) {
                    aligned = true
                    continue
                }

                if table.isEmpty {
                    table.append(contentsOf: [255, 255, 255, 255, 0, 0, 0, 0, 255, 255, 255, 255])
                }
                table.appendUInt32LE(UInt32(lba))
                table.append(contentsOf: bytes[(position + 1)..<(position + 6)])
                table.append(contentsOf: bytes[(position + 7)..<(position + 10)])
            }
            guard aligned else { throw invalid }
            if !table.isEmpty { table.append(Data(repeating: 255, count: 12)) }
            return table
        }
    }

    private static func isBCD(_ value: UInt8) -> Bool {
        value >> 4 < 10 && value & 15 < 10
    }

    private static func validTime(_ bytes: UnsafeRawBufferPointer, at i: Int) -> Bool {
        isBCD(bytes[i]) && isBCD(bytes[i + 1]) && bytes[i + 1] < 0x60
            && isBCD(bytes[i + 2]) && bytes[i + 2] < 0x75
    }

    private static func trackStarts(_ toc: Data) -> [(number: UInt8, start: Int)] {
        var tracks: [(number: UInt8, start: Int)] = []
        func decimal(_ bcd: UInt8) -> Int { Int(bcd >> 4) * 10 + Int(bcd & 15) }
        for row in stride(from: 0, to: toc.count - 9, by: 10) {
            let number = toc[row + 2]
            guard (1...0x99).contains(number) else { continue }
            let seconds = decimal(toc[row + 7]) * 60 + decimal(toc[row + 8])
            tracks.append((number, seconds * 75 + decimal(toc[row + 9]) - 150))
        }
        return tracks.sorted { $0.start < $1.start }
    }

    private static func matches(_ bytes: UnsafeRawBufferPointer, at i: Int, frames: Int) -> Bool {
        func bcd(_ value: Int) -> UInt8 { UInt8(value / 10 * 16 + value % 10) }
        return bytes[i] == bcd(frames / 4500) && bytes[i + 1] == bcd(frames / 75 % 60)
            && bytes[i + 2] == bcd(frames % 75)
    }

    // CRC-16-CCITT over the first ten Q bytes, complemented, MSB first.
    private static let crcTable: [UInt16] = (0..<256).map { value in
        var remainder = UInt16(value) << 8
        for _ in 0..<8 {
            remainder = (remainder << 1) ^ (remainder & 0x8000 == 0 ? 0 : 0x1021)
        }
        return remainder
    }

    private static func validCRC(_ bytes: UnsafeRawBufferPointer, at start: Int) -> Bool {
        var crc: UInt16 = 0
        for i in start..<(start + 10) {
            crc = (crc << 8) ^ crcTable[Int(crc >> 8) ^ Int(bytes[i])]
        }
        return ~crc == UInt16(bytes[start + 10]) << 8 | UInt16(bytes[start + 11])
    }
}
