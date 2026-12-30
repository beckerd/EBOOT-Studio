#if canImport(EBOOTCore)
@testable import EBOOTCore
#endif
import Foundation
import Testing

struct ClipEditRegression {
    private static func temporarySource() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    @Test static func changedOrMissingSourceCannotBeReused() throws {
        let url = try temporarySource()
        defer { try? FileManager.default.removeItem(at: url) }
        let edit = try ClipEdit(url: url)
        try edit.checkSource()
        try Data([4, 5, 6, 7]).write(to: url)
        #expect(throws: ClipEdit.SourceUnavailable.self) { try edit.checkSource() }
        let replacement = try ClipEdit(url: url)
        try replacement.checkSource()
        try FileManager.default.removeItem(at: url)
        #expect(throws: ClipEdit.SourceUnavailable.self) { try replacement.checkSource() }
    }

    @Test static func draftPreservesAppliedTrimAndFraming() throws {
        let url = try temporarySource()
        defer { try? FileManager.default.removeItem(at: url) }
        let trim = VideoTrim(start: 12.34, duration: 4.56, framing: .init(zoom: 2, x: 0.2, y: 0.7))
        var applied = try ClipEdit(url: url)
        applied.trim = trim
        var draft = applied
        #expect(draft.url == url && draft.trim == trim)
        draft.trim.framing.zoom = 3
        #expect(!applied.shouldRetimeMusic(for: draft.trim, current: applied))
        draft.trim.start += 0.01
        #expect(applied.shouldRetimeMusic(for: draft.trim, current: applied))
        #expect(applied.trim == trim)
    }

    @Test static func onlySharedMusicFollowsATimingChange() throws {
        let url = try temporarySource()
        defer { try? FileManager.default.removeItem(at: url) }
        let icon = try ClipEdit(url: url)
        var music = icon
        let shorter = VideoTrim(duration: 10)
        #expect(!icon.shouldRetimeMusic(for: icon.trim, current: music))
        #expect(icon.shouldRetimeMusic(for: shorter, current: music))
        music.trim.start += 1
        #expect(!icon.shouldRetimeMusic(for: shorter, current: music))
        music.trim = VideoTrim(duration: 12)
        #expect(!icon.shouldRetimeMusic(for: shorter, current: music))
        let separateImport = try ClipEdit(url: url)
        #expect(!icon.shouldRetimeMusic(for: shorter, current: separateImport))
        #expect(!icon.shouldRetimeMusic(for: shorter, current: nil))
    }
}
