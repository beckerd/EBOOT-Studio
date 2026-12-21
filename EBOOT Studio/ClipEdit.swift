//
//  ClipEdit.swift
//  EBOOT Studio
//

import Foundation

// Window-local editing information. Only the converted media goes into a save.
nonisolated struct ClipEdit: Sendable {
    let url: URL
    var trim = VideoTrim()
    private let revision: FileRevision
    private let importID = UUID()

    init(url: URL) throws {
        self.url = url
        revision = try FileRevision(at: url)
    }

    struct SourceUnavailable: LocalizedError {
        var errorDescription: String? {
            "The original media file is unavailable or has changed. Use Replace… to choose it again. Your current clip is unchanged."
        }
    }

    func checkSource() throws {
        guard (try? FileRevision(at: url)) == revision else { throw SourceUnavailable() }
    }

    // Only offer an updated soundtrack when the previous cut supplied both
    // slots. Reframing, removing music or editing it separately leaves it alone.
    func shouldRetimeMusic(for next: VideoTrim, current: ClipEdit?) -> Bool {
        guard let current, current.importID == importID,
              current.trim.start == trim.start, current.trim.duration == trim.duration else { return false }
        return next.start != trim.start || next.duration != trim.duration
    }
}
