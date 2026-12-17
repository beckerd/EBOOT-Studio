import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

struct TrimCropRegression {
    @Test static func clipBounds() {
        #expect(VideoTrim().limited(to: 4) == VideoTrim(start: 0, duration: 4))
        #expect(VideoTrim(start: 1, duration: 30).limited(to: 45) == VideoTrim(start: 1, duration: 15))
        #expect(VideoTrim(start: 20, duration: 10).limited(to: 24) == VideoTrim(start: 20, duration: 4))
        #expect(VideoTrim(start: 25).limited(to: 24) == nil)
        #expect(VideoTrim(start: -.infinity).limited(to: 24) == nil)
        #expect(VideoTrim(duration: 0).limited(to: 24) == nil)
    }

    @Test static func soundUsesSelectedRange() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }

        // A stereo WAV with a positive first second and a negative second one.
        let bytesPerSecond = 44_100 * 4
        var wave = Data("RIFF".utf8)
        wave.appendUInt32LE(UInt32(bytesPerSecond * 2 + 36))
        wave.append(Data("WAVEfmt ".utf8))
        wave.appendUInt32LE(16)
        wave.appendUInt16LE(1)
        wave.appendUInt16LE(2)
        wave.appendUInt32LE(44_100)
        wave.appendUInt32LE(UInt32(bytesPerSecond))
        wave.appendUInt16LE(4)
        wave.appendUInt16LE(16)
        wave.append(Data("data".utf8))
        wave.appendUInt32LE(UInt32(bytesPerSecond * 2))
        wave.append(Data(repeating: 8, count: bytesPerSecond))
        wave.append(Data(repeating: 248, count: bytesPerSecond))
        try wave.write(to: url)
        let clip = VideoTrim(start: 1.5, duration: 0.5)
        let samples = try await MenuMusic.samples(from: url, trim: clip, isCancelled: { false })
        #expect(samples.count == 44_100)
        let first = try #require(samples.first)
        let last = try #require(samples.last)
        #expect(first < 0)
        #expect(last < 0)
    }

    @Test static func gifUsesSelectionPastFifteenSeconds() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let gif = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
        let context = try bitmap(width: 16, height: 16)
        for (gray, delay) in [(0.0, 16.0), (1.0, 2.0)] {
            context.setFillColor(gray: gray, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
            let frame = try #require(context.makeImage())
            let timing = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]]
            CGImageDestinationAddImage(gif, frame, timing as CFDictionary)
        }
        try #require(CGImageDestinationFinalize(gif))
        let clip = VideoTrim(start: 16.5, duration: 0.5)
        let film = try await AnimatedIcon.film(from: url, trim: clip, progress: { _ in }, isCancelled: { false })
        #expect(film.order.count == 15)
        #expect(film.frames.count == 1)
        let luma = try #require(film.frames.first?.luma.first)
        #expect(luma > 240)
    }

    @Test static func centerCropAndAlpha() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let input = try bitmap(width: 120, height: 40)
        input.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        input.fill(CGRect(x: 0, y: 0, width: 120, height: 40))
        let center = CGRect(x: 40, y: 0, width: 40, height: 40)
        input.clear(center)
        input.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
        input.fill(center)
        let encoder = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, try #require(input.makeImage()), nil)
        try #require(CGImageDestinationFinalize(encoder))
        let same = try ArtworkImage.png(from: url, width: 120, height: 40)
        #expect(try Data(contentsOf: url) == same)

        let result = try ArtworkImage.png(from: url, width: 24, height: 24)
        let source = try #require(CGImageSourceCreateWithData(result as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 24)
        #expect(image.height == 24)
        let output = try bitmap(width: 24, height: 24)
        output.draw(image, in: CGRect(x: 0, y: 0, width: 24, height: 24))
        let pixels = try #require(output.data).assumingMemoryBound(to: UInt8.self)
        // Left and right should both come from the translucent red center.
        for x in [4, 19] {
            let offset = output.bytesPerRow * 12 + x * 4
            #expect(pixels[offset] > 115)
            #expect(pixels[offset + 2] < 10)
            #expect((120...135).contains(pixels[offset + 3]))
        }
    }

    private static func bitmap(width: Int, height: Int) throws -> CGContext {
        try #require(CGContext(data: nil, width: width, height: height,
                               bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }
}
