//
//  FileSystem.swift
//  EBOOT Studio
//

import Foundation
#if os(Windows)
import WinSDK
#endif

// What saving safely needs from the system, which each one does its own way.
nonisolated enum FileSystem {
    // Which file a path leads to and when it last changed.
    struct Status: Equatable, Sendable {
        let device: UInt64
        let file: UInt64
        let size: Int64
        let seconds: Int64
        let nanoseconds: Int64
    }

    // Windows keeps upper and lower case in a name but doesn't tell them apart.
    // Macs can too, but they also number their files, which settles it.
    static func isSamePath(_ first: String, _ second: String) -> Bool {
        #if os(Windows)
        return first.lowercased() == second.lowercased()
        #else
        return first == second
        #endif
    }

    static func makeDraftFolder(for target: URL, replacing: Bool) throws -> URL {
        let manager = FileManager.default
        let parent = target.deletingLastPathComponent()
        #if canImport(Darwin)
        // Asking Foundation for a replacement directory for a nonexistent file
        // can create an empty file at that path. Keep new saves beside their
        // destination when possible. A save panel may grant only file access,
        // in which case Foundation must provide a directory on the same volume.
        if replacing || !manager.isWritableFile(atPath: parent.path) {
            return try manager.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                   appropriateFor: target, create: true)
        }
        #endif
        let name = "EBOOT Studio unfinished save \(UUID().uuidString.prefix(8))"
        let folder = parent.appendingPathComponent(name, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }
}

#if os(Windows)

// A failed Windows call, described for the person saving a game.
nonisolated struct WindowsError: LocalizedError {
    let code: Int32

    // Right after the call, before another one can change it.
    static func last() -> WindowsError {
        WindowsError(code: Int32(truncatingIfNeeded: GetLastError()))
    }

    var errorDescription: String? {
        switch code {
        case ERROR_ACCESS_DENIED:
            return "Windows didn’t allow access. The file may be read-only or the folder protected. Choose another place and try again."
        case ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION, ERROR_USER_MAPPED_FILE:
            return "The file is open in another program. Close it there and try again."
        case ERROR_WRITE_PROTECT:
            return "The disk is write-protected."
        case ERROR_DISK_FULL, ERROR_HANDLE_DISK_FULL:
            return "The disk is full."
        case ERROR_NOT_READY, ERROR_DEV_NOT_EXIST, ERROR_NO_SUCH_DEVICE:
            return "The disk isn’t available. Reconnect it and try again."
        default:
            return "Windows couldn’t finish this (error \(code))."
        }
    }
}

nonisolated extension FileSystem {
    // Windows takes paths of 260 characters and longer only in this form.
    private static func withPath<Result>(_ url: URL, _ body: (UnsafePointer<WCHAR>) throws -> Result) rethrows -> Result {
        let path = url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
        return try path.withCString(encodedAs: UTF16.self) { short in
            var full = [WCHAR](repeating: 0, count: Int(GetFullPathNameW(short, 0, nil, nil)) + 1)
            guard full.count > 240 else { return try body(short) }
            let length = GetFullPathNameW(short, DWORD(full.count), &full, nil)
            let text = String(decoding: full.prefix(Int(length)), as: UTF16.self)
            let long = text.hasPrefix(#"\\?\"#) ? text
                : text.hasPrefix(#"\\"#) ? #"\\?\UNC\"# + text.dropFirst(2) : #"\\?\"# + text
            return try long.withCString(encodedAs: UTF16.self, body)
        }
    }

    static func status(of url: URL) throws -> Status {
        try withPath(url) { path in
            // Asking only for attributes works while another program has the file open.
            guard let handle = CreateFileW(path, DWORD(FILE_READ_ATTRIBUTES),
                                           DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                                           DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil),
                  handle != INVALID_HANDLE_VALUE else {
                let error = WindowsError.last()
                throw [ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND].contains(error.code) ? POSIXError(.ENOENT) : error
            }
            defer { CloseHandle(handle) }
            var info = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(handle, &info) else { throw WindowsError.last() }
            guard info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0 else { throw POSIXError(.EINVAL) }
            // Windows counts time in steps of 100 nanoseconds.
            let time = UInt64(info.ftLastWriteTime.dwHighDateTime) << 32 | UInt64(info.ftLastWriteTime.dwLowDateTime)
            return Status(device: UInt64(info.dwVolumeSerialNumber),
                          file: UInt64(info.nFileIndexHigh) << 32 | UInt64(info.nFileIndexLow),
                          size: Int64(info.nFileSizeHigh) << 32 | Int64(info.nFileSizeLow),
                          seconds: Int64(time / 10_000_000), nanoseconds: Int64(time % 10_000_000) * 100)
        }
    }

    static func freeSpace(in folder: URL) -> UInt64? {
        var available = ULARGE_INTEGER()
        guard withPath(folder, { GetDiskFreeSpaceExW($0, &available, nil, nil) }) else { return nil }
        return available.QuadPart
    }

    // Either the whole draft takes the target's name or nothing changes. A
    // virus scanner can hold on to a new file briefly, so allow it two seconds.
    static func publish(_ draft: URL, to target: URL, replacing: Bool) throws {
        let flags = DWORD(MOVEFILE_WRITE_THROUGH) | (replacing ? DWORD(MOVEFILE_REPLACE_EXISTING) : 0)
        for attempt in 1...20 {
            let error = withPath(draft) { from in
                withPath(target) { to in MoveFileExW(from, to, flags) ? nil : WindowsError.last() }
            }
            guard let error else { return }
            guard attempt < 20, [ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION].contains(error.code) else { throw error }
            Sleep(100)
        }
    }
}

#else

nonisolated extension FileSystem {
    static func status(of url: URL) throws -> Status {
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        #if canImport(Darwin)
        let changed = info.st_mtimespec
        #else
        let changed = info.st_mtim
        #endif
        return Status(device: UInt64(truncatingIfNeeded: info.st_dev), file: UInt64(info.st_ino), size: Int64(info.st_size),
                      seconds: Int64(changed.tv_sec), nanoseconds: Int64(changed.tv_nsec))
    }
}

#endif

#if canImport(Darwin)

nonisolated extension FileSystem {
    static func freeSpace(in folder: URL) -> UInt64? {
        var volume = statfs()
        guard statfs(folder.path, &volume) == 0 else { return nil }
        let (available, overflow) = UInt64(volume.f_bavail).multipliedReportingOverflow(by: UInt64(volume.f_bsize))
        return overflow ? nil : available
    }

    static func publish(_ draft: URL, to target: URL, replacing: Bool) throws {
        if replacing {
            _ = try FileManager.default.replaceItemAt(target, withItemAt: draft)
        } else {
            try FileManager.default.moveItem(at: draft, to: target)
        }
    }
}

#elseif !os(Windows)

nonisolated extension FileSystem {
    static func freeSpace(in folder: URL) -> UInt64? {
        var volume = statvfs()
        guard statvfs(folder.path, &volume) == 0 else { return nil }
        let (available, overflow) = UInt64(volume.f_bavail).multipliedReportingOverflow(by: UInt64(volume.f_frsize))
        return overflow ? nil : available
    }

    static func publish(_ draft: URL, to target: URL, replacing: Bool) throws {
        guard replacing else { return try FileManager.default.moveItem(at: draft, to: target) }
        guard rename(draft.path, target.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

#endif
