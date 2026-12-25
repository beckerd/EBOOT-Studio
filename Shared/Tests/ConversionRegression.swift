#if canImport(EBOOTCore)
@testable import EBOOTCore
#endif
//
//  ConversionRegression.swift
//

import Foundation
import Testing

struct ConversionRegression {
    @Test static func incompleteInstallationReportsTheMissingTemplate() throws {
        #expect(throws: PopstationBlobs.InvalidResource.self) {
            try PopstationBlobs { _, _ in nil }
        }
        let short = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: short) }
        try Data(count: 4).write(to: short)
        do {
            _ = try PopstationBlobs { name, type in
                name == "_pstitledata" ? short : EngineResources.url(name, type)
            }
            Issue.record("Accepted a truncated conversion template")
        } catch let error as PopstationBlobs.InvalidResource {
            #expect(error.name == "_pstitledata")
        }
    }

    @Test static func conversionCancellationAndSubchannels() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let input = folder.appendingPathComponent("disc.bin")
        let destination = folder.appendingPathComponent("EBOOT.PBP")
        let image = Data(repeating: 0x5a, count: PSXConverter.blockSize * 40 + 2352)
        let existing = Data("original EBOOT".utf8)
        try image.write(to: input)
        try existing.write(to: destination)

        let options = PSXConversionOptions(
            discs: [.init(imageURLs: [input], discID: "TEST00001")],
            outputURL: destination, gameTitle: "Regression",
            icon0PNG: nil, pic0PNG: nil, pic1PNG: nil
        )
        func verifyUnchanged() throws {
            let actual = try Data(contentsOf: destination)
            #expect(actual == existing, "Failed conversion changed the destination")
        }

        // Cancel during compression, then cancel after all disc headers have
        // been patched but before the draft can replace an existing file.
        for threshold in [0.5, 0.98] {
            var requested = false
            do {
                try PSXConverter.convert(options: options, isCancelled: { requested }) { progress, _ in
                    #expect(progress < 1)
                    if progress >= threshold { requested = true }
                }
                Issue.record("Conversion ignored cancellation")
            } catch is CancellationError {}
            #expect(requested)
            try verifyUnchanged()
        }

        // Raw ECM block with one zero byte, end marker, and zero checksum.
        let ecm = folder.appendingPathComponent("disc.ecm")
        try Data([0x45, 0x43, 0x4d, 0, 0, 0, 0xfc, 0xff, 0xff, 0xff, 0x3f, 0, 0, 0, 0]).write(to: ecm)
        var ecmOptions = options
        ecmOptions.discs[0].imageURLs = [ecm]
        var stop = false
        do {
            try PSXConverter.convert(options: ecmOptions, isCancelled: { stop }) { progress, _ in
                if progress > 0 { stop = true }
            }
            Issue.record("ECM cancellation was ignored")
        } catch is CancellationError {}
        try verifyUnchanged()

        var overSource = options
        overSource.outputURL = input
        do {
            try PSXConverter.convert(options: overSource) { _, _ in }
            Issue.record("Conversion replaced its own input")
        } catch PSXConversionError.overwritesInput {}
        let originalImage = try Data(contentsOf: input)
        #expect(originalImage == image)

        // Never let a mismatched SUB or malformed profile replace a save.
        let sub = folder.appendingPathComponent("disc.sub")
        let profile = folder.appendingPathComponent("disc.pspconfig")
        try Data(count: 96).write(to: sub)
        var invalid = options
        invalid.discs.append(.init(imageURLs: [input], discID: "TEST00002", subURL: sub))
        do {
            try PSXConverter.convert(options: invalid) { _, _ in }
            Issue.record("A mismatched SUB was accepted")
        } catch PSXConversionError.subchannelMismatch(let disc, let sectors) {
            #expect(disc == 2 && sectors == image.count / 2352)
        }
        try verifyUnchanged()

        for size in [0, 271, 273] {
            try Data(count: size).write(to: profile)
            invalid = options
            invalid.discs[0].configURL = profile
            do {
                try PSXConverter.convert(options: invalid) { _, _ in }
                Issue.record("Invalid profile size was accepted")
            } catch PSXConversionError.invalidProfile(let disc) {
                #expect(disc == 1)
            }
            try verifyUnchanged()
        }
        for source in [sub, profile] {
            var conflict = options
            conflict.discs[0].subURL = sub
            conflict.discs[0].configURL = profile
            conflict.outputURL = source
            do {
                try PSXConverter.convert(options: conflict) { _, _ in }
                Issue.record("Conversion overwrote a sidecar")
            } catch PSXConversionError.overwritesInput {}
        }

        // An actual oversized override table must still fail before any
        // compressed sector could overwrite the end of the table.
        let longDisc = folder.appendingPathComponent("long.bin")
        try Data().write(to: longDisc)
        let handle = try FileHandle(forWritingTo: longDisc)
        try handle.truncate(atOffset: 80000 * 2352)
        try handle.close()
        let repeated = Data([0x41, 1, 1, 0, 0, 0, 0, 0, 2, 0, 0x28, 0x32])
        var positions = Data()
        for _ in 0..<80000 { positions.append(repeated) }
        try positions.write(to: sub)
        invalid = options
        invalid.discs.append(.init(imageURLs: [longDisc], discID: "TEST00002", subURL: sub))
        do {
            try PSXConverter.convert(options: invalid) { _, _ in }
            Issue.record("An oversized override table was silently dropped")
        } catch PSXConversionError.subchannelTooLarge(let disc, let bytes, let available) {
            #expect(disc == 2 && bytes == 80001 * 12 && available > 0 && available < bytes)
        }
        try verifyUnchanged()
    }

    @Test static func positionOverridesAndProfileAreDiscLocal() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("track.bin")
        let sub = folder.appendingPathComponent("track.sub")
        let profile = folder.appendingPathComponent("track.pspconfig")
        let destination = folder.appendingPathComponent("output.pbp")
        try Data(count: 2352 * 8).write(to: input)
        let config = Data(repeating: 0x35, count: 272)
        try config.write(to: profile)

        // Eight sectors make the Q-only fixture divisible by 96 as well.
        let first = Data([0x41, 1, 1, 0, 0, 0, 0, 0, 2, 0, 0x28, 0x32])
        let second = Data([0x41, 1, 1, 0, 0, 1, 0, 0, 2, 1, 0x92, 0x42])
        var normal = first + second
        for frame: UInt8 in 2..<8 {
            normal.append(contentsOf: [0x41, 1, 1, 0, 0, frame, 0, 0, 2, frame, 0, 0])
        }
        // PQ can omit all checksums. No ordinary positions need storing.
        var pq = Data()
        for n in 0..<8 {
            pq.append(normal[(n * 12)..<(n * 12 + 10)])
            pq.append(Data(count: 6))
        }
        try pq.write(to: sub)
        let toc = try PopstationBlobs().basicTOC
        #expect(try SubchannelReader.table(from: sub, imageBytes: 2352 * 8, toc: toc, disc: 1,
                                           isCancelled: { false }).isEmpty)
        pq[16 + 8] = 0x60
        try pq.write(to: sub)
        do {
            _ = try SubchannelReader.table(from: sub, imageBytes: 2352 * 8, toc: toc, disc: 1,
                                           isCancelled: { false })
            Issue.record("An impossible timestamp was accepted in a checksum-free SUB")
        } catch PSXConversionError.invalidSubchannel(let disc) {
            #expect(disc == 1)
        }
        var qOnly = Data()
        for n in 0..<8 { qOnly.append(n == 0 ? first : second) }
        try qOnly.write(to: sub)
        let compact = try SubchannelReader.table(from: sub, imageBytes: 2352 * 8, toc: toc, disc: 1,
                                                 isCancelled: { false })
        #expect(compact.count == 8 * 12)
        #expect(compact.readUInt32LE(at: 12) == 2)
        #expect(throws: CancellationError.self) {
            try SubchannelReader.table(from: sub, imageBytes: 2352 * 8, toc: toc, disc: 1, isCancelled: { true })
        }

        // CloneCD stores Q after P. A damaged Q repeats the last good
        // position. The third sector is a valid but nonstandard position.
        var raw = Data(count: 96 * 3)
        raw.replaceSubrange(12..<24, with: first)
        raw.replaceSubrange(108..<120, with: second)
        raw[111] ^= 0x80
        raw.replaceSubrange(204..<216, with: second)
        try raw.write(to: sub)
        let short = folder.appendingPathComponent("short.bin")
        try Data(count: 2352 * 3).write(to: short)
        let options = PSXConversionOptions(
            discs: [.init(imageURLs: [input], discID: "TEST00001"),
                    .init(imageURLs: [short], discID: "TEST00002", subURL: sub, configURL: profile)],
            outputURL: destination, gameTitle: String(repeating: "T", count: 200),
            icon0PNG: nil, pic0PNG: nil, pic1PNG: nil
        )
        try PSXConverter.convert(options: options) { _, _ in }
        let pbp = try PBPFile(url: destination)
        let psar = try #require(pbp.sections["DATA.PSAR"])
        let a = Int(psar.readUInt32LE(at: 0x200))
        let b = Int(psar.readUInt32LE(at: 0x204))
        #expect(psar.readUInt32LE(at: a + 0x12d4) == 0)
        #expect(psar.readUInt32LE(at: a + 0x12d8) == 0)
        #expect(psar[a + 0x420..<a + 0x530] == Data(count: 272))
        #expect(psar[b + 0x420..<b + 0x530] == config)
        #expect(psar[b + 0x400..<b + 0x40b] == Data("_TEST_00002".utf8))
        let start = b + Int(psar.readUInt32LE(at: b + 0x12d4))
        #expect(start == b + 0x4020 && psar.readUInt32LE(at: b + 0x12d8) == 4)
        let expected = Data([
            255, 255, 255, 255, 0, 0, 0, 0, 255, 255, 255, 255,
            1, 0, 0, 0, 1, 1, 0, 0, 0, 0, 2, 0,
            2, 0, 0, 0, 1, 1, 0, 0, 1, 0, 2, 1
        ]) + Data(repeating: 255, count: 12)
        #expect(psar[start..<start + expected.count] == expected)
    }
}
