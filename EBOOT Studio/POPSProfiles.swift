//
//  POPSProfiles.swift
//  EBOOT Studio
//

import CryptoKit
import Foundation

// The build script indexes pop-fe's PSP settings by the SHA-256 of the
// uppercase disc serial. No paths, titles or network lookup are needed.
nonisolated struct POPSProfiles: Sendable {
    private final class Resources {}
    private let entries: [String: Data]?

    static let bundled: POPSProfiles = {
        let url = Bundle(for: Resources.self).url(forResource: "POPSProfiles", withExtension: "bin")
        return POPSProfiles(data: url.flatMap { try? Data(contentsOf: $0) })
    }()

    init(data: Data?) {
        entries = data.flatMap { try? PropertyListDecoder().decode([String: Data].self, from: $0) }
    }

    // Never match a guessed, truncated, or padded ID. A manually entered
    // serial can supply a missing ID if it has the complete expected form.
    func profile(for id: String) throws -> Data? {
        guard let entries, !entries.isEmpty else { throw PSXConversionError.profileLibrary }
        let serial = id.uppercased().replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "").replacingOccurrences(of: ".", with: "")
        guard serial.wholeMatch(of: #/[A-Z]{4}[0-9]{5}/#) != nil else { return nil }
        let key = SHA256.hash(data: Data(serial.utf8)).map { String(format: "%02x", $0) }.joined()
        guard let bytes = entries[key] else { return nil }
        guard (bytes.count == 140 && bytes.readUInt32LE(at: 0) == 0x06070060)
                || (bytes.count == 272 && bytes.readUInt32LE(at: 0) == 0x06070070),
              bytes.readUInt32LE(at: 4) == 0x06060000 else { throw PSXConversionError.profileLibrary }
        return bytes
    }
}
