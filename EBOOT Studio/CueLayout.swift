//
//  CueLayout.swift
//  EBOOT Studio
//

import Foundation

// Resolve track positions only once ECM files have been decoded. INDEX
// positions are relative to the current FILE. An INDEX 00 gap is already
// in the source, while a PREGAP needs additional sectors in the output.
struct CueLayout {
    struct Gap {
        let startByte: Int
        let endByte: Int
    }

    struct AudioTrack {
        let number: Int
        let file: Int
        let bytes: Range<Int>
    }

    static let sectorSize = 2352
    let toc: Data
    let byteCount: Int
    private(set) var gaps: [Gap] = []
    private(set) var audio: [AudioTrack] = []

    init(sheet: CueSheet, sizes: [Int]) throws {
        guard sheet.files.count == sizes.count, let last = sheet.tracks.last else {
            throw CueError.malformed("Missing track files.")
        }
        let sector = Self.sectorSize
        var bases = [Int]()
        var total = 0
        for bytes in sizes {
            guard bytes > 0, bytes.isMultiple(of: sector) else {
                throw CueError.malformed("Each BIN must contain complete 2352-byte sectors.")
            }
            bases.append(total)
            total += bytes / sector
        }
        let leadIn = 150
        var inserted = 0
        var previous = -1
        var entries = Data()
        for (index, track) in sheet.tracks.enumerated() {
            let file = track.file
            guard let start = track.index01, start < sizes[file] / sector,
                  bases[file] + (track.index00 ?? start) > previous else {
                throw CueError.malformed("Track \(track.number) lies outside its BIN or overlaps the previous track.")
            }
            if index == 0 && (start != 0 || ![0, leadIn].contains(track.pregap ?? 0)) {
                throw CueError.unsupported("nonstandard first-track lead-in")
            }
            previous = bases[file] + start
            let beforeGap = bases[file] + (track.index00 ?? start) + inserted
            if index > 0, let gap = track.pregap, gap > 0 {
                gaps.append(Gap(startByte: beforeGap * sector, endByte: (beforeGap + gap) * sector))
                inserted += gap
            }
            let position = bases[file] + start + inserted
            guard total + inserted + leadIn < 100 * 60 * 75 else {
                throw CueError.unsupported("disc exceeds 99:59:74")
            }

            // Each 10-byte PSISO row holds the control byte, BCD track
            // number and two MSF positions. Keep the stock first-track
            // marker (00:02:01) for the lead-in absent from the image.
            entries.append(contentsOf: [track.mode.control, 0, Self.bcd(track.number)])
            entries.append(contentsOf: index == 0 ? [0, 2, 1] : Self.time(beforeGap + leadIn))
            entries.append(0)
            entries.append(contentsOf: Self.time(position + leadIn))

            if track.mode == .audio {
                var end = sizes[file] / sector
                if index + 1 < sheet.tracks.count, sheet.tracks[index + 1].file == file {
                    let next = sheet.tracks[index + 1]
                    end = next.index00 ?? next.index01 ?? 0
                }
                guard start < end else { throw CueError.malformed("Audio track \(track.number) has no samples.") }
                audio.append(.init(number: track.number, file: file, bytes: start * sector ..< end * sector))
            }
        }

        byteCount = (total + inserted) * sector
        // The lead-out is based on the exact disc length, before padding
        // the last compressed block to 16 sectors.
        var header = Data([0x41, 0, 0xA0, 0, 0, 0, 0, 1, 0x20, 0])
        header.append(contentsOf: [last.mode.control, 0, 0xA1, 0, 0, 0, 0, Self.bcd(last.number), 0, 0])
        header.append(contentsOf: [last.mode.control, 0, 0xA2, 0, 0, 0, 0])
        header.append(contentsOf: Self.time(total + inserted + leadIn))
        toc = header + entries
    }

    private static func bcd(_ value: Int) -> UInt8 {
        UInt8(value / 10 * 16 + value % 10)
    }

    private static func time(_ sector: Int) -> [UInt8] {
        [bcd(sector / 4500), bcd(sector / 75 % 60), bcd(sector % 75)]
    }
}
