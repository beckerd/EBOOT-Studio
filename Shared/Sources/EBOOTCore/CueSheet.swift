//
//  CueSheet.swift
//  EBOOT Studio
//
//  CUE parsing and PSISO table of contents based on pop-fe (LGPL-2.1).
//

import Foundation

struct CueSheet {
    enum TrackMode: String {
        case mode1_2352 = "MODE1/2352"
        case mode2_2352 = "MODE2/2352"
        case audio = "AUDIO"

        var control: UInt8 { self == .audio ? 0x01 : 0x41 }
    }

    struct Track {
        let number: Int
        let mode: TrackMode
        let file: Int
        var index00: Int?
        var index01: Int?
        var pregap: Int?
    }

    var files: [URL] = []
    var tracks: [Track] = []

    var hasAudio: Bool { tracks.contains { $0.mode == .audio } }
    // PSISO's ATRAC entry zero is track 2, followed by each successive
    // audio track. Preserve raw CD audio for layouts with extra data tracks.
    var canEncodeAudio: Bool { hasAudio && tracks.dropFirst().allSatisfy { $0.mode == .audio } }

    // CUE names are metadata, never permission to open a path. Keep the
    // original security-scoped URL of each explicitly selected file.
    func orderedImages(_ selected: [URL]) throws -> [URL] {
        var paths: [String: [URL]] = [:]
        var names: [String: [URL]] = [:]
        for url in selected {
            let aliases = url.pathExtension.lowercased() == "ecm" ? [url, url.deletingPathExtension()] : [url]
            for alias in aliases {
                paths[alias.standardizedFileURL.path.lowercased(), default: []].append(url)
                names[alias.lastPathComponent.lowercased(), default: []].append(url)
            }
        }
        var result: [URL] = []
        var used: Set<URL> = []
        for file in files {
            let candidates = paths[file.path.lowercased()] ?? names[file.lastPathComponent.lowercased()]
            guard let candidates, let candidate = candidates.first else {
                throw CueError.missingReferencedFile(file.lastPathComponent)
            }
            guard candidates.count == 1, used.insert(candidate).inserted else {
                throw CueError.malformed("Cannot uniquely match \(file.lastPathComponent) to a selected image.")
            }
            result.append(candidate)
        }
        if let unused = selected.first(where: { !used.contains($0) }) {
            throw CueError.malformed("\(unused.lastPathComponent) is not listed in this CUE. Select only this disc’s files.")
        }
        return result
    }
}

enum CueError: LocalizedError {
    case unsupported(String)
    case malformed(String)
    case missingReferencedFile(String)

    var errorDescription: String? {
        switch self {
        case .unsupported(let item):
            return "Unsupported CUE layout (\(item)). Use a raw 2352-byte BIN/CUE rip."
        case .malformed(let reason):
            return "Invalid CUE. \(reason)"
        case .missingReferencedFile(let name):
            return "Add \(name) to this disc. It is referenced by the CUE."
        }
    }
}

enum CueParser {
    static func parse(url cueURL: URL) throws -> CueSheet {
        var text = decodeText(try Data(contentsOf: cueURL))
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let folder = cueURL.deletingLastPathComponent()
        var sheet = CueSheet()

        for row in text.split(whereSeparator: \.isNewline) {
            let tokens = row.split(whereSeparator: \.isWhitespace)
            guard let keyword = tokens.first else { continue }
            let issue = CueError.malformed(String(row.prefix(120)))
            switch keyword.uppercased() {
            case "FILE":
                guard tokens.count >= 3, sheet.files.count < 99,
                      sheet.files.isEmpty || sheet.tracks.last?.file == sheet.files.count - 1 else { throw issue }
                guard tokens.last?.uppercased() == "BINARY" else { throw CueError.unsupported(String(row.prefix(120))) }
                let range = keyword.endIndex..<tokens[tokens.count - 1].startIndex
                var name = String(row[range]).trimmingCharacters(in: .whitespaces)
                if name.hasPrefix("\"") {
                    guard name.count > 2, name.hasSuffix("\"") else { throw issue }
                    name = String(name.dropFirst().dropLast())
                }
                guard !name.isEmpty, !name.contains("\0") else { throw issue }
                name = name.replacingOccurrences(of: "\\", with: "/")
                sheet.files.append(URL(fileURLWithPath: name, isDirectory: false, relativeTo: folder).standardizedFileURL)
            case "TRACK":
                guard tokens.count == 3, !sheet.files.isEmpty,
                      let number = Int(tokens[1]), number == sheet.tracks.count + 1, number <= 99 else { throw issue }
                guard let mode = CueSheet.TrackMode(rawValue: tokens[2].uppercased()) else {
                    throw CueError.unsupported(String(tokens[2]))
                }
                guard number != 1 || mode != .audio else { throw CueError.unsupported("audio-only disc") }
                sheet.tracks.append(.init(number: number, mode: mode, file: sheet.files.count - 1))
            case "INDEX", "PREGAP":
                guard let index = sheet.tracks.indices.last,
                      sheet.tracks[index].file == sheet.files.count - 1 else { throw issue }
                let track = sheet.tracks[index]
                if keyword.uppercased() == "PREGAP" {
                    guard tokens.count == 2, track.pregap == nil, track.index00 == nil, track.index01 == nil else {
                        throw issue
                    }
                    sheet.tracks[index].pregap = try frames(tokens[1])
                } else {
                    guard tokens.count == 3, let point = Int(tokens[1]), track.index01 == nil else { throw issue }
                    switch point {
                    case 0 where track.index00 == nil && track.pregap == nil:
                        sheet.tracks[index].index00 = try frames(tokens[2])
                    case 1:
                        let start = try frames(tokens[2])
                        guard start >= (track.index00 ?? 0) else { throw issue }
                        sheet.tracks[index].index01 = start
                    default: throw CueError.unsupported(String(row.prefix(120)))
                    }
                }
            case "REM", "TITLE", "PERFORMER", "CATALOG", "ISRC", "SONGWRITER", "CDTEXTFILE":
                // Titles, performer, catalog numbers and REM comments are
                // descriptive fields. They do not affect sector placement.
                continue
            default:
                throw CueError.unsupported(String(row.prefix(120)))
            }
        }
        guard let last = sheet.tracks.last, last.file == sheet.files.count - 1 else {
            throw CueError.malformed("Every FILE must include at least one TRACK.")
        }
        for track in sheet.tracks where track.index01 == nil {
            throw CueError.malformed("Track \(track.number) has no INDEX 01.")
        }
        return sheet
    }

    private static func frames(_ text: Substring) throws -> Int {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, let m = Int(parts[0]), (0..<100).contains(m),
              let s = Int(parts[1]), (0..<60).contains(s),
              let f = Int(parts[2]), (0..<75).contains(f) else {
            throw CueError.malformed("Invalid timestamp \(text).")
        }
        return (m * 60 + s) * 75 + f
    }

    private static func decodeText(_ data: Data) -> String {
        if data.starts(with: [0xff, 0xfe]) { return String(data: data, encoding: .utf16LittleEndian) ?? "" }
        if data.starts(with: [0xfe, 0xff]) { return String(data: data, encoding: .utf16BigEndian) ?? "" }
        if data.count >= 8 {
            let sample = min(data.count, 256)
            let zeros = stride(from: 1, to: sample, by: 2).filter { data[$0] == 0 }.count
            if Double(zeros) / Double(sample / 2) > 0.8, let text = String(data: data, encoding: .utf16LittleEndian) {
                return text
            }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? ""
    }
}
