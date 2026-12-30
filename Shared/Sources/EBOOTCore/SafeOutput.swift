//
//  SafeOutput.swift
//  EBOOT Studio
//

import Foundation

// Shared by the UI and the worker doing the I/O. A cancellation request
// never removes the destination, even if it arrives during the final rename.
nonisolated final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        get { lock.withLock { cancelled } }
        set { lock.withLock { cancelled = newValue } }
    }
}

// Read fresh attributes instead of URL resource values, which can be cached
// for the lifetime of a window. This follows links to the actual game.
nonisolated struct FileRevision: Equatable, Sendable {
    private let status: FileSystem.Status
    var size: Int64 { status.size }

    init(at url: URL) throws {
        status = try FileSystem.status(of: url)
    }

    // Some network drives give every file the number zero.
    func identifiesSameFile(as other: FileRevision) -> Bool {
        status.file != 0 && status.device == other.status.device && status.file == other.status.file
    }
}

nonisolated enum SafeOutput {
    enum WriteError: LocalizedError {
        case changed
        case incomplete
        case exportOverGame
        case insufficientSpace(required: UInt64, available: UInt64)

        var errorDescription: String? {
            switch self {
            case .changed:
                return "The file changed on disk. Reopen it to see the latest version before saving."
            case .exportOverGame:
                return "Choose a different name or folder. Exporting here would overwrite the open game."
            case .insufficientSpace(let required, let available):
                func size(_ bytes: UInt64) -> String {
                    Int64(clamping: bytes).formatted(.byteCount(style: .file))
                }
                return "There isn’t enough free space to save safely. The new file needs about \(size(required)), and \(size(available)) is available. Free up space or choose another disk."
            case .incomplete:
                return "The file is incomplete. Check the source and available disk space, then try again."
            }
        }
    }

    // Check the actual destination volume. Some network volumes do not
    // expose capacity, so writes must still handle errors from the file system.
    static func requireSpace(bytes: UInt64, at file: URL) throws {
        guard let available = FileSystem.freeSpace(in: file.deletingLastPathComponent()) else { return }
        if bytes > available {
            throw WriteError.insufficientSpace(required: bytes, available: available)
        }
    }

    private static let commitLock = NSLock()

    static func isSameFile(_ first: URL, _ second: URL) -> Bool {
        if FileSystem.isSamePath(first.resolvingSymlinksInPath().standardizedFileURL.path,
                                 second.resolvingSymlinksInPath().standardizedFileURL.path) { return true }
        guard let a = try? FileRevision(at: first), let b = try? FileRevision(at: second) else { return false }
        return a.identifiesSameFile(as: b)
    }

    private static func revision(at url: URL) throws -> FileRevision? {
        do { return try FileRevision(at: url) }
        catch let error as POSIXError where error.code == .ENOENT { return nil }
    }

    static func export(_ data: Data, from source: URL, to destination: URL) throws {
        guard !data.isEmpty else { throw WriteError.incomplete }
        try write(to: destination) { draft in
            guard !isSameFile(source, destination) else { throw WriteError.exportOverGame }
            try requireSpace(bytes: UInt64(data.count), at: draft)
            try data.write(to: draft)
        }
    }

    // The draft lives in a private directory on the destination volume. All
    // fallible work, including cancellation checks, happens before publication.
    @discardableResult
    static func write(to destination: URL, isCancelled: () -> Bool = { false },
                      _ body: (URL) throws -> Void) throws -> FileRevision {
        if isCancelled() { throw CancellationError() }
        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
        let target = destination.resolvingSymlinksInPath()
        let original = try revision(at: target)
        let folder = try FileSystem.makeDraftFolder(for: target, replacing: original != nil)
        defer { try? FileManager.default.removeItem(at: folder) }
        let draft = folder.appendingPathComponent(target.lastPathComponent)
        try body(draft)
        if isCancelled() { throw CancellationError() }
        let completed = try FileRevision(at: draft)
        guard completed.size > 0 else { throw WriteError.incomplete }

        // Two windows can prepare drafts in parallel. Only one may replace
        // the version they both started with.
        return try commitLock.withLock {
            guard try revision(at: target) == original else { throw WriteError.changed }
            if isCancelled() { throw CancellationError() }
            try FileSystem.publish(draft, to: target, replacing: original != nil)
            // A failure to fetch metadata after publication must never turn a
            // successful save into a reported failure.
            return (try? FileRevision(at: target)) ?? completed
        }
    }
}
