//
//  ConversionRegression.swift
//

import Foundation
import Testing

struct ConversionRegression {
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

        var options = PSXConversionOptions(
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

        // A supplied SUB must be stored in full or rejected explicitly.
        let oversized = Data(count: 1_080_000)
        var invalid = options
        invalid.discs.append(.init(imageURLs: [input], discID: "TEST00002", subchannel: oversized))
        do {
            try PSXConverter.convert(options: invalid) { _, _ in }
            Issue.record("A large SUB was silently dropped")
        } catch PSXConversionError.subchannelTooLarge(let disc, let bytes, let available) {
            #expect(disc == 2 && bytes == oversized.count && available > 0 && available < bytes)
        }
        try verifyUnchanged()

        let sub = Data(0..<120)
        options.discs[0].subchannel = sub
        try PSXConverter.convert(options: options) { _, _ in }
        let pbp = try PBPFile(url: destination)
        let psar = try #require(pbp.sections["DATA.PSAR"])
        let first = Int(psar.readUInt32LE(at: 0x200))
        let start = first + Int(psar.readUInt32LE(at: first + 0x12d4))
        let count = Int(psar.readUInt32LE(at: first + 0x12d8))
        #expect(count == sub.count / 12 && psar[start..<start + sub.count] == sub)
    }
}
