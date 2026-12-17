//
//  PSXDiscID.swift
//  EBOOT Studio
//

import Foundation

// Inspect the first data track after ECM decoding. The disc's serial comes
// from its boot executable, never from a filename or an arbitrary string
// elsewhere on the disc. Unrecognized layouts leave the manual ID available.
nonisolated struct PSXDiscID {
    private let file: FileHandle
    private let sectorSize: Int
    private let payloadOffset: Int
    private let sectorCount: UInt64
    private static let blockSize = 2048

    static func detect(in imageURL: URL) -> String? {
        guard imageURL.isFileURL, let file = try? FileHandle(forReadingFrom: imageURL) else { return nil }
        defer { try? file.close() }
        guard let length = try? file.seekToEnd() else { return nil }

        // MODE2/2352 includes an eight-byte XA subheader after the raw
        // sector header. MODE1/2352 and cooked ISOs have shorter headers.
        for (size, offset) in [(2352, 24), (2352, 16), (2048, 0)] {
            let disc = PSXDiscID(file: file, sectorSize: size, payloadOffset: offset,
                                 sectorCount: length / UInt64(size))
            if let id = try? disc.bootID() { return id }
        }
        return nil
    }

    private func block(_ sector: UInt64) throws -> Data? {
        guard sector < sectorCount else { return nil }
        try file.seek(toOffset: sector * UInt64(sectorSize) + UInt64(payloadOffset))
        guard let bytes = try file.read(upToCount: Self.blockSize), bytes.count == Self.blockSize else { return nil }
        return bytes
    }

    // Read only ordinary, contiguous ISO 9660 extents. Both the directory
    // and SYSTEM.CNF can span sectors with raw header and parity bytes.
    private func contents(of record: Data, limit: Int) throws -> Data? {
        let first = UInt64(record.readUInt32LE(at: 2))
        let size = Int(record.readUInt32LE(at: 10))
        guard record[1] == 0, record[25] & 0x80 == 0, record[26] == 0, record[27] == 0,
              size > 0, size <= limit else { return nil }
        let count = UInt64((size + Self.blockSize - 1) / Self.blockSize)
        guard first >= 16, first + count <= sectorCount else { return nil }
        var data = Data(capacity: size)
        for sector in first..<(first + count) {
            guard let bytes = try block(sector) else { return nil }
            data.append(bytes.prefix(size - data.count))
        }
        return data
    }

    private func bootID() throws -> String? {
        for sector in 16..<48 {
            guard let descriptor = try block(UInt64(sector)),
                  descriptor[1..<6].elementsEqual("CD001".utf8),
                  descriptor[6] == 1, descriptor[0] != 255 else { return nil }
            guard descriptor[0] == 1 else { continue }
            guard descriptor.readUInt16LE(at: 128) == Self.blockSize else { return nil }
            let root = descriptor.subdata(in: 156..<190)
            guard root[0] == 34, root[25] & 2 != 0,
                  let directory = try contents(of: root, limit: 1024 * 1024),
                  let record = Self.systemFile(in: directory),
                  let config = try contents(of: record, limit: 32 * 1024) else { return nil }
            return Self.serial(in: config)
        }
        return nil
    }

    private static func systemFile(in directory: Data) -> Data? {
        var result: Data?
        var offset = 0
        while offset < directory.count {
            let length = Int(directory[offset])
            let nextSector = (offset / blockSize + 1) * blockSize
            if length == 0 {
                offset = nextSector
                continue
            }
            guard length >= 34, offset + length <= min(nextSector, directory.count) else { return nil }
            let nameLength = Int(directory[offset + 32])
            guard nameLength > 0, 33 + nameLength <= length else { return nil }
            let start = offset + 33
            let name = String(decoding: directory[start..<start + nameLength], as: UTF8.self).uppercased()
            if name == "SYSTEM.CNF;1" || name == "SYSTEM.CNF" {
                guard result == nil, directory[offset + 25] & 2 == 0 else { return nil }
                result = directory.subdata(in: offset..<offset + length)
            }
            offset += length
        }
        return result
    }

    private static func serial(in config: Data) -> String? {
        let text = String(decoding: config.prefix { $0 != 0 }, as: UTF8.self)
        var id: String?
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).uppercased() == "BOOT" else {
                continue
            }
            // Accept a directory prefix, but require a single BOOT entry
            // with an exact executable name.
            guard id == nil, parts[1].utf8.count <= 512, parts[1].utf8.allSatisfy({ $0 < 128 }) else { return nil }
            let path = parts[1].trimmingCharacters(in: .whitespaces).uppercased()
            let executable = #/CDROM:[\\/]*(?:[A-Z0-9_.-]+[\\/]+)*([A-Z]{4})_([0-9]{3})\.([0-9]{2})(?:;1)?/#
            guard let match = path.wholeMatch(of: executable) else { return nil }
            id = "\(match.1)\(match.2)\(match.3)"
        }
        return id
    }
}
