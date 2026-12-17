import CoreGraphics
import Foundation
import Testing

struct PMFPreviewRegression {
    @Test static func iconPreviewLoopsDecodedPictures() async throws {
        let frames = [UInt8(32), UInt8(196)].map {
            AnimatedIcon.Frame(luma: [UInt8](repeating: $0, count: 144 * 80),
                               chroma: [UInt8](repeating: 128, count: 144 * 40))
        }
        // Cross the encoder's keyframe boundary, then verify the wrap back
        // to a dark frame after the final bright one.
        let order = (0..<40).map { ($0 / 10) % 2 }
        let pmf = try AnimatedIcon.file(for: .init(frames: frames, order: order),
                                        progress: { _ in }, isCancelled: { false })
        let decoder = try await PMFPreviewDecoder.open(pmf)
        let pixel = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for i in 0...order.count {
            let image = try await decoder.nextFrame()
            #expect(image.width == 144 && image.height == 80)
            pixel.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let value = try #require(pixel.data).assumingMemoryBound(to: UInt8.self).pointee
            #expect((value < 110) == (order[i % order.count] == 0))
        }
    }

    @Test static func rejectDamagedPackets() throws {
        let picture = PMFWriter.Picture(data: Data([0, 0, 0, 1, 0x65, 0x80]), startsGroup: true)
        var pmf = try PMFWriter.file([picture])
        // This passes the container check but has no H.264 parameter sets.
        #expect(throws: PMFError.noPictures) { _ = try PMFPreviewStream(data: pmf) }
        let video = try #require(pmf.range(of: Data([0, 0, 1, 0xe0])))
        pmf[video.upperBound] = 0xff
        #expect(throws: PMFError.unexpectedStream) { _ = try PMFPreviewStream(data: pmf) }
        #expect(throws: PMFError.unexpectedStream) { _ = try PMFPreviewStream(data: pmf.prefix(146)) }
    }
}
