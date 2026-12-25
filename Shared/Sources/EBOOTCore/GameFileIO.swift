//
//  GameFileIO.swift
//  EBOOT Studio
//

import Foundation

extension GameFile {
    // Reads a PBP in pieces, so that opening one from a slow memory card can
    // show how far it is and be cancelled.
    static func openPBP(at url: URL, cancel: CancelToken,
                        progress: (Double) -> Void) throws -> (PBPFile, FileRevision) {
        let revision = try FileRevision(at: url)
        let total = Int(revision.size)
        guard total > 0 else { throw PBPError.invalidHeader("File is empty.") }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var data = Data()
        data.reserveCapacity(total)
        while data.count < total {
            if cancel.isCancelled { throw CancellationError() }
            guard let chunk = try input.read(upToCount: min(chunkSize, total - data.count)), !chunk.isEmpty else {
                throw SafeOutput.WriteError.incomplete
            }
            data.append(chunk)
            progress(Double(data.count) / Double(total))
        }
        if cancel.isCancelled { throw CancellationError() }
        guard try FileRevision(at: url) == revision else { throw SafeOutput.WriteError.changed }
        return (try PBPFile(data: data), revision)
    }

    // Reads the few files of a PSP disc image that the editor works with.
    static func openDisc(at url: URL) throws -> (PSPISOFile, FileRevision) {
        let revision = try FileRevision(at: url)
        let file = try PSPISOFile(url: url)
        guard try FileRevision(at: url) == revision else { throw SafeOutput.WriteError.changed }
        return (file, revision)
    }

    // Keep the editor's baseline at the last successful save. Failed saves
    // leave the edits and the opening revision available for a retry.
    mutating func markSaved() {
        if case .iso(var iso) = self {
            iso.markSaved()
            self = .iso(iso)
        }
    }

    func save(from source: URL, revision: FileRevision, to destination: URL,
              cancel: CancelToken, progress: (Double) -> Void) throws -> FileRevision {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        return try SafeOutput.write(to: destination, isCancelled: { cancel.isCancelled }) { draft in
            switch self {
            case .pbp(let pbp):
                // PBPs are held in memory, so Save As can recover a document
                // even when the device it came from has been disconnected.
                if SafeOutput.isSameFile(source, destination),
                   try FileRevision(at: source) != revision { throw SafeOutput.WriteError.changed }
                try Self.writePBP(pbp, to: draft, cancel: cancel, progress: progress)
            case .iso(let iso):
                guard try FileRevision(at: source) == revision else { throw SafeOutput.WriteError.changed }
                if iso.isCompressed {
                    try iso.writeCompressed(from: source, to: draft,
                                            progress: { progress($0 * 0.95) },
                                            isCancelled: { cancel.isCancelled })
                } else {
                    try Self.copyISO(from: source, to: draft, size: revision.size, patchSpace: iso.patchSpace,
                                     cancel: cancel, progress: { progress($0 * 0.9) })
                    if cancel.isCancelled { throw CancellationError() }
                    try iso.write(to: draft)
                }
                if cancel.isCancelled { throw CancellationError() }
                guard try FileRevision(at: source) == revision else { throw SafeOutput.WriteError.changed }
                let verified = try PSPISOFile(url: draft)
                guard verified.isCompressed == iso.isCompressed, verified.sections == iso.sections else {
                    throw SafeOutput.WriteError.incomplete
                }
            }
        }
    }

    private static let chunkSize = 4 * 1024 * 1024

    private static func writePBP(_ pbp: PBPFile, to draft: URL,
                                 cancel: CancelToken, progress: (Double) -> Void) throws {
        let parts = try pbp.serializedParts()
        let total = parts.reduce(0) { $0 + $1.count }
        try SafeOutput.requireSpace(bytes: UInt64(total), at: draft)
        let output = try createDraft(draft)
        defer { try? output.close() }
        var written = 0
        for data in parts {
            var offset = data.startIndex
            while offset < data.endIndex {
                if cancel.isCancelled { throw CancellationError() }
                let end = min(offset + chunkSize, data.endIndex)
                try output.write(contentsOf: data[offset..<end])
                written += end - offset
                offset = end
                progress(Double(written) / Double(total))
            }
        }
        try output.synchronize()
        try output.close()
        guard try FileRevision(at: draft).size == total else { throw SafeOutput.WriteError.incomplete }
    }

    private static func createDraft(_ url: URL) throws -> FileHandle {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        return try FileHandle(forWritingTo: url)
    }

    // APFS clones share the original's unchanged blocks. Other volumes need
    // a streamed copy, which must reach the expected size before patching.
    private static func copyISO(from source: URL, to draft: URL, size: Int64, patchSpace: UInt64,
                                cancel: CancelToken, progress: (Double) -> Void) throws {
        #if canImport(Darwin)
        let original = source.resolvingSymlinksInPath()
        if clonefile(original.path, draft.path, 0) == 0 {
            try SafeOutput.requireSpace(bytes: patchSpace, at: draft)
            // A read-only source produces a read-only clone. Grant write
            // permission only on our private copy.
            let manager = FileManager.default
            let attributes = try manager.attributesOfItem(atPath: draft.path)
            if let mode = attributes[.posixPermissions] as? NSNumber, mode.intValue & 0o200 == 0 {
                try manager.setAttributes([.posixPermissions: mode.intValue | 0o200], ofItemAtPath: draft.path)
            }
            progress(1)
            return
        }
        #endif

        try SafeOutput.requireSpace(bytes: UInt64(size) + patchSpace, at: draft)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try createDraft(draft)
        defer { try? output.close() }
        var copied: Int64 = 0
        while copied < size {
            if cancel.isCancelled { throw CancellationError() }
            try autoreleasepool {
                let count = min(chunkSize, Int(size - copied))
                guard let chunk = try input.read(upToCount: count), !chunk.isEmpty else {
                    throw SafeOutput.WriteError.incomplete
                }
                try output.write(contentsOf: chunk)
                copied += Int64(chunk.count)
            }
            progress(Double(copied) / Double(size))
        }
        try output.close()
    }
}
