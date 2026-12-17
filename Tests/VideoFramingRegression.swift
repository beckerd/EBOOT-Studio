import AVFoundation
import ImageIO
import Testing
import UniformTypeIdentifiers

struct VideoFramingRegression {
    @Test static func squareMovie() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await writeSquareMovie(to: url)

        // The 144 × 144 movie has a dark stripe at the top and a bright
        // stripe at the bottom. Only the middle gray survives a center crop.
        let fill = try await picture(url, .init())
        #expect(fill[8 * 144 + 72] > 110)
        #expect(fill[72 * 144 + 72] < 190)
        #expect(fill[40 * 144] > 110 && fill[40 * 144 + 143] > 110)
        // Moving the preview down reveals the top of the movie. Dragging
        // beyond either edge stops at the last available row.
        let square = CGSize(width: 144, height: 144)
        let preview = CGSize(width: 432, height: 240)
        let down = VideoFraming().moved(by: CGSize(width: 0, height: 128), source: square, canvas: preview)
        let up = VideoFraming().moved(by: CGSize(width: 0, height: -128), source: square, canvas: preview)
        #expect(down.y == 0 && up.y == 1)
        let top = try await picture(url, down)
        let bottom = try await picture(url, up)
        #expect(top[8 * 144 + 72] < 90)
        #expect(bottom[72 * 144 + 72] > 210)

        // Fit adds 32 pixels of padding on each side. Stretch retains
        // both stripes and uses the full output width.
        let fit = try await picture(url, .init(mode: .fit))
        #expect(fit[40 * 144 + 24] == 0 && fit[40 * 144 + 120] == 0)
        #expect(fit[40 * 144 + 40] > 110 && fit[40 * 144 + 104] > 110)
        let stretch = try await picture(url, .init(mode: .stretch))
        #expect(stretch[8 * 144 + 4] < 90 && stretch[72 * 144 + 140] > 210)
        #expect(stretch[40 * 144 + 4] > 110)
    }

    @Test static func zoomPastEmbeddedSideBars() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gif")
        defer { try? FileManager.default.removeItem(at: url) }
        let context = try #require(CGContext(data: nil, width: 144, height: 80, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 144, height: 80))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 32, y: 0, width: 80, height: 80))
        let gif = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(gif, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(gif))

        let original = try await picture(url, .init())
        let zoomed = try await picture(url, .init(zoom: 2))
        #expect(original[4] < 10 && original[139] < 10)
        #expect(zoomed[4] > 240 && zoomed[139] > 240)
        let left = try await picture(url, .init(zoom: 2, x: 0))
        let right = try await picture(url, .init(zoom: 2, x: 1))
        #expect(left[4] < 10 && left[139] > 240)
        #expect(right[4] > 240 && right[139] < 10)
    }

    private static func picture(_ url: URL, _ framing: VideoFraming) async throws -> [UInt8] {
        let clip = VideoTrim(duration: 0.05, framing: framing)
        let film = try await AnimatedIcon.film(from: url, trim: clip, progress: { _ in }, isCancelled: { false })
        let pixels = try #require(film.frames.first?.luma)
        try #require(pixels.count == 144 * 80)
        return pixels
    }

    private static func writeSquareMovie(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 144, AVVideoHeightKey: 144
        ])
        let format = CVPixelBufferCreationAttributes(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                                                     size: .init(width: 144, height: 144))
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: format)
        var buffer = try CVMutablePixelBuffer(format)
        buffer.accessUnsafeMutableRawPlaneBytes { planes in
            let (properties, bytes) = planes[0]
            for row in 0..<144 {
                let gray: UInt8 = row < 32 ? 56 : row >= 112 ? 240 : 144
                for x in 0..<144 {
                    let offset = row * properties.bytesPerRow + 4 * x
                    for channel in 0...2 { bytes[offset + channel] = gray }
                    bytes[offset + 3] = 255
                }
            }
        }
        let frame = CVReadOnlyPixelBuffer(buffer)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        try await receiver.append(frame, with: .zero)
        try await receiver.append(frame, with: CMTime(value: 1, timescale: 10))
        receiver.finish()
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }
}
