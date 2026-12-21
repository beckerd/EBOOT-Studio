import AVFoundation
import ImageIO
import Testing
import UniformTypeIdentifiers

struct ClipThumbnailsRegression {
    @Test static func gifSamplesCellCentersInVisibleRange() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let gif = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
        let context = try #require(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        for (gray, delay) in [(0.0, 0.13), (1.0, 0.27)] {
            context.setFillColor(gray: gray, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
            let timing = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]]
            CGImageDestinationAddImage(gif, try #require(context.makeImage()), timing as CFDictionary)
        }
        try #require(CGImageDestinationFinalize(gif))

        // Only the first cell's midpoint precedes the change at 130 ms.
        let full = await ClipThumbnails.load(url: url, duration: 0.4, count: 4, range: 0...0.4)
        #expect(try full.map(isBright) == [false, true, true, true])
        let detail = await ClipThumbnails.load(url: url, duration: 0.4, count: 2, range: 0.2...0.3)
        #expect(try detail.map(isBright) == [true, true])
    }

    private static func isBright(_ image: CGImage?) throws -> Bool {
        let image = try #require(image)
        #expect(image.width <= 180 && image.width > image.height)
        let pixel = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                           bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                           bitmapInfo: CGImageAlphaInfo.none.rawValue))
        pixel.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return try #require(pixel.data).load(as: UInt8.self) > 127
    }

    @Test static func movieUsesPreferredRotationAndBoundedSize() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 160
        ])
        input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 160, ty: 0)
        let format = CVPixelBufferCreationAttributes(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                                                     size: .init(width: 320, height: 160))
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: format)
        var buffer = try CVMutablePixelBuffer(format)
        buffer.accessUnsafeMutableRawPlaneBytes { planes in
            let (_, bytes) = planes[0]
            for index in bytes.indices { bytes[index] = 255 }
        }
        let frame = CVReadOnlyPixelBuffer(buffer)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        try await receiver.append(frame, with: .zero)
        try await receiver.append(frame, with: CMTime(value: 1, timescale: 10))
        receiver.finish()
        await writer.finishWriting()
        try #require(writer.status == .completed)

        let images = await ClipThumbnails.load(url: url, duration: 0.2, count: 4, range: 0...0.2)
        #expect(images.count == 4)
        for image in images {
            let thumbnail = try #require(image)
            #expect(thumbnail.height <= 180 && thumbnail.height > thumbnail.width)
        }
    }

    @Test static func missingFileKeepsEmptySlots() async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
        let images = await ClipThumbnails.load(url: url, duration: 60, count: 3, range: 30...60)
        #expect(images.count == 3)
        #expect(images.compactMap { $0 }.isEmpty)
    }
}
