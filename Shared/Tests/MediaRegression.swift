#if canImport(EBOOTCore)
@testable import EBOOTCore
#endif
import Foundation
import Testing

struct MediaRegression {
    @Test static func checkPMF() throws {
        let picture = PMFWriter.Picture(data: Data([0, 0, 0, 1, 0x65, 0x80]), startsGroup: true)
        let video = try PMFWriter.file([picture])
        #expect(PMFInspector.isComplete(video))
        #expect(PMFInspector.dimensions(video.prefix(146))?.width == 144)
        for length in [0, 4, 146, 2048, video.count - 1] {
            #expect(!PMFInspector.isComplete(video.prefix(length)), "Accepted truncated video")
        }
        var damaged = video
        damaged.replaceSubrange(12..<16, with: Data(count: 4))
        #expect(!PMFInspector.isComplete(damaged), "Accepted an empty MPEG stream")
        damaged = video
        damaged.replaceSubrange(8..<12, with: Data(repeating: 0xff, count: 4))
        #expect(!PMFInspector.isComplete(damaged), "Accepted an out-of-bounds stream")
    }

    @Test static func checkAT3() throws {
        let sound = try AT3Encoder.file(fromStereo44k: [Int16](repeating: 0, count: 16_384))
        #expect(AT3Inspector.isComplete(sound))
        #expect(AT3Inspector.info(sound.prefix(52))?.codec == "ATRAC3", "Prefix lookup failed")
        let chunk = try #require(sound.range(of: Data("data".utf8)))
        for length in [0, 12, 52, chunk.upperBound + 4, sound.count - 1] {
            #expect(!AT3Inspector.isComplete(sound.prefix(length)), "Accepted truncated audio")
        }
        var headerOnly = sound.prefix(chunk.lowerBound)
        var riffSize = Data()
        riffSize.appendUInt32LE(UInt32(headerOnly.count - 8))
        headerOnly.replaceSubrange(4..<8, with: riffSize)
        #expect(!AT3Inspector.isComplete(headerOnly), "Accepted RIFF without a data chunk")
        var damaged = sound
        damaged[22] = 0
        #expect(!AT3Inspector.isComplete(damaged), "Accepted a track without channels")
        damaged = sound
        damaged[36] = 0
        #expect(!AT3Inspector.isComplete(damaged), "Accepted missing ATRAC3 extension")
        damaged = sound
        damaged.replaceSubrange(chunk.upperBound..<chunk.upperBound + 4, with: Data(count: 4))
        #expect(!AT3Inspector.isComplete(damaged), "Accepted an empty data chunk")
        damaged[chunk.upperBound] = 1
        #expect(!AT3Inspector.isComplete(damaged), "Accepted a partial audio frame")
        damaged = sound
        damaged.replaceSubrange(chunk.upperBound..<chunk.upperBound + 4, with: Data(repeating: 0xff, count: 4))
        #expect(!AT3Inspector.isComplete(damaged), "Accepted a data chunk larger than the RIFF")
    }
}
