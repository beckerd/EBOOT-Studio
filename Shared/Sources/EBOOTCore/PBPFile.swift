//
//  PBPFile.swift
//  EBOOT Studio
//

import Foundation

// PBP container used by PSP EBOOT files. The header is 40 bytes: a 4-byte magic
// "\0PBP", a 4-byte version, followed by eight little-endian UInt32 offsets to
// each named section. Empty sections have zero size (their offset equals the
// next section's offset, or EOF for the last one).
struct PBPFile: Equatable {
    static let magic = Data([0x00, 0x50, 0x42, 0x50])
    static let headerSize = 0x28
    static let sectionNames = [
        "PARAM.SFO",
        "ICON0.PNG",
        "ICON1.PMF",
        "PIC0.PNG",
        "PIC1.PNG",
        "SND0.AT3",
        "DATA.PSP",
        "DATA.PSAR",
    ]

    var version: UInt32
    private var headerPadding: Data
    var sections: [String: Data]

    init(url: URL) throws {
        let data = try Data(contentsOf: url)
        try self.init(data: data)
    }

    init(data: Data) throws {
        guard data.count >= PBPFile.headerSize else {
            throw PBPError.invalidHeader("File is too small to be a PBP.")
        }
        guard data.prefix(4) == PBPFile.magic else {
            throw PBPError.invalidHeader("File does not start with PBP magic bytes.")
        }

        self.version = data.readUInt32LE(at: 4)

        // Equal offsets describe an empty section. A backwards offset or
        // one outside the payload would silently drop data on the next save.
        var offsets = [Int]()
        for (index, name) in Self.sectionNames.enumerated() {
            let offset = Int(data.readUInt32LE(at: 8 + index * 4))
            guard offset >= (offsets.last ?? Self.headerSize), offset <= data.count else {
                throw PBPError.invalidHeader("The PBP has an invalid offset for \(name). The file may be incomplete.")
            }
            offsets.append(offset)
        }
        offsets.append(data.count)
        headerPadding = data.subdata(in: data.startIndex + Self.headerSize..<data.startIndex + offsets[0])
        var parsed: [String: Data] = [:]
        for (index, name) in Self.sectionNames.enumerated() {
            let start = data.startIndex + offsets[index]
            let end = data.startIndex + offsets[index + 1]
            parsed[name] = data.subdata(in: start..<end)
        }
        self.sections = parsed
    }

    // One flag per disc, in disc order. Hide the status when a PSAR is
    // unrelated, truncated, encrypted or otherwise unrecognizable.
    var popsProfiles: [Bool]? {
        guard let psar = sections["DATA.PSAR"] else { return nil }
        var offsets = [Int]()
        if psar.starts(with: "PSTITLEIMG000000".utf8) {
            guard psar.count >= 0x214 else { return nil }
            for slot in 0..<5 {
                let offset = Int(psar.readUInt32LE(at: 0x200 + slot * 4))
                if offset == 0 { continue }
                guard slot == offsets.count, offset >= 0x400, offset > (offsets.last ?? 0),
                      offset < psar.count else { return nil }
                offsets.append(offset)
            }
            guard !offsets.isEmpty else { return nil }
        } else {
            offsets.append(0)
        }

        var result = [Bool]()
        offsets.append(psar.count)
        for (start, end) in zip(offsets, offsets.dropFirst()) {
            let base = psar.startIndex + start
            let header = psar[base..<base + min(0xc00, end - start)]
            guard let present = Self.hasPOPSProfile(in: header) else { return nil }
            result.append(present)
        }
        return result
    }

    private static func hasPOPSProfile(in header: Data) -> Bool? {
        guard header.starts(with: "PSISOIMG0000".utf8) else { return nil }
        let profile = header.dropFirst(0x420)
        if profile.count >= 140, profile.starts(with: [0x60, 0, 7, 6, 0, 0, 6, 6]) { return true }
        guard profile.count >= 272 else { return nil }
        if profile.starts(with: [0x70, 0, 7, 6, 0, 0, 6, 6]) { return true }
        if profile.prefix(272).allSatisfy({ $0 == 0 }) { return false }

        // A custom .pspconfig may lack a known signature. Only count an
        // opaque block when the disc ID, surrounding padding and data offset
        // match the layout the converter writes.
        let block = header.dropFirst(0x400).prefix(0x400)
        guard header.count >= 0xc00, header.readUInt32LE(at: 0xbfc) == 0x100000,
              block[block.startIndex] == 0x5f, block[block.startIndex + 5] == 0x5f,
              block.dropFirst(11).prefix(0x20 - 11).allSatisfy({ $0 == 0 }),
              block.dropFirst(0x20 + 272).allSatisfy({ $0 == 0 }) else { return nil }
        return true
    }

    // Stream the sections directly to the draft without allocating a second
    // copy of the entire game. Only the section starts are 32-bit fields.
    func serializedParts() throws -> [Data] {
        var header = PBPFile.magic
        header.appendUInt32LE(version)
        var offset = PBPFile.headerSize + headerPadding.count
        let parts = PBPFile.sectionNames.map { sections[$0] ?? Data() }
        for part in parts {
            guard let start = UInt32(exactly: offset) else {
                throw PBPError.invalidHeader("The edited game is too large for PBP section offsets.")
            }
            header.appendUInt32LE(start)
            offset += part.count
        }
        return [header, headerPadding] + parts
    }
}

enum PBPError: LocalizedError {
    case invalidHeader(String)
    case notAPNG
    case dimensionMismatch(expectedWidth: Int, expectedHeight: Int, gotWidth: Int, gotHeight: Int)
    case notAPMF
    case wrongVideoSize(width: Int, height: Int)
    case notAnAT3

    var errorDescription: String? {
        switch self {
        case .invalidHeader(let message):
            return message
        case .notAPNG:
            return "The dropped file is not a PNG image."
        case .dimensionMismatch(let ew, let eh, let gw, let gh):
            return "Replacement image must be \(ew)×\(eh) pixels, but this one is \(gw)×\(gh)."
        case .notAPMF:
            return "The file is incomplete or isn't a PMF video."
        case .wrongVideoSize(let width, let height):
            return "An animated icon must be 144×80 pixels, but this video is \(width)×\(height)."
        case .notAnAT3:
            return "The file is incomplete or isn't ATRAC3 audio (.at3)."
        }
    }
}

// PNG header parsing: signature is 8 bytes, followed by the IHDR chunk that
// stores width and height as big-endian UInt32 at bytes 16 and 20.
nonisolated enum PNGInspector {
    static let signature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    static func isPNG(_ data: Data) -> Bool {
        return data.count >= 8 && data.prefix(8) == signature
    }

    static func dimensions(_ data: Data) -> (width: Int, height: Int)? {
        guard data.count >= 33, isPNG(data), data.readUInt32BE(at: 8) == 13,
              data.readUInt32BE(at: 12) == 0x49484452 else { return nil } // IHDR
        let width = data.readUInt32BE(at: 16)
        let height = data.readUInt32BE(at: 20)
        // Both editors can replace damaged artwork using the slot's default size.
        guard (1...4096).contains(width), (1...4096).contains(height) else { return nil }
        return (Int(width), Int(height))
    }
}

// A PMF is Sony's PSMF container: a header, then the video stream. The header
// holds the first and last timestamps, as six-byte big-endian counts of a
// 90 kHz clock at 0x54 and 0x5A, and the number of streams at 0x80. Each
// stream has a 16-byte entry from 0x82 on. A video stream's ID is 0xE0 or
// above, and bytes 12 and 13 of its entry give its width and height in units
// of 16 pixels.
nonisolated enum PMFInspector {
    static let signature = Data("PSMF".utf8)

    static func isPMF(_ data: Data) -> Bool {
        return data.count >= 0x82 && data.prefix(4) == signature
    }

    // Check the complete file before replacing an icon. Bytes 8–15 give the
    // offset and length of the MPEG stream, stored in 2048-byte packs.
    static func isComplete(_ data: Data) -> Bool {
        guard isPMF(data) else { return false }
        let offset = Int(data.readUInt32BE(at: 8))
        let length = Int(data.readUInt32BE(at: 12))
        return offset >= 0x82 + streamCount(in: data) * 16
            && length >= 2048 && offset + length <= data.count
            && data.readUInt32BE(at: offset) == 0x000001BA
            && dimensions(data) != nil
    }

    private static func streamCount(in data: Data) -> Int {
        Int(data[data.startIndex + 0x80]) << 8 | Int(data[data.startIndex + 0x81])
    }

    static func dimensions(_ data: Data) -> (width: Int, height: Int)? {
        guard isPMF(data) else { return nil }
        for index in 0..<streamCount(in: data) {
            let entry = data.startIndex + 0x82 + index * 16
            guard entry + 16 <= data.endIndex else { return nil }
            if data[entry] & 0xF0 == 0xE0 {
                return (Int(data[entry + 12]) * 16, Int(data[entry + 13]) * 16)
            }
        }
        return nil
    }

    // Seconds of video, from the low four bytes of each timestamp.
    static func duration(_ data: Data) -> TimeInterval? {
        guard isPMF(data) else { return nil }
        let first = data.readUInt32BE(at: 0x56)
        let last = data.readUInt32BE(at: 0x5C)
        guard last > first else { return nil }
        return TimeInterval(last - first) / 90_000
    }
}

// SND0.AT3 is a RIFF WAVE file whose "fmt " chunk names one of Sony's two
// codecs: ATRAC3 by the format tag 0x0270, ATRAC3plus by the "extensible" tag
// 0xFFFE with ATRAC3plus's identifier after it. A "fact" chunk counts the
// samples.
nonisolated enum AT3Inspector {
    private static let atrac3plus = Data([
        0xBF, 0xAA, 0x23, 0xE9, 0x58, 0xCB, 0x71, 0x44, 0xA1, 0x19, 0xFF, 0xFA, 0x01, 0xE4, 0xCE, 0x62,
    ])

    // The type check also runs on a short prefix of a potentially large file.
    static func info(_ data: Data) -> (codec: String, duration: TimeInterval?)? {
        guard let sound = parse(data, requirePayload: false) else { return nil }
        return (sound.codec, sound.duration)
    }

    // A complete import needs the declared RIFF and audio data in full.
    static func isComplete(_ data: Data) -> Bool {
        parse(data, requirePayload: true) != nil
    }

    struct Sound {
        let codec: String
        let duration: TimeInterval?
        let channels: Int
        let rate: Int
        let frameSize: Int
        let extra: Data?
        let offset: Int
        let length: Int
        let samples: Int?
        let firstSample: Int
    }

    static func parse(_ data: Data, requirePayload: Bool = true) -> Sound? {
        guard data.count >= 12, data.prefix(4) == Data("RIFF".utf8),
              data.subdata(in: data.startIndex + 8..<data.startIndex + 12) == Data("WAVE".utf8) else { return nil }
        let riffEnd = 8 + Int(data.readUInt32LE(at: 4))
        if requirePayload && riffEnd > data.count { return nil }
        let limit = requirePayload ? riffEnd : data.count
        var codec: String?
        var channels = 0
        var firstSample = 0
        var soundOffset = 0
        var extra: Data?
        var sampleRate = 0
        var bytesPerSecond = 0
        var frameSize = 0
        var samples: Int?
        var soundSize: Int?

        var position = 12
        while position + 8 <= limit {
            let start = data.startIndex + position
            let name = data.subdata(in: start..<start + 4)
            let size = Int(data.readUInt32LE(at: position + 4))
            let body = position + 8
            if name == Data("fmt ".utf8), size >= 16, body + size <= limit {
                channels = Int(data.readUInt16LE(at: body + 2))
                sampleRate = Int(data.readUInt32LE(at: body + 4))
                bytesPerSecond = Int(data.readUInt32LE(at: body + 8))
                frameSize = Int(data.readUInt16LE(at: body + 12))
                switch data.readUInt16LE(at: body) {
                case 0x0270:
                    codec = "ATRAC3"
                    if size >= 32, data.readUInt16LE(at: body + 16) == 14 {
                        extra = data.subdata(in: data.startIndex + body + 18..<data.startIndex + body + 32)
                    }
                case 0xFFFE where size >= 40
                    && data.subdata(in: data.startIndex + body + 24..<data.startIndex + body + 40) == atrac3plus:
                    codec = "ATRAC3plus"
                default:
                    return nil
                }
            } else if name == Data("fact".utf8), size >= 4, body + 4 <= limit {
                samples = Int(data.readUInt32LE(at: body))
                if size >= 8, body + 8 <= limit { firstSample = Int(data.readUInt32LE(at: body + 4)) }
            } else if name == Data("data".utf8) {
                if requirePayload && body + size > limit { return nil }
                soundOffset = body
                soundSize = min(size, limit - body)
                break
            }
            // Chunks start on even offsets.
            position = body + size + size % 2
        }

        guard let codec else { return nil }
        if requirePayload {
            guard let soundSize, soundSize > 0, (8...2048).contains(frameSize),
                  (1...2).contains(channels), codec != "ATRAC3" || extra != nil,
                  soundSize % frameSize == 0, sampleRate > 0 else { return nil }
        }
        var duration: TimeInterval?
        if let samples, sampleRate > 0 {
            duration = TimeInterval(samples) / TimeInterval(sampleRate)
        } else if let soundSize, bytesPerSecond > 0 {
            duration = TimeInterval(soundSize) / TimeInterval(bytesPerSecond)
        }
        return Sound(codec: codec, duration: duration, channels: channels, rate: sampleRate,
                     frameSize: frameSize, extra: extra, offset: soundOffset, length: soundSize ?? 0,
                     samples: samples, firstSample: firstSample)
    }
}

nonisolated extension Data {
    func readUInt16LE(at offset: Int) -> UInt16 {
        let base = startIndex.advanced(by: offset)
        return UInt16(self[base]) | (UInt16(self[base + 1]) << 8)
    }

    func readUInt32LE(at offset: Int) -> UInt32 {
        let base = startIndex.advanced(by: offset)
        return UInt32(self[base])
            | (UInt32(self[base + 1]) << 8)
            | (UInt32(self[base + 2]) << 16)
            | (UInt32(self[base + 3]) << 24)
    }

    func readUInt32BE(at offset: Int) -> UInt32 {
        let base = startIndex.advanced(by: offset)
        return (UInt32(self[base]) << 24)
            | (UInt32(self[base + 1]) << 16)
            | (UInt32(self[base + 2]) << 8)
            | UInt32(self[base + 3])
    }

    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}

// PARAM.SFO is a small key/value container used by PSP/PS3. Header is 20 bytes:
// magic "\0PSF", version, key-table offset, data-table offset, entry count.
// Each entry in the index table is 16 bytes and points into both tables.
struct ParamSFO: Equatable {
    static let magic = Data([0x00, 0x50, 0x53, 0x46])
    static let headerSize = 20
    static let indexEntrySize = 16

    // Common format codes stored in the index table.
    static let formatUTF8Special: UInt16 = 0x0004  // UTF-8, not null-terminated
    static let formatUTF8: UInt16 = 0x0204         // UTF-8, null-terminated
    static let formatInt32: UInt16 = 0x0404        // little-endian UInt32

    struct Entry: Equatable {
        var key: String
        var format: UInt16
        var data: Data
        var maxLength: Int
    }

    var version: UInt32
    var entries: [Entry]

    init(version: UInt32, entries: [Entry]) {
        self.version = version
        self.entries = entries
    }

    init(data: Data) throws {
        guard data.count >= ParamSFO.headerSize else {
            throw PBPError.invalidHeader("PARAM.SFO is too small.")
        }
        guard data.prefix(4) == ParamSFO.magic else {
            throw PBPError.invalidHeader("PARAM.SFO magic bytes are missing.")
        }

        self.version = data.readUInt32LE(at: 4)
        let keyTableStart = Int(data.readUInt32LE(at: 8))
        let dataTableStart = Int(data.readUInt32LE(at: 12))
        let count = Int(data.readUInt32LE(at: 16))

        // Check the entire index before using its count to reserve memory.
        guard ParamSFO.headerSize + count * ParamSFO.indexEntrySize <= keyTableStart,
              keyTableStart <= dataTableStart, dataTableStart <= data.count else {
            throw PBPError.invalidHeader("PARAM.SFO has invalid table offsets.")
        }
        let keys = data.dropFirst(keyTableStart).prefix(dataTableStart - keyTableStart)
        var keyBytes = 0
        var remaining = data.count - dataTableStart
        var parsed: [Entry] = []
        parsed.reserveCapacity(count)

        for i in 0..<count {
            let indexOffset = ParamSFO.headerSize + i * ParamSFO.indexEntrySize
            let keyOffset = Int(data.readUInt16LE(at: indexOffset))
            let format = data.readUInt16LE(at: indexOffset + 2)
            let dataLen = Int(data.readUInt32LE(at: indexOffset + 4))
            let dataMaxLen = Int(data.readUInt32LE(at: indexOffset + 8))
            let dataOffset = Int(data.readUInt32LE(at: indexOffset + 12))

            let name = keys.dropFirst(keyOffset)
            guard keyBytes <= UInt16.max, let keyEnd = name.firstIndex(of: 0), keyEnd > name.startIndex,
                  let key = String(bytes: name[..<keyEnd], encoding: .utf8) else {
                throw PBPError.invalidHeader("PARAM.SFO contains an invalid key.")
            }
            keyBytes += key.utf8.count + 1

            // Saving a renamed game restores the padding for every entry.
            // Never allocate more space than the data table can hold, apart
            // from a little padding that can be missing at its end.
            let dataAbsolute = dataTableStart + dataOffset
            let space = min(dataMaxLen, data.count - dataAbsolute)
            guard dataLen <= space, space <= remaining, dataMaxLen - space < 1024 else {
                throw PBPError.invalidHeader("PARAM.SFO data offset out of bounds.")
            }
            remaining -= space
            let start = data.startIndex.advanced(by: dataAbsolute)
            let end = data.startIndex.advanced(by: dataAbsolute + dataLen)
            let entryData = data.subdata(in: start..<end)

            parsed.append(Entry(key: key, format: format, data: entryData, maxLength: dataMaxLen))
        }
        self.entries = parsed
    }

    func serialize() -> Data {
        let indexTableSize = entries.count * ParamSFO.indexEntrySize

        var keyTable = Data()
        var keyOffsets: [Int] = []
        for entry in entries {
            keyOffsets.append(keyTable.count)
            if let bytes = entry.key.data(using: .utf8) {
                keyTable.append(bytes)
            }
            keyTable.append(0)
        }
        while keyTable.count % 4 != 0 { keyTable.append(0) }

        let keyTableStart = ParamSFO.headerSize + indexTableSize
        let dataTableStart = keyTableStart + keyTable.count

        var dataTable = Data()
        var dataOffsets: [Int] = []
        for entry in entries {
            dataOffsets.append(dataTable.count)
            dataTable.append(entry.data)
            let padding = max(0, entry.maxLength - entry.data.count)
            if padding > 0 {
                dataTable.append(Data(repeating: 0, count: padding))
            }
        }

        var output = Data()
        output.reserveCapacity(dataTableStart + dataTable.count)
        output.append(ParamSFO.magic)
        output.appendUInt32LE(version)
        output.appendUInt32LE(UInt32(keyTableStart))
        output.appendUInt32LE(UInt32(dataTableStart))
        output.appendUInt32LE(UInt32(entries.count))

        for i in 0..<entries.count {
            output.appendUInt16LE(UInt16(keyOffsets[i]))
            output.appendUInt16LE(entries[i].format)
            output.appendUInt32LE(UInt32(entries[i].data.count))
            output.appendUInt32LE(UInt32(entries[i].maxLength))
            output.appendUInt32LE(UInt32(dataOffsets[i]))
        }
        output.append(keyTable)
        output.append(dataTable)
        return output
    }

    func string(forKey key: String) -> String? {
        guard let entry = entries.first(where: { $0.key == key }) else { return nil }
        // Trim trailing NULs for both null-terminated and special UTF-8 formats.
        var bytes = [UInt8](entry.data)
        while bytes.last == 0 { bytes.removeLast() }
        return String(bytes: bytes, encoding: .utf8)
    }

    mutating func setString(_ value: String, forKey key: String) {
        guard let index = entries.firstIndex(where: { $0.key == key }) else { return }
        var entry = entries[index]
        var encoded = value.data(using: .utf8) ?? Data()
        // Format 0x0204 stores a null terminator; 0x0004 does not.
        if entry.format != ParamSFO.formatUTF8Special {
            encoded.append(0)
        }
        // Grow the padded slot if the new value doesn't fit; round up to 4 bytes.
        if encoded.count > entry.maxLength {
            entry.maxLength = ((encoded.count + 3) / 4) * 4
        }
        entry.data = encoded
        entries[index] = entry
    }
}
