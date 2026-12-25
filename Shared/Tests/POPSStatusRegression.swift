#if canImport(EBOOTCore)
@testable import EBOOTCore
#endif
import Foundation
import Testing

struct POPSStatusRegression {
    private static let full = Data([0x70, 0, 7, 6, 0, 0, 6, 6]) + Data(count: 264)
    private static let short = Data([0x60, 0, 7, 6, 0, 0, 6, 6]) + Data(count: 132)

    @Test static func directDisc() throws {
        #expect(try pbp(disc()).popsProfiles == [false])
        for profile in [short, full] {
            let data = disc(profile).prefix(0x420 + profile.count)
            #expect(try pbp(data).popsProfiles == [true])
            #expect(try pbp(data.dropLast()).popsProfiles == nil)
        }
        let custom = Data(repeating: 0x35, count: 272)
        #expect(try pbp(disc(custom)).popsProfiles == [true])
        var unrelated = disc(custom)
        unrelated[0x530] = 1
        #expect(try pbp(unrelated).popsProfiles == nil)
    }

    @Test static func titleTableInDiscOrder() throws {
        #expect(try pbp(title([disc(short)])).popsProfiles == [true])
        let data = title([disc(), disc(full), disc(), disc(short), disc()])
        var file = try pbp(data)
        let expected = [false, true, false, true, false]
        #expect(file.popsProfiles == expected)
        // PSAR addresses are relative to the section even on a Data slice.
        file.sections["DATA.PSAR"] = (Data(count: 13) + data).dropFirst(13)
        #expect(file.popsProfiles == expected)
    }

    @Test static func unrecognizedOrIncompleteHeaders() throws {
        let valid = title([disc(full), disc()])
        for data in [Data(), Data(count: 0xc00), title([]), valid.prefix(0x213),
                     title([disc(full).prefix(0x52f), disc()]), title([disc(), Data(count: 0xc00)])] {
            #expect(try pbp(data).popsProfiles == nil)
        }
        for value in [UInt32(0), 0x80, 0x1000, .max] {
            var copy = valid
            var bytes = Data()
            bytes.appendUInt32LE(value)
            copy.replaceSubrange(0x200..<0x204, with: bytes)
            #expect(try pbp(copy).popsProfiles == nil)
        }
    }

    private static func pbp(_ psar: Data) throws -> PBPFile {
        var data = PBPFile.magic
        data.appendUInt32LE(0x10000)
        for _ in PBPFile.sectionNames { data.appendUInt32LE(UInt32(PBPFile.headerSize)) }
        data.append(psar)
        return try PBPFile(data: data)
    }

    private static func disc(_ profile: Data = Data()) -> Data {
        var data = Data(count: 0xc00)
        data.replaceSubrange(0..<12, with: "PSISOIMG0000".utf8)
        data[0x400] = 0x5f
        data[0x405] = 0x5f
        data[0xbfe] = 0x10
        data.replaceSubrange(0x420..<0x420 + profile.count, with: profile)
        return data
    }

    private static func title(_ discs: [Data]) -> Data {
        var data = Data(count: 0x400)
        data.replaceSubrange(0..<16, with: "PSTITLEIMG000000".utf8)
        for (index, disc) in discs.enumerated() {
            var offset = Data()
            offset.appendUInt32LE(UInt32(data.count))
            let slot = 0x200 + index * 4
            data.replaceSubrange(slot..<slot + 4, with: offset)
            data.append(disc)
        }
        return data
    }
}
