//
//  GameFile.swift
//  EBOOT Studio
//

import Foundation

// What the editor has open: a PBP or a PSP ISO. Both keep the game's title in
// PARAM.SFO and its artwork in ICON0.PNG, PIC0.PNG and PIC1.PNG, under those
// names in `sections`.
enum GameFile: Equatable {
    case pbp(PBPFile)
    case iso(PSPISOFile)

    var sections: [String: Data] {
        get {
            switch self {
            case .pbp(let file): return file.sections
            case .iso(let file): return file.sections
            }
        }
        set {
            switch self {
            case .pbp(var file):
                file.sections = newValue
                self = .pbp(file)
            case .iso(var file):
                file.sections = newValue
                self = .iso(file)
            }
        }
    }

    // The name shown on the PSP, or nil if the file has no readable PARAM.SFO.
    var title: String? {
        guard let sfoData = sections["PARAM.SFO"], !sfoData.isEmpty,
              let sfo = try? ParamSFO(data: sfoData) else { return nil }
        return sfo.string(forKey: "TITLE")
    }

    mutating func setTitle(_ newTitle: String) throws {
        guard let sfoData = sections["PARAM.SFO"], !sfoData.isEmpty else {
            throw PBPError.invalidHeader("This file has no PARAM.SFO to edit.")
        }
        var sfo = try ParamSFO(data: sfoData)
        sfo.setString(newTitle, forKey: "TITLE")
        sections["PARAM.SFO"] = sfo.serialize()
    }

    // Whether the file is already in the format `section` holds, going by how
    // it begins, so that a long video doesn't have to be read to find out.
    static func isReadyMade(_ url: URL, for section: String) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let start = try? handle.read(upToCount: 64 * 1024) else { return false }
        switch section {
        case "ICON1.PMF": return start.starts(with: PMFInspector.signature)
        case "SND0.AT3": return AT3Inspector.info(start) != nil
        default: return true
        }
    }

    // Makes sure `data` is the kind of file `section` holds: a PNG the size of
    // the image it replaces, a 144 × 80 PMF video, or ATRAC3 audio.
    static func check(_ data: Data, for section: String, replacing current: Data) throws {
        switch section {
        case "ICON1.PMF":
            guard PMFInspector.isComplete(data), let size = PMFInspector.dimensions(data) else { throw PBPError.notAPMF }
            guard size.width == 144, size.height == 80 else {
                throw PBPError.wrongVideoSize(width: size.width, height: size.height)
            }
        case "SND0.AT3":
            guard AT3Inspector.isComplete(data) else { throw PBPError.notAnAT3 }
        default:
            guard let newSize = PNGInspector.dimensions(data) else { throw PBPError.notAPNG }
            if let currentSize = PNGInspector.dimensions(current), currentSize != newSize {
                throw PBPError.dimensionMismatch(
                    expectedWidth: currentSize.width,
                    expectedHeight: currentSize.height,
                    gotWidth: newSize.width,
                    gotHeight: newSize.height
                )
            }
        }
    }
}
