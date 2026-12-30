//
//  PMFWriter.swift
//  EBOOT Studio
//
//  Packages H.264 pictures as an animated icon (ICON1.PMF).
//

import Foundation

// Sony never published the PMF format, and the PSP is known to be pickier
// about it than ordinary players are. So nothing here is designed: every
// field copies what Sony's own authoring tool wrote into the animated icons
// of retail games. `IconVideoStream` reshapes the pictures of the Mac's
// encoder into the kind of H.264 stream found in those icons, and `PMFWriter`
// wraps the result the way they are wrapped.

nonisolated enum PMFError: LocalizedError {
    // The encoder wrote something the rest of this file has no rule for.
    case unexpectedStream
    case noPictures

    var errorDescription: String? {
        switch self {
        case .unexpectedStream:
            return "The video couldn't be converted: the encoder produced a stream the PSP's format can't hold."
        case .noPictures:
            return "The video has no pictures to make an icon from."
        }
    }
}

// MARK: - The container

nonisolated enum PMFWriter {
    // One coded picture with everything that travels with it, each part behind
    // a start code. `startsGroup` marks a picture that can be decoded without
    // the ones before it and carries the stream's settings.
    struct Picture {
        let data: Data
        let startsGroup: Bool
    }

    // Icons run at 29.97 pictures a second, timed on a 90 kHz clock.
    static let pictureTicks = 3003
    static let picturesPerSecond = 30000.0 / 1001.0
    // A group's index counts its pictures' delays in 7 bits, two per picture,
    // which is why Sony's groups stop at 59.
    static let longestGroup = 59

    private static let packSize = 2048
    private static let packHeaderSize = 14
    private static let firstTimestamp = 90_000
    // Sony stamps a picture with its time about every half second: the first
    // one to begin in a pack once 16 pictures have gone unstamped, and the
    // 18th regardless, cutting the pack short so that it opens the next.
    private static let stampAfter = 16
    private static let stampAtLatest = 18
    // The stream's nominal speed, in units of 50 bytes a second.
    private static let muxRate = 25_000
    // Each pack says when it leaves, on a 27 MHz clock. Sony's tool works as
    // if it were multiplexing live: packs can only go out in slots one pack
    // length apart, the first of them at this time, and a picture reaches the
    // multiplexer one second before it's due on screen, the wait its own
    // timing messages announce.
    private static let firstPackTime = 3_044_236
    private static let bufferTicks = 90_000
    // A slot's length in fifths of a tick: one is 44236.8 ticks long.
    private static let slotTime = packSize * 27_000_000 * 5 / (muxRate * 50)

    // The whole file for `pictures`. `bufferKiB` is the decoder buffer the
    // stream asks for, which goes with the bit rate its settings declare.
    static func file(_ pictures: [Picture], bufferKiB: Int = IconVideoStream.bufferKiB) throws -> Data {
        guard let first = pictures.first else { throw PMFError.noPictures }
        guard first.startsGroup else { throw PMFError.unexpectedStream }

        var stream = Data()
        var slot = -1

        var start = 0
        while start < pictures.count {
            var end = start + 1
            while end < pictures.count, !pictures[end].startsGroup { end += 1 }
            let group = Array(pictures[start..<end])
            guard group.count <= longestGroup else { throw PMFError.unexpectedStream }

            for pack in try packs(for: group, firstPicture: start, bufferKiB: bufferKiB) {
                // A full pack goes once the picture that fills it has come
                // in. One that's cut short waits for the picture after it,
                // whose arrival is what closes it.
                var completedBy = start + pack.lastPicture
                if pack.isCutShort, completedBy + 1 < pictures.count { completedBy += 1 }
                let arrival = firstTimestamp + (completedBy - 1) * pictureTicks - bufferTicks
                let wait = (arrival * 300 - firstPackTime) * 5
                slot = max(slot + 1, wait > 0 ? (wait + slotTime - 1) / slotTime : 0)
                stream.append(packHeader(time: firstPackTime + (slot * slotTime + 4) / 5))
                stream.append(pack.contents)
            }
            start = end
        }

        var file = header(streamSize: stream.count, pictureCount: pictures.count, bufferKiB: bufferKiB)
        file.append(stream)
        return file
    }

    // MARK: Packs

    private struct Pack {
        // Everything after the pack header.
        var contents: Data
        // Which of the group's pictures its last video byte belongs to.
        var lastPicture: Int
        // Whether it holds less video than it has room for.
        var isCutShort: Bool
    }

    // Lays one group of pictures out in packs. Its first pack also carries
    // the stream's system header and an index of the group.
    private static func packs(for group: [Picture], firstPicture: Int, bufferKiB: Int) throws -> [Pack] {
        var video = Data()
        var starts: [Int] = []
        for picture in group {
            // The index has 16 bits for a picture's size.
            guard !picture.data.isEmpty, picture.data.count <= 0xFFFF else { throw PMFError.unexpectedStream }
            starts.append(video.count)
            video.append(picture.data)
        }
        func ends(_ picture: Int) -> Int { starts[picture] + group[picture].data.count }

        let room = packSize - packHeaderSize
        let indexSize = 18 + 4 * group.count
        // Where each pack's video ends, to say which pack a picture ends in.
        var packEnds: [Int] = []
        var plans: [(range: Range<Int>, stamp: Int?, isFirst: Bool, isCutShort: Bool)] = []
        var position = 0
        var lastStamp = 0

        while position < video.count {
            let isFirst = plans.isEmpty
            var space = room - 9
            var stamp: Int?
            if isFirst {
                space -= systemHeader(bufferKiB: bufferKiB).count + 6 + indexSize
                // Both times and the buffer size.
                space -= 13
                stamp = 0
                guard space > 0 else { throw PMFError.unexpectedStream }
            } else if let next = starts.firstIndex(where: { $0 >= position }),
                      starts[next] < position + space - 10, next - lastStamp >= stampAfter {
                space -= 10
                stamp = next
            }
            if let stamp { lastStamp = stamp }

            var count = min(space, video.count - position)
            let overdue = lastStamp + stampAtLatest
            if overdue < group.count, starts[overdue] > position, starts[overdue] < position + count {
                count = starts[overdue] - position
            }
            plans.append((position..<position + count, stamp, isFirst, count < space))
            position += count
            packEnds.append(position)
        }

        return plans.map { plan in
            var contents = Data(capacity: room)
            var headerFields = Data()
            var flags: UInt8 = 0
            if let stamp = plan.stamp {
                let shown = firstTimestamp + (firstPicture + stamp) * pictureTicks
                flags |= 0xC0
                headerFields.append(timestamp(shown, marker: 3))
                headerFields.append(timestamp(shown - pictureTicks, marker: 1))
            }
            if plan.isFirst {
                contents.append(systemHeader(bufferKiB: bufferKiB))
                contents.append(index(of: group, packEnds: packEnds, pictureEnds: ends))
                flags |= 0x01
                headerFields.append(contentsOf: [0x1E, 0x60 | UInt8(bufferKiB >> 8), UInt8(bufferKiB & 0xFF)])
            }

            // What's left of the pack goes to a padding packet, or into the
            // video packet's own header when there's no room for one.
            var spare = room - contents.count - 9 - headerFields.count - plan.range.count
            if spare < 6 {
                headerFields.append(Data(repeating: 0xFF, count: spare))
                spare = 0
            }
            contents.append(contentsOf: [0, 0, 1, 0xE0])
            contents.append(bigEndian16(3 + headerFields.count + plan.range.count))
            contents.append(contentsOf: [0x81, flags, UInt8(headerFields.count)])
            contents.append(headerFields)
            contents.append(video[plan.range])
            if spare > 0 {
                contents.append(contentsOf: [0, 0, 1, 0xBE])
                contents.append(bigEndian16(spare - 6))
                contents.append(Data(repeating: 0xFF, count: spare - 6))
            }

            let last = starts.lastIndex(where: { $0 < plan.range.upperBound }) ?? 0
            return Pack(contents: contents, lastPicture: last, isCutShort: plan.isCutShort)
        }
    }

    // The group's index, a private packet ahead of its video: which pack each
    // of the first four pictures ends in, then every picture's size.
    private static func index(of group: [Picture], packEnds: [Int], pictureEnds: (Int) -> Int) -> Data {
        var body = Data([0x01, 0xE0])
        for slot in 0..<4 {
            let end = pictureEnds(min(slot, group.count - 1))
            body.append(bigEndian16(packEnds.firstIndex(where: { $0 >= end }) ?? 0))
        }
        body.append(contentsOf: [0, 0, 0, 0])
        body.append(bigEndian16(2 + 4 * group.count))
        body.append(bigEndian16(group.count))
        for (number, picture) in group.enumerated() {
            // Every picture but the last is flagged as having one after it.
            body.append(bigEndian16(number + 1 < group.count ? 0x0080 : 0))
            body.append(bigEndian16(picture.data.count))
        }
        var packet = Data([0, 0, 1, 0xBF])
        packet.append(bigEndian16(body.count))
        packet.append(body)
        return packet
    }

    private static func systemHeader(bufferKiB: Int) -> Data {
        Data([0x00, 0x00, 0x01, 0xBB, 0x00, 0x0C, 0x80, 0xC3, 0x51, 0x80, 0xF0, 0x7F,
              0xB9, 0xE0 | UInt8(bufferKiB >> 8), UInt8(bufferKiB & 0xFF), 0xBD, 0xE0, 0x08])
    }

    private static func packHeader(time: Int) -> Data {
        let base = time / 300
        let fraction = time % 300
        let rate = muxRate << 2 | 3
        // The time's 33 bits and its 9-bit fraction, with marker bits between.
        let fields: [Int] = [
            0x44 | (base >> 30 & 7) << 3 | (base >> 28 & 3),
            base >> 20,
            0x04 | (base >> 15 & 0x1F) << 3 | (base >> 13 & 3),
            base >> 5,
            0x04 | (base & 0x1F) << 3 | (fraction >> 7 & 3),
            (fraction & 0x7F) << 1 | 1,
            rate >> 16, rate >> 8, rate,
            0xF8,
        ]
        return Data([0x00, 0x00, 0x01, 0xBA]) + Data(fields.map { UInt8($0 & 0xFF) })
    }

    // A time in the five bytes a packet header gives it.
    private static func timestamp(_ ticks: Int, marker: Int) -> Data {
        let fields: [Int] = [
            marker << 4 | (ticks >> 30 & 7) << 1 | 1,
            ticks >> 22,
            (ticks >> 15 & 0x7F) << 1 | 1,
            ticks >> 7,
            (ticks & 0x7F) << 1 | 1,
        ]
        return Data(fields.map { UInt8($0 & 0xFF) })
    }

    // MARK: Header

    private static func header(streamSize: Int, pictureCount: Int, bufferKiB: Int) -> Data {
        let end = firstTimestamp + pictureCount * pictureTicks
        func sixBytes(_ value: Int) -> Data { Data((0..<6).map { UInt8(value >> (40 - 8 * $0) & 0xFF) }) }

        var table = Data()
        table.append(bigEndian32(0x3E))
        table.append(sixBytes(firstTimestamp))
        table.append(sixBytes(end))
        table.append(bigEndian32(muxRate))
        table.append(bigEndian32(90_000))
        table.append(contentsOf: [0x01, 0x01])
        table.append(bigEndian32(0x24))
        table.append(sixBytes(firstTimestamp))
        table.append(sixBytes(end))
        table.append(bigEndian16(1))
        table.append(bigEndian32(0x12))
        // One stream, the video. It has no seek table, as in Sony's icons
        // that have no sound.
        table.append(bigEndian16(1))
        table.append(contentsOf: [0xE0, 0x00, 0x20 | UInt8(bufferKiB >> 8), UInt8(bufferKiB & 0xFF)])
        table.append(Data(count: 8))
        table.append(contentsOf: [UInt8(IconVideoStream.width / 16), UInt8(IconVideoStream.height / 16), 0, 0])

        var header = Data(count: packSize)
        header.replaceSubrange(0..<8, with: Data("PSMF0014".utf8))
        header.replaceSubrange(8..<12, with: bigEndian32(packSize))
        header.replaceSubrange(12..<16, with: bigEndian32(streamSize))
        header.replaceSubrange(0x50..<0x50 + table.count, with: table)
        return header
    }

    private static func bigEndian16(_ value: Int) -> Data {
        Data([UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }

    private static func bigEndian32(_ value: Int) -> Data {
        Data([UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }
}

nonisolated extension PMFWriter {
    // The PMF for a whole H.264 stream, as encoders such as x264 write one:
    // the settings, then each picture as a single slice.
    static func file(fromStream stream: Data) throws -> Data {
        let units = NAL.units(in: stream)
        func first(_ type: UInt8) -> Data? { units.first { $0[$0.startIndex] & 0x1F == type } }
        guard let sequence = first(7), let settings = first(8) else { throw PMFError.unexpectedStream }
        var video = try IconVideoStream(sequence: sequence, picture: settings)
        let slices = units.filter { [1, 5].contains($0[$0.startIndex] & 0x1F) }
        guard !slices.isEmpty else { throw PMFError.noPictures }
        return try file(try slices.map { try video.picture([$0]) })
    }
}

// MARK: - The video stream

// Sony's icons all hold the same kind of H.264: Main profile at level 2.1,
// one slice a picture, each picture predicted from the one before only,
// shown in the order they're coded, and announced by a delimiter and timing
// messages. The Mac's software encoder can be set to code its pictures the
// same way, but it describes them differently: other settings, its own
// messages, and an order number in every slice. This rewrites those
// descriptions and leaves the coded picture data as it is. Whatever it
// doesn't recognise it refuses, rather than guess.
nonisolated struct IconVideoStream {
    static let width = 144
    static let height = 80
    // The decoder buffer that goes with the bit rate declared in `usability`.
    static let bufferKiB = 251

    // Display and timing settings for animated icons include
    // square pixels, full-range video, 29.97 pictures a second, and a decoder
    // model of 2 Mbit/s that an icon's few hundred kbit/s always fit.
    private static let usability: [UInt8] = [
        0x80, 0xDB, 0x20, 0x00, 0x01, 0xF4, 0x80, 0x00, 0x75, 0x30, 0x1C, 0x4C, 0x00, 0x1E, 0x84, 0x80, 0x03,
        0xD0, 0x94, 0x4C, 0x6C, 0x62, 0x60, 0x00, 0xF4, 0x24, 0x00, 0x1E, 0x84, 0xA2, 0x63, 0x61, 0x00,
    ]
    private static let usabilityBits = 257

    // The messages Sony's stream puts ahead of a picture, as written there.
    // A group opens with the buffer's starting state and a note that decoding
    // can begin here; every picture says when it's due.
    private static let delimiterForKey: [UInt8] = [0, 0, 0, 1, 0x09, 0x10]
    private static let delimiter: [UInt8] = [0, 0, 0, 1, 0x09, 0x30]
    private static let bufferingMessage: [UInt8] = [
        0, 0, 1, 0x06, 0x00, 0x0A, 0xAB, 0xF2, 0x00, 0x00, 0x03, 0x02, 0xBF, 0x20, 0x00, 0x00, 0x40, 0x80,
    ]
    private static let recoveryMessage: [UInt8] = [0, 0, 1, 0x06, 0x06, 0x01, 0xC4, 0x80]
    private static func timingMessage(delay: Int) -> [UInt8] {
        [0, 0, 1, 0x06, 0x01, 0x08, UInt8(delay << 1), 0x08, 0x24, 0x68, 0x00, 0x00, 0x03, 0x00, 0x01, 0x80]
    }

    // The rewritten settings, sent again with every group.
    private let settings: Data
    // What the slices' headers depend on.
    private let frameNumberBits: Int
    private let orderBits: Int?
    private let hasBottomOrder: Bool
    private let hasFilterControl: Bool
    private let defaultReferences: Int

    private var picturesSinceKey = 0
    private var lastOrder: Int?

    // `sequence` and `picture` are the encoder's two parameter sets.
    init(sequence: Data, picture: Data) throws {
        guard sequence.count > 4, picture.count > 1 else { throw PMFError.unexpectedStream }

        // The sequence settings: sizes and how pictures are numbered.
        var reader = BitReader(NAL.payload(sequence))
        let profile = try reader.bits(8)
        _ = try reader.bits(16)
        let identifier = try reader.unsigned()
        let frameNumberCode = try reader.unsigned()
        let orderType = try reader.unsigned()
        var orderBits: Int?
        if orderType == 0 { orderBits = try reader.unsigned() + 4 }
        _ = try reader.unsigned()
        let allowsGaps = try reader.bit()
        let columns = try reader.unsigned() + 1
        let rows = try reader.unsigned() + 1
        let framesOnly = try reader.bit()
        _ = try reader.bit()
        let isCropped = try reader.bit()
        // Main profile, whole frames of exactly 9 by 5 blocks. An encoder that
        // pads the picture and crops it back is no use: the PSP is told 144
        // by 80 and gets something larger.
        guard sequence[sequence.startIndex] & 0x1F == 7, profile == 77, identifier == 0,
              orderType == 0 || orderType == 2, allowsGaps == 0, framesOnly == 1, isCropped == 0,
              columns * 16 == IconVideoStream.width, rows * 16 == IconVideoStream.height else {
            throw PMFError.unexpectedStream
        }

        // The picture settings.
        reader = BitReader(NAL.payload(picture))
        let pictureIdentifier = try reader.unsigned()
        let sequenceIdentifier = try reader.unsigned()
        let isArithmetic = try reader.bit()
        let hasBottomOrder = try reader.bit()
        let sliceGroups = try reader.unsigned()
        let defaultReferences = try reader.unsigned() + 1
        let otherReferences = try reader.unsigned()
        let weighted = try reader.bit()
        let weightedBoth = try reader.bits(2)
        let quantizer = try reader.signed()
        let switchQuantizer = try reader.signed()
        let chromaOffset = try reader.signed()
        let hasFilterControl = try reader.bit()
        let constrainedIntra = try reader.bit()
        let redundant = try reader.bit()
        // Nothing may follow but the closing bit: more would be High profile.
        guard picture[picture.startIndex] & 0x1F == 8, pictureIdentifier == 0, sequenceIdentifier == 0,
              isArithmetic == 1, sliceGroups == 0, weighted == 0, redundant == 0,
              try reader.isAtClosingBit() else {
            throw PMFError.unexpectedStream
        }

        self.frameNumberBits = frameNumberCode + 4
        self.orderBits = orderBits
        self.hasBottomOrder = hasBottomOrder == 1
        self.hasFilterControl = hasFilterControl == 1
        self.defaultReferences = defaultReferences

        // Written again as Sony's stream has them: level 2.1, pictures
        // ordered by their frame number, one reference picture.
        var writer = BitWriter()
        writer.put(77, bits: 8)
        writer.put(0x40, bits: 8)
        writer.put(21, bits: 8)
        writer.unsigned(0)
        writer.unsigned(frameNumberCode)
        writer.unsigned(2)
        writer.unsigned(1)
        writer.put(0, bits: 1)
        writer.unsigned(columns - 1)
        writer.unsigned(rows - 1)
        writer.put(1, bits: 1)
        writer.put(0, bits: 1)
        writer.put(0, bits: 1)
        writer.put(1, bits: 1)
        writer.put(IconVideoStream.usability, bits: IconVideoStream.usabilityBits)
        writer.close()
        var settings = Data([0, 0, 0, 1])
        settings.append(NAL.unit(header: 0x27, payload: writer.bytes))

        writer = BitWriter()
        writer.unsigned(0)
        writer.unsigned(0)
        writer.put(1, bits: 1)
        // Slices no longer carry an order number, for either field.
        writer.put(0, bits: 1)
        writer.unsigned(0)
        writer.unsigned(defaultReferences - 1)
        writer.unsigned(otherReferences)
        writer.put(0, bits: 1)
        writer.put(weightedBoth, bits: 2)
        writer.signed(quantizer)
        writer.signed(switchQuantizer)
        writer.signed(chromaOffset)
        writer.put(hasFilterControl, bits: 1)
        writer.put(constrainedIntra, bits: 1)
        writer.put(0, bits: 1)
        writer.close()
        settings.append(contentsOf: [0, 0, 0, 1])
        settings.append(NAL.unit(header: 0x28, payload: writer.bytes))
        self.settings = settings
    }

    // One encoded picture, as the units the encoder wrote for it, turned into
    // what goes in the PMF. Pictures have to be given in order.
    mutating func picture(_ units: [Data]) throws -> PMFWriter.Picture {
        // The encoder's own messages and settings are dropped; ours replace
        // them. What's left has to be the picture, in a single slice.
        let slices = units.filter { unit in
            guard let first = unit.first else { return false }
            return [1, 5].contains(first & 0x1F)
        }
        let others = units.filter { unit in
            guard let first = unit.first else { return false }
            return ![1, 5, 6, 7, 8, 9, 12].contains(first & 0x1F)
        }
        guard slices.count == 1, others.isEmpty, let slice = slices.first else { throw PMFError.unexpectedStream }
        let isKey = slice[slice.startIndex] & 0x1F == 5

        // Delays count in half pictures from the group's first picture, and
        // for that first picture, from the group before.
        let delay = picturesSinceKey * 2
        guard delay <= PMFWriter.longestGroup * 2 else { throw PMFError.unexpectedStream }

        var data = Data()
        if isKey {
            data.append(contentsOf: IconVideoStream.delimiterForKey)
            data.append(settings)
            data.append(contentsOf: IconVideoStream.bufferingMessage)
            data.append(contentsOf: IconVideoStream.timingMessage(delay: delay))
            data.append(contentsOf: IconVideoStream.recoveryMessage)
            picturesSinceKey = 0
            lastOrder = nil
        } else {
            data.append(contentsOf: IconVideoStream.delimiter)
            data.append(contentsOf: IconVideoStream.timingMessage(delay: delay))
        }
        data.append(contentsOf: [0, 0, 1])
        data.append(try rewritten(slice))
        picturesSinceKey += 1
        return PMFWriter.Picture(data: data, startsGroup: isKey)
    }

    // The slice with its header written the way the new settings call for.
    // The header is the only part that's read: the picture data after it
    // starts on a byte boundary and is carried over untouched.
    private mutating func rewritten(_ slice: Data) throws -> Data {
        let header = slice[slice.startIndex]
        let isKey = header & 0x1F == 5
        // Every picture has to be one that later ones may be predicted from,
        // or frame numbers alone wouldn't give the order.
        guard header >> 5 != 0 else { throw PMFError.unexpectedStream }

        let payload = NAL.payload(slice)
        var reader = BitReader(payload)
        var writer = BitWriter()

        let firstBlock = try reader.unsigned()
        let type = try reader.unsigned() % 5
        // P or I, covering the whole picture.
        guard firstBlock == 0, type == 0 || type == 2 else { throw PMFError.unexpectedStream }
        let isPredicted = type == 0
        writer.unsigned(0)
        // The same types, in the form that says the whole picture is of one.
        writer.unsigned(type + 5)
        writer.unsigned(try reader.unsigned())
        writer.put(try reader.bits(frameNumberBits), bits: frameNumberBits)
        if isKey { writer.unsigned(try reader.unsigned()) }

        if let orderBits {
            // The order number goes, which is only right if the pictures were
            // in order to begin with.
            let order = try reader.bits(orderBits)
            if hasBottomOrder, try reader.signed() != 0 { throw PMFError.unexpectedStream }
            if let lastOrder {
                let step = (order - lastOrder + (1 << orderBits)) % (1 << orderBits)
                guard step > 0, step < 1 << (orderBits - 1) else { throw PMFError.unexpectedStream }
            }
            lastOrder = order
        }

        if isPredicted {
            // Predicted from the previous picture and no other, without any
            // reshuffling of which picture that is.
            let overrides = try reader.bit()
            writer.put(overrides, bits: 1)
            var references = defaultReferences
            if overrides == 1 {
                references = try reader.unsigned() + 1
                writer.unsigned(references - 1)
            }
            guard references == 1, try reader.bit() == 0 else { throw PMFError.unexpectedStream }
            writer.put(0, bits: 1)
        }

        if isKey {
            // Whether to drop earlier pictures, and no long-term reference.
            writer.put(try reader.bit(), bits: 1)
            guard try reader.bit() == 0 else { throw PMFError.unexpectedStream }
            writer.put(0, bits: 1)
        } else {
            // References are forgotten in the order they came.
            guard try reader.bit() == 0 else { throw PMFError.unexpectedStream }
            writer.put(0, bits: 1)
        }

        if isPredicted { writer.unsigned(try reader.unsigned()) }
        writer.signed(try reader.signed())
        if hasFilterControl {
            let filter = try reader.unsigned()
            writer.unsigned(filter)
            if filter != 1 {
                writer.signed(try reader.signed())
                writer.signed(try reader.signed())
            }
        }

        // Ones fill each header up to the byte where the picture data starts.
        while !reader.isAligned {
            guard try reader.bit() == 1 else { throw PMFError.unexpectedStream }
        }
        while !writer.isAligned { writer.put(1, bits: 1) }
        return NAL.unit(header: header, payload: writer.bytes + payload[(reader.position / 8)...])
    }
}

// MARK: - Bits

// An H.264 unit's contents are escaped so that they never look like a start
// code: a 3 is slipped in after two zero bytes wherever a small value follows.
nonisolated enum NAL {
    // The units of a stream that separates them with start codes, which are
    // 00 00 01 or 00 00 00 01.
    static func units(in stream: Data) -> [Data] {
        var units: [Data] = []
        let marker = Data([0, 0, 1])
        var start = stream.range(of: marker)?.upperBound
        while let index = start, index < stream.endIndex {
            let next = stream.range(of: marker, in: index..<stream.endIndex)
            var end = next?.lowerBound ?? stream.endIndex
            while end > index, stream[end - 1] == 0 { end -= 1 }
            if end > index { units.append(stream[index..<end]) }
            start = next?.upperBound
        }
        return units
    }

    // The unit's contents after its one-byte header, with the escapes removed.
    static func payload(_ unit: Data) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(unit.count)
        var zeros = 0
        for byte in unit.dropFirst() {
            if zeros >= 2, byte == 3 {
                zeros = 0
                continue
            }
            bytes.append(byte)
            zeros = byte == 0 ? zeros + 1 : 0
        }
        return bytes
    }

    // A unit made of `header` and `payload`, with the escapes put in.
    static func unit(header: UInt8, payload: [UInt8]) -> Data {
        var unit = Data([header])
        unit.reserveCapacity(payload.count + payload.count / 64 + 2)
        var zeros = 0
        for byte in payload {
            if zeros >= 2, byte <= 3 {
                unit.append(3)
                zeros = 0
            }
            unit.append(byte)
            zeros = byte == 0 ? zeros + 1 : 0
        }
        // A unit can't end in a zero either.
        if payload.last == 0 { unit.append(3) }
        return unit
    }
}

nonisolated struct BitReader {
    private let bytes: [UInt8]
    // In bits from the start.
    private(set) var position = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    var isAligned: Bool { position % 8 == 0 }

    mutating func bit() throws -> Int {
        guard position / 8 < bytes.count else { throw PMFError.unexpectedStream }
        let bit = Int(bytes[position / 8] >> (7 - position % 8)) & 1
        position += 1
        return bit
    }

    mutating func bits(_ count: Int) throws -> Int {
        var value = 0
        for _ in 0..<count { value = value << 1 | (try bit()) }
        return value
    }

    // A number in the format's variable-length code: as many zeros as the
    // value has bits after its leading one.
    mutating func unsigned() throws -> Int {
        var zeros = 0
        while try bit() == 0 {
            zeros += 1
            guard zeros <= 31 else { throw PMFError.unexpectedStream }
        }
        return (1 << zeros) - 1 + (try bits(zeros))
    }

    mutating func signed() throws -> Int {
        let code = try unsigned()
        return code % 2 == 1 ? (code + 1) / 2 : -(code / 2)
    }

    // Whether all that's left is the single one bit, and zeros to the end of
    // its byte, that close a unit.
    func isAtClosingBit() throws -> Bool {
        var rest = self
        guard try rest.bit() == 1 else { return false }
        while rest.position < bytes.count * 8 {
            guard try rest.bit() == 0 else { return false }
        }
        return true
    }
}

nonisolated struct BitWriter {
    private(set) var bytes: [UInt8] = []
    private var count = 0

    var isAligned: Bool { count % 8 == 0 }

    mutating func put(_ value: Int, bits: Int) {
        for shift in stride(from: bits - 1, through: 0, by: -1) {
            if count % 8 == 0 { bytes.append(0) }
            if value >> shift & 1 == 1 { bytes[bytes.count - 1] |= UInt8(0x80 >> (count % 8)) }
            count += 1
        }
    }

    // The first `bits` bits of `source`.
    mutating func put(_ source: [UInt8], bits: Int) {
        for index in 0..<bits {
            put(Int(source[index / 8] >> (7 - index % 8)) & 1, bits: 1)
        }
    }

    mutating func unsigned(_ value: Int) {
        let code = value + 1
        let length = Int.bitWidth - code.leadingZeroBitCount
        put(0, bits: length - 1)
        put(code, bits: length)
    }

    mutating func signed(_ value: Int) {
        unsigned(value > 0 ? value * 2 - 1 : -value * 2)
    }

    // The one bit that closes a unit, and zeros to the end of the byte.
    mutating func close() {
        put(1, bits: 1)
        while !isAligned { put(0, bits: 1) }
    }
}
