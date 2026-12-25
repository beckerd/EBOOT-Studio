#if canImport(EBOOTCore)
@testable import EBOOTCore
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif
import Foundation
import Testing

struct PSXDiscIDRegression {
    @Test(arguments: [24, 16, 0])
    static func bootExecutableInRawAndCookedSectors(_ offset: Int) throws {
        // The root record for SYSTEM.CNF is in the second directory sector.
        // The BOOT line itself crosses a sector boundary.
        let config = String(repeating: "\n", count: 2030) + " boot\t= cdrom:\\dir\\test_123.45;1 \r\nTCB = 4"
        let image = fixture(config, offset: offset)
        #expect(try detect(image) == "TEST12345")
        #expect(try detect(fixture("BOOT=CDROM:/TSTU_001.23\0", offset: offset)) == "TSTU00123")
    }

    @Test static func ignoreUnrelatedOrAmbiguousSerials() throws {
        for config in [
            "REM BOOT = cdrom:\\TEST_123.45;1",
            "BOOT2=cdrom:\\TEST_123.45;1",
            "BOOT=cdrom:\\TEST_123.45;1.bak",
            "BOOT=cdrom:\\TEST_123.45\\OTHER.EXE;1",
            "BOOT=cdrom:\\TEST_123.456;1",
            "BOOT=cdrom:\\TEST_123x45;1",
            "BOOT=cdrom:\\TEST_123.45;1\nBOOT=cdrom:\\TSTU_001.23;1",
            "TCB=4\0BOOT=cdrom:\\TEST_123.45;1"
        ] {
            #expect(try detect(fixture(config)) == nil)
        }
    }

    @Test static func malformedOrMissingRecords() throws {
        let image = fixture("BOOT=cdrom:\\TEST_123.45;1")
        let primary = 16 * 2048
        let entry = 19 * 2048
        for offset in [primary + 1, entry, entry + 32, entry + 33] {
            var copy = image
            copy[offset] = 0
            #expect(try detect(copy) == nil)
        }
        for field in [primary + 156 + 10, entry + 2, entry + 10] {
            var copy = image
            copy.replaceSubrange(field..<field + 4, with: [255, 255, 255, 255])
            #expect(try detect(copy) == nil)
        }
        #expect(try detect(image.prefix(20 * 2048)) == nil)
        #expect(try detect(Data()) == nil)
    }

    @Test static func convertedIDsAreConsistent() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("disc.bin")
        let destination = folder.appendingPathComponent("out.pbp")
        try fixture("BOOT=cdrom:\\TEST_123.45;1", offset: 24).write(to: image)
        let options = PSXConversionOptions(
            discs: [.init(imageURLs: [image], discID: ""),
                    .init(imageURLs: [image], discID: "TSTU00123")],
            outputURL: destination, gameTitle: "Test", icon0PNG: nil, pic0PNG: nil, pic1PNG: nil
        )
        try PSXConverter.convert(options: options) { _, _ in }
        let pbp = try PBPFile(url: destination)
        let sfo = try ParamSFO(data: #require(pbp.sections["PARAM.SFO"]))
        #expect(sfo.string(forKey: "DISC_ID") == "TEST12345")
        let psar = try #require(pbp.sections["DATA.PSAR"])
        let first = Int(psar.readUInt32LE(at: 0x200))
        let second = Int(psar.readUInt32LE(at: 0x204))
        #expect(psar[0x264..<0x26f] == Data("_TEST_12345".utf8))
        #expect(psar[first + 0x400..<first + 0x40b] == Data("_TEST_12345".utf8))
        #expect(psar[second + 0x400..<second + 0x40b] == Data("_TSTU_00123".utf8))
    }

    @Test static func automaticSettingsFollowTheSourceDisc() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("disc.bin")
        let unknown = folder.appendingPathComponent("unknown.bin")
        let manual = folder.appendingPathComponent("manual.pspconfig")
        let destination = folder.appendingPathComponent("out.pbp")
        try fixture("BOOT=cdrom:\\TEST_123.45;1", offset: 24).write(to: image)
        try Data(count: 2352 * 32).write(to: unknown)
        let full = Data([0x70, 0, 7, 6, 0, 0, 6, 6]) + Data(repeating: 1, count: 264)
        let short = Data([0x60, 0, 7, 6, 0, 0, 6, 6]) + Data(repeating: 2, count: 132)
        try short.write(to: manual)
        func key(_ id: String) -> String {
            SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let data = try PropertyListEncoder().encode([key("TEST12345"): full, key("TSTU00123"): short])
        let library = POPSProfiles(data: data)
        #expect(try library.profile(for: "TSTU-00123") == short)
        #expect(try library.profile(for: "TEST123456") == nil)
        #expect(try library.profile(for: "TEST1234") == nil)
        var options = PSXConversionOptions(
            discs: [.init(imageURLs: [image], discID: ""),
                    .init(imageURLs: [image], discID: "TSTU00123"),
                    .init(imageURLs: [unknown], discID: "tstu_001.23"),
                    .init(imageURLs: [image], discID: "", configURL: manual),
                    .init(imageURLs: [unknown], discID: "")],
            outputURL: destination, gameTitle: "Test", icon0PNG: nil, pic0PNG: nil, pic1PNG: nil,
            automaticProfiles: library
        )
        try PSXConverter.convert(options: options) { _, _ in }
        let pbp = try PBPFile(url: destination)
        #expect(pbp.popsProfiles == [true, true, true, true, false])
        let psar = try #require(pbp.sections["DATA.PSAR"])
        for (i, expected) in [full, full, short, short, Data()].enumerated() {
            let start = Int(psar.readUInt32LE(at: 0x200 + i * 4)) + 0x420
            #expect(psar[start..<start + 272] == expected + Data(count: 272 - expected.count))
        }
        options.automaticProfiles = nil
        try PSXConverter.convert(options: options) { _, _ in }
        #expect(try PBPFile(url: destination).popsProfiles == [false, false, false, true, false])
    }

    @Test static func missingLibraryIsNotAnUnknownDisc() throws {
        #expect(try POPSProfiles.bundled.profile(for: "TEST12345") == nil)
        for data in [nil, Data([0, 1])] {
            do {
                _ = try POPSProfiles(data: data).profile(for: "TEST12345")
                Issue.record("Missing or damaged profile library went unnoticed")
            } catch PSXConversionError.profileLibrary {}
        }
    }

    private static func detect(_ data: Data) throws -> String? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        return PSXDiscID.detect(in: file)
    }

    private static func fixture(_ config: String, offset: Int = 0) -> Data {
        let stride = offset == 0 ? 2048 : 2352
        var image = Data(count: 22 * stride)
        func put(_ bytes: Data, in sector: Int, at position: Int = 0) {
            let start = sector * stride + offset + position
            image.replaceSubrange(start..<start + bytes.count, with: bytes)
        }
        func record(_ name: String, sector: UInt32, size: UInt32, directory: Bool = false) -> Data {
            var data = Data(count: 2)
            for value in [sector, size] {
                data.appendUInt32LE(value)
                data.appendUInt32LE(value.byteSwapped)
            }
            data.append(Data(count: 7))
            data.append(contentsOf: [directory ? 2 : 0, 0, 0, 1, 0, 0, 1, UInt8(name.utf8.count)])
            data.append(contentsOf: name.utf8)
            if !data.count.isMultiple(of: 2) { data.append(0) }
            data[0] = UInt8(data.count)
            return data
        }

        let root = record("\0", sector: 18, size: 4096, directory: true)
        put(Data([1]) + Data("CD001\u{1}".utf8), in: 16)
        put(Data([0, 8, 8, 0]), in: 16, at: 128)
        put(root, in: 16, at: 156)
        put(Data([255]) + Data("CD001\u{1}".utf8), in: 17)
        put(root, in: 18)
        let bytes = Data(config.utf8)
        put(record("SYSTEM.CNF;1", sector: 20, size: UInt32(bytes.count)), in: 19)
        put(bytes.prefix(2048), in: 20)
        put(bytes.dropFirst(2048), in: 21)
        return image
    }
}
