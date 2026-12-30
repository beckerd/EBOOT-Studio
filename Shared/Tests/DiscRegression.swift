#if canImport(EBOOTCore)
@testable import EBOOTCore
#endif
import Foundation
import Testing

struct DiscRegression {
    static let sector = 2048
    static let payload = Data(repeating: 0xAB, count: sector)

    @Test(arguments: ["iso", "cso"])
    static func roundTripAndConflicts(_ ext: String) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let url = folder.appendingPathComponent("disc.\(ext)")
        try fixture(at: url)
        let opened = try FileRevision(at: url)
        var stale = try PSPISOFile(url: url)
        var editor = GameFile.iso(stale)
        #expect(stale.isCompressed == (ext == "cso"))
        #expect(editor.title == "Original")

        try editor.setTitle("Updated")
        editor.sections["ICON1.PMF"] = Data(repeating: 1, count: sector + 17)
        let saved = try editor.save(from: url, revision: opened, to: url, cancel: CancelToken(), progress: { _ in })
        editor.markSaved()
        let first = try PSPISOFile(url: url)
        #expect(GameFile.iso(first) == editor)

        // Saving an unrelated edit from the original window must leave
        // the first writer's title and icon alone.
        stale.sections["SND0.AT3"] = Data([1])
        let beforeConflict = try Data(contentsOf: url)
        do {
            _ = try GameFile.iso(stale).save(from: url, revision: opened, to: url,
                                             cancel: CancelToken(), progress: { _ in })
            Issue.record("A changed \(ext) file revision was ignored")
        } catch SafeOutput.WriteError.changed {}
        do {
            try patchWithoutRevisionCheck(stale, at: url)
            Issue.record("An outdated \(ext) editor replaced the newer edits")
        } catch PSPISOError.sourceChanged {}
        let afterConflict = try Data(contentsOf: url)
        #expect(afterConflict == beforeConflict)

        // Continue Editing uses the new baseline, including added files.
        editor.sections["ICON1.PMF"] = Data()
        editor.sections["SND0.AT3"] = Data(repeating: 2, count: 3000)
        let token = CancelToken()
        do {
            _ = try editor.save(from: url, revision: saved, to: url, cancel: token) { _ in
                token.isCancelled = true
            }
            Issue.record("A cancelled \(ext) save replaced the original")
        } catch is CancellationError {}
        let afterCancel = try Data(contentsOf: url)
        #expect(afterCancel == beforeConflict)
        _ = try editor.save(from: url, revision: saved, to: url, cancel: CancelToken(), progress: { _ in })
        let second = try PSPISOFile(url: url)
        #expect(second.sections == editor.sections)
        let untouched = try payloadSector(at: url)
        #expect(untouched == payload)

        // The title changes before the icon addition fails on the draft.
        try fixture(at: url, full: true)
        let beforeFailure = try Data(contentsOf: url)
        var full = GameFile.iso(try PSPISOFile(url: url))
        try full.setTitle("Partial")
        full.sections["ICON1.PMF"] = Data([1])
        do {
            _ = try full.save(from: url, revision: FileRevision(at: url), to: url,
                              cancel: CancelToken(), progress: { _ in })
            Issue.record("Adding a file to a full directory unexpectedly succeeded")
        } catch PSPISOError.directoryFull("ICON1.PMF") {}
        let afterFailure = try Data(contentsOf: url)
        #expect(afterFailure == beforeFailure)
    }

    @Test static func readOnlySourceAndCorruptHeader() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        try readOnlyCopy(in: folder)
        let corrupt = folder.appendingPathComponent("bad.cso")
        var header = csoHeader(uncompressedLength: 0)
        header.replaceSubrange(8..<16, with: Data(repeating: 0xFF, count: 8))
        try header.write(to: corrupt)
        do {
            _ = try PSPISOFile(url: corrupt)
            Issue.record("Accepted a CSO with an overflowing declared length")
        } catch PSPISOError.damaged {}
    }

    static func readOnlyCopy(in folder: URL) throws {
        let source = folder.appendingPathComponent("readonly.iso")
        let target = folder.appendingPathComponent("copy.iso")
        try fixture(at: source)
        let original = try Data(contentsOf: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: source.path)
        // Windows only knows whether a file can be written to, and says 0o400.
        func permissions() throws -> Int? {
            (try FileManager.default.attributesOfItem(atPath: source.path)[.posixPermissions] as? NSNumber)?.intValue
        }
        let readOnly = try #require(try permissions())
        #expect(readOnly & 0o222 == 0)
        try Data("old target".utf8).write(to: target)
        var editor = GameFile.iso(try PSPISOFile(url: source))
        try editor.setTitle("Copy")
        _ = try editor.save(from: source, revision: FileRevision(at: source), to: target,
                            cancel: CancelToken(), progress: { _ in })
        let copy = try PSPISOFile(url: target)
        let after = try Data(contentsOf: source)
        #expect(copy.sections == editor.sections && after == original)
        #expect(try permissions() == readOnly)
    }

    static func patchWithoutRevisionCheck(_ file: PSPISOFile, at url: URL) throws {
        try SafeOutput.write(to: url) { draft in
            if file.isCompressed {
                try file.writeCompressed(from: url, to: draft, progress: { _ in }, isCancelled: { false })
            } else {
                try FileManager.default.copyItem(at: url, to: draft)
                try file.write(to: draft)
            }
        }
    }

    static func payloadSector(at url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let offset = UInt64(21 * sector)
        if let compressed = try CSOImage(handle: handle) {
            return try compressed.read(sector, at: offset)
        }
        try handle.seek(toOffset: offset)
        return try handle.read(upToCount: sector) ?? Data()
    }

    static func title(_ value: String) -> Data {
        let entry = ParamSFO.Entry(key: "TITLE", format: ParamSFO.formatUTF8,
                                   data: Data((value + "\0").utf8), maxLength: 128)
        return ParamSFO(version: 0x101, entries: [entry]).serialize()
    }

    // A minimal ISO 9660 image with a PSP_GAME directory and an unrelated
    // data file. A CSO fixture starts with plain blocks. Saving it exercises
    // compression of changed blocks and copying of untouched ones.
    static func fixture(at url: URL, full: Bool = false) throws {
        var image = Data(count: 22 * sector)
        func put(_ bytes: Data, at block: Int, offset: Int = 0) {
            let start = block * sector + offset
            image.replaceSubrange(start..<start + bytes.count, with: bytes)
        }
        func both(_ value: Int) -> Data {
            var bytes = Data()
            bytes.appendUInt32LE(UInt32(value))
            bytes.appendUInt32LE(UInt32(value).byteSwapped)
            return bytes
        }
        func record(_ name: String, _ block: Int, size: Int = sector, directory: Bool = false) -> Data {
            var bytes = Data(count: 2)
            bytes.append(both(block))
            bytes.append(both(size))
            bytes.append(Data(count: 7))
            bytes.append(contentsOf: [directory ? 2 : 0, 0, 0, 1, 0, 0, 1, UInt8(name.utf8.count)])
            bytes.append(contentsOf: name.utf8)
            if bytes.count % 2 != 0 { bytes.append(0) }
            bytes[0] = UInt8(bytes.count)
            return bytes
        }
        let root = record("\0", 18, directory: true)
        put(Data([1]) + Data("CD001\u{1}".utf8), at: 16)
        put(both(22), at: 16, offset: 80)
        put(Data([0, 8, 8, 0]), at: 16, offset: 128)
        put(root, at: 16, offset: 156)
        put(Data([255]) + Data("CD001\u{1}".utf8), at: 17)
        put(root + record("\u{1}", 18, directory: true) + record("PSP_GAME", 19, directory: true), at: 18)
        let sfo = title("Original")
        var game = record("\0", 19, directory: true) + record("\u{1}", 18, directory: true)
        game.append(record("DATA.BIN;1", 21))
        game.append(record("PARAM.SFO;1", 20, size: sfo.count))
        if full {
            for i in 0..<43 { game.append(record(String(format: "Z%03d.BIN;1", i), 21)) }
            #expect(game.count == sector)
        }
        put(game, at: 19)
        put(sfo, at: 20)
        put(payload, at: 21)
        if url.pathExtension == "cso" {
            var front = csoHeader(uncompressedLength: image.count)
            let count = image.count / sector
            let start = front.count + (count + 1) * 4
            for block in 0..<count {
                front.appendUInt32LE(UInt32(start + block * sector) | 0x8000_0000)
            }
            front.appendUInt32LE(UInt32(start + image.count))
            image = front + image
        }
        try image.write(to: url)
    }

    static func csoHeader(uncompressedLength: Int) -> Data {
        var header = Data("CISO".utf8)
        header.appendUInt32LE(24)
        header.appendUInt32LE(UInt32(uncompressedLength))
        header.appendUInt32LE(0)
        header.appendUInt32LE(UInt32(sector))
        header.append(contentsOf: [1, 0, 0, 0])
        return header
    }
}
