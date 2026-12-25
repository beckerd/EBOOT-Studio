#if canImport(EBOOTCore)
@testable import EBOOTCore
#endif
//
//  CueRegression.swift
//

#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
import Testing

struct CueRegression {
    private static let sector = 2352

    private static func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    @Test static func mixedDisc() throws {
        try withFolder { folder in
            let cue = folder.appendingPathComponent("Disc.cue")
            let dataURL = folder.appendingPathComponent("Z Data.bin")
            let audioURL = folder.appendingPathComponent("A Audio.bin")
            let destination = folder.appendingPathComponent("EBOOT.PBP")
            try """
                REM This order is intentionally different from filename order
                FILE "Z Data.bin" BINARY
                  TRACK 01 MODE2/2352
                    INDEX 01 00:00:00
                FILE "A Audio.BIN" BINARY
                  TRACK 02 AUDIO
                    INDEX 00 00:00:00
                    INDEX 01 00:00:02
                  TRACK 03 AUDIO
                    PREGAP 00:00:18
                    INDEX 01 00:00:22
                """.write(to: cue, atomically: true, encoding: .utf8)

            let data = Data(repeating: 0x35, count: sector * 15)
            let embeddedGap = Data(repeating: 0x42, count: sector * 2)
            let addedGap = Data(count: sector * 18)
            func tone(_ sectors: Int, hertz: Double) -> [Int16] {
                var pcm = [Int16]()
                for index in 0..<(sectors * sector / 4) {
                    let left = Int16(15000 * sin(Double(index) * (2 * .pi * hertz / 44100)))
                    pcm.append(left)
                    pcm.append(-left)
                }
                return pcm
            }
            let first = tone(20, hertz: 440)
            let second = tone(21, hertz: 880)
            let music1 = first.withUnsafeBytes { Data($0) }
            let music2 = second.withUnsafeBytes { Data($0) }
            try data.write(to: dataURL)
            try (embeddedGap + music1 + music2).write(to: audioURL)
            let sheet = try CueParser.parse(url: cue)
            var options = PSXConversionOptions(
                discs: [.init(imageURLs: [audioURL, dataURL], discID: "TEST00001", cue: sheet)],
                outputURL: destination, gameTitle: "CUE regression",
                icon0PNG: nil, pic0PNG: nil, pic1PNG: nil
            )
            // Cancellation midway through audio must not replace an existing EBOOT.
            let previous = Data("existing".utf8)
            try previous.write(to: destination)
            var stop = false
            do {
                try PSXConverter.convert(options: options, isCancelled: { stop }) { _, message in
                    if message.contains("Encoding CD audio") { stop = true }
                }
                Issue.record("Cancellation was ignored")
            } catch is CancellationError {}
            let original = try Data(contentsOf: destination)
            #expect(stop && original == previous)

            try PSXConverter.convert(options: options) { _, _ in }
            let psar = try #require(PBPFile(url: destination).sections["DATA.PSAR"])
            let disc = Int(psar.readUInt32LE(at: 0x200))
            let toc = disc + 0x800
            let expected = Data([
                0x41, 0, 0xa0, 0, 0, 0, 0, 1, 0x20, 0,
                0x01, 0, 0xa1, 0, 0, 0, 0, 3, 0, 0,
                0x01, 0, 0xa2, 0, 0, 0, 0, 0, 3, 1,
                0x41, 0, 1, 0, 2, 1, 0, 0, 2, 0,
                0x01, 0, 2, 0, 2, 0x15, 0, 0, 2, 0x17,
                0x01, 0, 3, 0, 2, 0x37, 0, 0, 2, 0x55
            ])
            #expect(psar[toc..<(toc + expected.count)] == expected)
            // Compare every uncompressed block's digest with the expected
            // sectors, including a BIN boundary and a gap spanning two blocks.
            var raw = data + embeddedGap + music1 + addedGap + music2
            let block = PSXConverter.blockSize
            raw.append(Data(count: block - raw.count % block))
            for i in 0..<(raw.count / block) {
                let hash = Insecure.SHA1.hash(data: raw[i * block..<(i + 1) * block])
                let index = disc + 0x4000 + i * 32 + 8
                #expect(psar[index..<(index + 16)] == Data(hash.prefix(16)))
            }

            // Decode the actual frames stored at both PSISO table offsets.
            let table = disc + 0xc00
            var lastEnd = disc + 0x100000
            for (i, samples) in [first, second].enumerated() {
                let entry = table + i * 16
                let offset = disc + 0x100000 + Int(psar.readUInt32LE(at: entry))
                let size = Int(psar.readUInt32LE(at: entry + 4))
                let timing = try AT3Encoder.Layout(pairs: samples.count / 2, loops: false)
                try #require(offset >= lastEnd && offset + size <= psar.count)
                try #require(size == timing.frameCount * 384)
                let bytes = Array(psar[offset..<(offset + size)])
                let wrapped = Data(AT3Encoder.container(sound: bytes, unitSize: 192, layout: timing))
                let reference = try AT3Encoder.file(fromStereo44k: samples, loops: false)
                #expect(wrapped == reference)
                let decoded = try ATRACPreviewDecoder.samples(from: wrapped)
                #expect(decoded.count == samples.count && decoded.contains { $0 > 1000 })
                lastEnd = offset + size
            }
            #expect(lastEnd == disc + Int(psar.readUInt32LE(at: disc + 12)))

            options.discs[0].useRawAudio = true
            try PSXConverter.convert(options: options) { _, _ in }
            let rawPSAR = try #require(PBPFile(url: destination).sections["DATA.PSAR"])
            #expect(rawPSAR[toc..<(toc + expected.count)] == expected)
            #expect(rawPSAR[table..<(table + 1568)] == Data(count: 1568))
        }
    }

    @Test static func matchOnlySelectedFiles() throws {
        try withFolder { folder in
            let cue = folder.appendingPathComponent("Disc.cue")
            let file = folder.appendingPathComponent("First.BIN")
            let ecm = folder.appendingPathComponent("Second.bin.ecm")
            let extra = folder.appendingPathComponent("Unknown.bin")
            let duplicate = folder.appendingPathComponent("other/First.BIN")
            try """
                FILE "subdir\\first.bin" BINARY
                  TRACK 01 MODE2/2352
                    INDEX 01 00:00:00
                FILE second.bin BINARY
                  TRACK 02 AUDIO
                    INDEX 01 00:00:00
                """.write(to: cue, atomically: true, encoding: .utf16)
            let sheet = try CueParser.parse(url: cue)
            let order = try sheet.orderedImages([ecm, file])
            #expect(order == [file, ecm])
            #expect(throws: CueError.self) { try sheet.orderedImages([file]) }
            #expect(throws: CueError.self) { try sheet.orderedImages([file, ecm, extra]) }
            #expect(throws: CueError.self) { try sheet.orderedImages([file, ecm, duplicate]) }
            #expect(throws: CueError.self) { try CueLayout(sheet: sheet, sizes: [sector, sector + 1]) }
        }
    }

    @Test static func manyTracksAndSplitFallback() throws {
        try withFolder { folder in
            let cue = folder.appendingPathComponent("Disc.cue")
            let disc = folder.appendingPathComponent("Disc.bin")
            let extra = folder.appendingPathComponent("Extra.bin")
            let destination = folder.appendingPathComponent("EBOOT.PBP")
            var text = "FILE Disc.bin BINARY\n"
            for number in 1...10 {
                let mode = number == 1 || number == 10 ? "MODE2/2352" : "AUDIO"
                text += "TRACK \(number) \(mode)\nINDEX 01 00:00:0\(number - 1)\n"
            }
            try text.write(to: cue, atomically: true, encoding: .utf8)
            let sheet = try CueParser.parse(url: cue)
            #expect(sheet.hasAudio && !sheet.canEncodeAudio)
            try Data(repeating: 0x12, count: sector * 10).write(to: disc)
            try Data(repeating: 0x34, count: sector).write(to: extra)
            let options = PSXConversionOptions(
                discs: [.init(imageURLs: [disc], discID: "TEST00001", cue: sheet),
                        .init(imageURLs: [disc, extra], discID: "TEST00002")],
                outputURL: destination, gameTitle: "Multi-disc regression",
                icon0PNG: nil, pic0PNG: nil, pic1PNG: nil
            )
            try PSXConverter.convert(options: options) { _, _ in }
            let psar = try #require(PBPFile(url: destination).sections["DATA.PSAR"])
            let first = Int(psar.readUInt32LE(at: 0x200))
            let second = Int(psar.readUInt32LE(at: 0x204))
            #expect(psar[first + 0x800 + 17] == 0x10)
            #expect(psar[first + 0x800 + 120] == 0x41)
            #expect(psar[first + 0x800 + 122] == 0x10)
            #expect(psar[(first + 0xc00)..<(first + 0xc00 + 1568)] == Data(count: 1568))
            // No CUE on disc two. Preserve the two selected BINs as one track.
            #expect(psar[second + 0x800 + 17] == 1)
            #expect(psar[second + 0x800 + 29] == 0x11)
        }
    }

    @Test static func rejectMalformedOrUnsupportedLayouts() throws {
        try withFolder { folder in
            let cue = folder.appendingPathComponent("Disc.cue")
            let data = "FILE disc.bin BINARY\nTRACK 01 MODE2/2352\n"
            let mixed = data + "INDEX 01 00:00:00\nTRACK 02 AUDIO\n"
            for contents in [
                "FILE disc.bin BINARY\nTRACK 01 MODE1/2048\nINDEX 01 00:00:00",
                "FILE disc.wav WAVE\nTRACK 01 AUDIO\nINDEX 01 00:00:00",
                data, data + "INDEX 01 00:00:75", data + "INDEX 01 00:60:00",
                mixed + "INDEX 01 00:00:00",
                mixed + "INDEX 00 00:00:05\nINDEX 01 00:00:04",
                mixed + "INDEX 01 00:00:30",
                mixed + "POSTGAP 00:02:00\nINDEX 01 00:00:02"
            ] {
                #expect(throws: CueError.self) {
                    try contents.write(to: cue, atomically: true, encoding: .utf8)
                    let sheet = try CueParser.parse(url: cue)
                    _ = try CueLayout(sheet: sheet, sizes: [sector * 20])
                }
            }
        }
    }
}
