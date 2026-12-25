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
// for the lifetime of a window. stat follows links to the actual game.
nonisolated struct FileRevision: Equatable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    let size: off_t
    private let seconds: Int
    private let nanoseconds: Int

    init(at url: URL) throws {
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
    }

    func identifiesSameFile(as other: FileRevision) -> Bool {
        device == other.device && inode == other.inode
    }
}

nonisolated enum SafeOutput {
    enum WriteError: LocalizedError {
        case changed
        case incomplete
        case insufficientSpace(required: UInt64, available: UInt64)

        var errorDescription: String? {
            switch self {
            case .changed:
                return "The file changed on disk. Reopen it to see the latest version before saving."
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
        var volume = statfs()
        guard statfs(file.deletingLastPathComponent().path, &volume) == 0 else { return }
        let (available, overflow) = UInt64(volume.f_bavail).multipliedReportingOverflow(by: UInt64(volume.f_bsize))
        if !overflow, bytes > available {
            throw WriteError.insufficientSpace(required: bytes, available: available)
        }
    }

    private static let commitLock = NSLock()

    static func isSameFile(_ first: URL, _ second: URL) -> Bool {
        if first.resolvingSymlinksInPath().standardizedFileURL.path ==
            second.resolvingSymlinksInPath().standardizedFileURL.path { return true }
        guard let a = try? FileRevision(at: first), let b = try? FileRevision(at: second) else { return false }
        return a.identifiesSameFile(as: b)
    }

    private static func revision(at url: URL) throws -> FileRevision? {
        do { return try FileRevision(at: url) }
        catch let error as POSIXError where error.code == .ENOENT { return nil }
    }

    // The draft lives in a private directory on the destination volume. All
    // fallible work, including cancellation checks, happens before publication.
    @discardableResult
    static func write(to destination: URL, isCancelled: () -> Bool = { false },
                      _ body: (URL) throws -> Void) throws -> FileRevision {
        if isCancelled() { throw CancellationError() }
        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
        let manager = FileManager.default
        let target = destination.resolvingSymlinksInPath()
        let original = try revision(at: target)
        let folder = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                     appropriateFor: target, create: true)
        defer { try? manager.removeItem(at: folder) }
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
            if original != nil {
                _ = try manager.replaceItemAt(target, withItemAt: draft)
            } else {
                try manager.moveItem(at: draft, to: target)
            }
            // A failure to fetch metadata after publication must never turn a
            // successful save into a reported failure.
            return (try? FileRevision(at: target)) ?? completed
        }
    }
}
