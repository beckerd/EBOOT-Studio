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
}
