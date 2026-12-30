#if canImport(EBOOTCore)
@testable import EBOOTCore
#endif
import Foundation
import Testing

struct SaveRegression {
    private static func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    @Test static func cancelledAndSuccessfulPBPOverwrites() throws {
        try withFolder { folder in
            let url = folder.appendingPathComponent("EBOOT.PBP")
            var original = PBPFile.magic
            original.appendUInt32LE(0x10000)
            for _ in 0..<8 { original.appendUInt32LE(40) }
            original.append(Data(repeating: 0x4d, count: 8 * 1024 * 1024))
            try original.write(to: url)
            let opened = try FileRevision(at: url)
            var editor = GameFile.pbp(try PBPFile(url: url))
            editor.sections["ICON1.PMF"] = Data(repeating: 1, count: 2048)

            for threshold in [0.5, 1.0] {
                let token = CancelToken()
                do {
                    _ = try editor.save(from: url, revision: opened, to: url, cancel: token) { progress in
                        if progress >= threshold { token.isCancelled = true }
                    }
                    Issue.record("Published a cancelled PBP")
                } catch is CancellationError {}
                let afterCancel = try Data(contentsOf: url)
                #expect(afterCancel == original)
            }

            let saved = try editor.save(from: url, revision: opened, to: url,
                                        cancel: CancelToken(), progress: { _ in })
            let reloaded = try PBPFile(url: url)
            #expect(GameFile.pbp(reloaded) == editor)
            #expect(try FileRevision(at: url) == saved)
            do {
                _ = try editor.save(from: url, revision: opened, to: url,
                                    cancel: CancelToken(), progress: { _ in })
                Issue.record("Accepted a stale PBP revision")
            } catch SafeOutput.WriteError.changed {}
        }
    }

    @Test static func draftFailureLeavesExistingAndNewDestinationsAlone() throws {
        try withFolder { folder in
            let url = folder.appendingPathComponent("copy.iso")
            let existing = Data("Original".utf8)
            for alreadyExists in [false, true] {
                if alreadyExists { try existing.write(to: url) }
                var draftURL: URL?
                do {
                    try SafeOutput.write(to: url) { draft in
                        draftURL = draft
                        try Data("Partial".utf8).write(to: draft)
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    Issue.record("Ignored a failed write")
                } catch let error as CocoaError where error.code == .fileWriteOutOfSpace {}
                let draft = try #require(draftURL)
                #expect(!FileManager.default.fileExists(atPath: draft.path))
                if alreadyExists {
                    #expect(try Data(contentsOf: url) == existing)
                } else {
                    #expect(!FileManager.default.fileExists(atPath: url.path))
                }
            }
        }
    }

    @Test static func newDestinationAppearsOnlyAtPublication() throws {
        try withFolder { folder in
            let target = folder.appendingPathComponent("New Game.pbp")
            let contents = Data("Complete".utf8)
            for cancel in [true, false] {
                let token = CancelToken()
                do {
                    try SafeOutput.write(to: target, isCancelled: { token.isCancelled }) { draft in
                        try contents.write(to: draft)
                        #expect(!FileManager.default.fileExists(atPath: target.path))
                        token.isCancelled = cancel
                    }
                    #expect(!cancel)
                    #expect(try Data(contentsOf: target) == contents)
                } catch is CancellationError {
                    #expect(cancel)
                    #expect(!FileManager.default.fileExists(atPath: target.path))
                }
            }
        }
    }

    @Test static func exportDoesNotReplaceGameThroughAlias() throws {
        try withFolder { folder in
            let source = folder.appendingPathComponent("game.pbp")
            let link = folder.appendingPathComponent("ICON0.PNG")
            let original = Data("Game".utf8)
            try original.write(to: source)
            try FileManager.default.linkItem(at: source, to: link)
            // On Windows and most Macs, this is another way to write the same name.
            let respelled = folder.appendingPathComponent("GAME.pbp")
            let isSameName = FileManager.default.fileExists(atPath: respelled.path)
            for destination in [source, link] + (isSameName ? [respelled] : []) {
                do {
                    try SafeOutput.export(Data("Picture".utf8), from: source, to: destination)
                    Issue.record("Export overwrote the open game")
                } catch SafeOutput.WriteError.exportOverGame {}
                #expect(try Data(contentsOf: destination) == original)
            }
        }
    }

    @Test static func rejectsDamagedTitleTablesBeforeEditing() throws {
        let original = DiscRegression.title("Title")
        #expect(try ParamSFO(data: original).string(forKey: "TITLE") == "Title")
        // Table offsets, index count, used size, padded size and value offset.
        for offset in [8, 12, 16, 24, 28, 32] {
            var damaged = original
            damaged.replaceSubrange(offset..<(offset + 4), with: repeatElement(UInt8.max, count: 4))
            #expect(throws: PBPError.self) { try ParamSFO(data: damaged) }
        }
        var unterminated = original
        let start = Int(original.readUInt32LE(at: 8))
        let end = Int(original.readUInt32LE(at: 12))
        unterminated.replaceSubrange(start..<end, with: repeatElement(65, count: end - start))
        #expect(throws: PBPError.self) { try ParamSFO(data: unterminated) }
    }

    @Test static func readsATitleTableWithoutItsLastPadding() throws {
        let whole = DiscRegression.title("Title")
        let end = Int(whole.readUInt32LE(at: 12)) + "Title\0".utf8.count
        let table = try ParamSFO(data: whole.prefix(end))
        #expect(table.string(forKey: "TITLE") == "Title")
        #expect(table.serialize() == whole)
        // The title itself has to be there in full.
        #expect(throws: PBPError.self) { try ParamSFO(data: whole.prefix(end - 1)) }
    }

    @Test static func saveAsCreatesANewDiscAndAllowsFurtherEdits() throws {
        try withFolder { folder in
            let source = folder.appendingPathComponent("original.iso")
            let copy = folder.appendingPathComponent("copy.iso")
            try DiscRegression.fixture(at: source)
            let original = try Data(contentsOf: source)
            var editor = GameFile.iso(try PSPISOFile(url: source))
            try editor.setTitle("Copy")
            let revision = try editor.save(from: source, revision: FileRevision(at: source),
                                           to: copy, cancel: CancelToken(), progress: { _ in })
            editor.markSaved()
            try editor.setTitle("Edited Copy")
            _ = try editor.save(from: copy, revision: revision, to: copy,
                                cancel: CancelToken(), progress: { _ in })
            let saved = GameFile.iso(try PSPISOFile(url: copy))
            #expect(saved.title == "Edited Copy")
            #expect(try Data(contentsOf: source) == original)
        }
    }

    @Test static func overlappingSavesKeepTheFirstCommit() throws {
        try withFolder { folder in
            let url = folder.appendingPathComponent("disc.cso")
            let alias = folder.appendingPathComponent("link.cso")
            try Data("Original".utf8).write(to: url)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: url)
            let newer = Data("First completed edit".utf8)
            do {
                try SafeOutput.write(to: url) { slow in
                    try Data("Slow edit".utf8).write(to: slow)
                    try SafeOutput.write(to: alias) { fast in try newer.write(to: fast) }
                }
                Issue.record("The slower save overwrote a newer version")
            } catch SafeOutput.WriteError.changed {}
            #expect(try Data(contentsOf: url) == newer)
            // The link is still one, and still leads there.
            let kind = try FileManager.default.attributesOfItem(atPath: alias.path)[.type] as? FileAttributeType
            #expect(kind == .typeSymbolicLink)
            #expect(try Data(contentsOf: alias) == newer)
        }
    }

    @Test(arguments: ["iso", "cso"])
    static func missingDiscPreservesSaveAsDestination(_ ext: String) throws {
        try withFolder { folder in
            let source = folder.appendingPathComponent("source.\(ext)")
            let destination = folder.appendingPathComponent("copy.\(ext)")
            let existing = Data("Keep this".utf8)
            try existing.write(to: destination)
            try DiscRegression.fixture(at: source)
            let editor = GameFile.iso(try PSPISOFile(url: source))
            let revision = try FileRevision(at: source)
            try FileManager.default.removeItem(at: source)
            do {
                _ = try editor.save(from: source, revision: revision, to: destination,
                                    cancel: CancelToken(), progress: { _ in })
                Issue.record("Saved a missing disc")
            } catch let error as POSIXError where error.code == .ENOENT {}
            #expect(try Data(contentsOf: destination) == existing)
        }
    }
}
