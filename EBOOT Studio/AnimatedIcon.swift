//
//  AnimatedIcon.swift
//  EBOOT Studio
//
//  Turns a video or a GIF into an animated icon (ICON1.PMF).
//

import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

nonisolated enum AnimatedIconError: LocalizedError {
    case unreadable
    case encoderFailed
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .unreadable:
            return "The file isn't a video or GIF this Mac can read."
        case .encoderFailed:
            return "This Mac's video encoder couldn't make the icon's video."
        case .tooLarge:
            return "The video couldn't be made small enough for an animated icon."
        }
    }
}

// An animated icon is 144 by 80 pixels at 29.97 pictures a second, without
// sound. A video is scaled to fill that shape, with whatever sticks out cut
// off evenly. Video and audio share the same selection.
nonisolated enum AnimatedIcon {
    // What can be converted. A finished PMF is used as it is instead.
    static let sourceTypes: [UTType] = [.movie, .gif]

    // The menu gives the icon and the music together about 500 kB, going by
    // what people have found to work. This leaves the music half of it.
    static let sizeLimit = 240_000
    static let longest = VideoTrim.maximumDuration

    // Short GIFs are repeated to last about this long, so that the icon
    // doesn't have to start over several times a second.
    private static let shortest: TimeInterval = 4
    // More than this doesn't show at the icon's size.
    private static let highestBitRate = 300_000
    private static let width = IconVideoStream.width
    private static let height = IconVideoStream.height

    // The finished ICON1.PMF for the video or GIF at `url`.
    @concurrent
    static func make(from url: URL, trim: VideoTrim = .init(), progress: @escaping (Double) -> Void,
                     isCancelled: @escaping () -> Bool) async throws -> Data {
        let film = try await film(from: url, trim: trim, progress: { progress($0 * 0.8) }, isCancelled: isCancelled)
        return try file(for: film, progress: { progress(0.8 + $0 * 0.2) }, isCancelled: isCancelled)
    }

    // MARK: Pictures

    // A picture as the encoder takes it: brightness for every pixel, then the
    // two colour values for every 2 by 2 block, all using the full 0 to 255.
    struct Frame {
        var luma: [UInt8]
        var chroma: [UInt8]
    }

    // The icon's pictures: for each one shown, which of `frames` it is. A GIF
    // holds each picture for a while, so the same one comes up several times.
    struct Film {
        var frames: [Frame]
        var order: [Int]
    }

    static func film(from url: URL, trim: VideoTrim = .init(), progress: (Double) -> Void, isCancelled: () -> Bool) async throws -> Film {
        let type = UTType(filenameExtension: url.pathExtension.lowercased())
        if type?.conforms(to: .gif) == true {
            return try film(fromGIF: url, trim: trim, progress: progress, isCancelled: isCancelled)
        }
        return try await film(fromVideo: url, trim: trim, progress: progress, isCancelled: isCancelled)
    }

    private static func film(fromVideo url: URL, trim: VideoTrim, progress: (Double) -> Void, isCancelled: () -> Bool) async throws -> Film {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration),
              let tracks = try? await asset.loadTracks(withMediaType: .video), !tracks.isEmpty,
              let selection = trim.limited(to: duration.seconds) else {
            throw AnimatedIconError.unreadable
        }

        let count = max(1, Int((selection.duration * PMFWriter.picturesPerSecond).rounded()))
        let start = CMTime(seconds: selection.start, preferredTimescale: 30_000)
        let times = (0..<count).map { start + CMTime(value: CMTimeValue($0) * 1001, timescale: 30_000) }

        let generator = AVAssetImageGenerator(asset: asset)
        // Upright, at exactly the times asked for, and already scaled down
        // most of the way.
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: width * 4, height: width * 4)

        // A missing image must keep its original time slot so video and music
        // stay in sync, even if the generator replies out of order.
        let slots = Dictionary(uniqueKeysWithValues: zip(times, times.indices))
        var frames = [Frame?](repeating: nil, count: count)
        var completed = 0
        for await result in generator.images(for: times) {
            if isCancelled() {
                generator.cancelAllCGImageGeneration()
                throw CancellationError()
            }
            if let slot = slots[result.requestedTime], let image = try? result.image {
                frames[slot] = frame(from: image)
            }
            completed += 1
            progress(Double(completed) / Double(count))
        }
        return try film(fromVideoFrames: frames)
    }

    // A video's first picture can start slightly after the audio. Hold that
    // first picture across the leading gap, and the preceding one thereafter.
    static func film(fromVideoFrames frames: [Frame?]) throws -> Film {
        var film = Film(frames: [], order: [])
        for frame in frames {
            if let frame { film.frames.append(frame) }
            film.order.append(max(0, film.frames.count - 1))
        }
        guard !film.frames.isEmpty else { throw AnimatedIconError.unreadable }
        return film
    }

    private static func film(fromGIF url: URL, trim: VideoTrim, progress: (Double) -> Void, isCancelled: () -> Bool) throws -> Film {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw AnimatedIconError.unreadable }
        let timeline = try GIFTimeline(source: source, isCancelled: isCancelled)
        guard let selection = trim.limited(to: timeline.duration) else { throw AnimatedIconError.unreadable }

        // Repeat only whole GIFs. A deliberately trimmed excerpt should keep
        // the exact duration chosen in the sheet.
        let whole = selection.start == 0 && selection.duration == timeline.duration
        let rounds = whole ? max(1, Int(shortest / selection.duration)) : 1
        let seconds = min(selection.duration * Double(rounds), longest)
        let pictures = max(1, Int((seconds * PMFWriter.picturesPerSecond).rounded()))
        var film = Film(frames: [], order: [])
        var decoded = [Int: Int]()
        for picture in 0..<pictures {
            if isCancelled() { throw CancellationError() }
            let elapsed = Double(picture) / PMFWriter.picturesPerSecond
            let time = selection.start + elapsed.truncatingRemainder(dividingBy: selection.duration)
            let index = timeline.index(at: time)
            if let previous = decoded[index] {
                film.order.append(previous)
            } else {
                guard let image = CGImageSourceCreateImageAtIndex(source, index, nil),
                      let frame = frame(from: image) else { throw AnimatedIconError.unreadable }
                decoded[index] = film.frames.count
                film.order.append(film.frames.count)
                film.frames.append(frame)
            }
            progress(Double(picture + 1) / Double(pictures))
        }
        return film
    }

    // `image` scaled to fill the icon and converted for the encoder.
    private static func frame(from image: CGImage) -> Frame? {
        guard image.width > 0, image.height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else { return nil }
        // Black behind anything see-through.
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        let scale = max(Double(width) / Double(image.width), Double(height) / Double(image.height))
        let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
        context.draw(image, in: CGRect(x: (Double(width) - size.width) / 2, y: (Double(height) - size.height) / 2,
                                       width: size.width, height: size.height))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }

        // Blue, green, red and a spare byte for each pixel, top row first.
        // The PSP reads video colours the standard-definition way (BT.601).
        func value(_ row: Int, _ column: Int, _ channel: Int) -> Int {
            Int(pixels[(row * width + column) * 4 + channel])
        }
        var frame = Frame(luma: [UInt8](repeating: 0, count: width * height),
                          chroma: [UInt8](repeating: 0, count: width * height / 2))
        for row in 0..<height {
            for column in 0..<width {
                let luma = 77 * value(row, column, 2) + 150 * value(row, column, 1) + 29 * value(row, column, 0)
                frame.luma[row * width + column] = UInt8(min(255, (luma + 128) >> 8))
            }
        }
        for row in stride(from: 0, to: height, by: 2) {
            for column in stride(from: 0, to: width, by: 2) {
                // The block's average colour.
                var sums = [0, 0, 0]
                for (y, x) in [(row, column), (row, column + 1), (row + 1, column), (row + 1, column + 1)] {
                    for channel in 0..<3 { sums[channel] += value(y, x, channel) }
                }
                let blue: Int = (sums[0] + 2) / 4
                let green: Int = (sums[1] + 2) / 4
                let red: Int = (sums[2] + 2) / 4
                let towardBlue: Int = (128 * blue - 43 * red - 85 * green + 128) >> 8
                let towardRed: Int = (128 * red - 107 * green - 21 * blue + 128) >> 8
                let index = (row / 2) * width + column
                frame.chroma[index] = UInt8(max(0, min(255, towardBlue + 128)))
                frame.chroma[index + 1] = UInt8(max(0, min(255, towardRed + 128)))
            }
        }
        return frame
    }

    // MARK: Encoding

    // The PMF for `film`, small enough for the menu.
    static func file(for film: Film, progress: (Double) -> Void, isCancelled: () -> Bool) throws -> Data {
        let seconds = Double(film.order.count) / PMFWriter.picturesPerSecond
        var film = film
        var done = 0.0
        // Asking the encoder for a lower rate is tried first. Pictures full
        // of fine detail can stay too large even at its coarsest, though, and
        // then each stage softens them a little more and holds each one a
        // picture longer, which is what makes them cheap to encode.
        for stage in 0..<7 {
            if stage > 0 { film = simplified(film, holding: stage) }
            // The container and the messages around each picture take their share.
            var bitRate = min(highestBitRate, Int(Double(sizeLimit) * 8 * 0.85 / seconds))
            var lastSize: Int?
            for _ in 0..<4 {
                if isCancelled() { throw CancellationError() }
                let file = try PMFWriter.file(try pictures(for: film, bitRate: bitRate, isCancelled: isCancelled))
                if file.count <= sizeLimit {
                    progress(1)
                    return file
                }
                done += (1 - done) / 3
                progress(done)
                // Hardly smaller than last time: the encoder has no coarser
                // setting left to give.
                if let lastSize, file.count * 100 > lastSize * 95 { break }
                lastSize = file.count
                bitRate = Int(Double(bitRate) * Double(sizeLimit) / Double(file.count) * 0.9)
            }
        }
        throw AnimatedIconError.tooLarge
    }

    // `film` with every picture blurred slightly and shown `count` pictures
    // in a row before the next one gets its turn.
    private static func simplified(_ film: Film, holding count: Int) -> Film {
        var simpler = film
        simpler.frames = film.frames.map { frame in
            Frame(luma: softened(frame.luma, width: width, step: 1),
                  chroma: softened(frame.chroma, width: width, step: 2))
        }
        simpler.order = film.order.indices.map { film.order[$0 - $0 % count] }
        return simpler
    }

    // Each value averaged with its neighbours, across and then down. `step`
    // is how far apart the values of one kind are: the two colour values
    // take turns along a row.
    private static func softened(_ plane: [UInt8], width: Int, step: Int) -> [UInt8] {
        let rows = plane.count / width
        var across = plane
        for row in 0..<rows {
            for column in 0..<width {
                let here = row * width + column
                let before = column >= step ? here - step : here
                let after = column + step < width ? here + step : here
                across[here] = UInt8((Int(plane[before]) + 2 * Int(plane[here]) + Int(plane[after]) + 2) / 4)
            }
        }
        var down = across
        for row in 0..<rows {
            for column in 0..<width {
                let here = row * width + column
                let above = row > 0 ? here - width : here
                let below = row + 1 < rows ? here + width : here
                down[here] = UInt8((Int(across[above]) + 2 * Int(across[here]) + Int(across[below]) + 2) / 4)
            }
        }
        return down
    }

    private static func pictures(for film: Film, bitRate: Int, isCancelled: () -> Bool) throws -> [PMFWriter.Picture] {
        // The software encoder, because it codes the picture at its real
        // size. The chip's encoder pads small pictures out to a larger one,
        // which is not what the PSP is told to expect.
        let software = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: kCFBooleanFalse] as CFDictionary
        var created: VTCompressionSession?
        guard VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: software, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created
        ) == noErr, let session = created else { throw AnimatedIconError.encoderFailed }
        defer { VTCompressionSessionInvalidate(session) }

        // What Sony's icons use: Main profile with arithmetic coding, every
        // picture built on the one before, and a fresh start each second.
        // One slice a picture has no public name, so it goes by its key; if
        // the encoder ignores any of this, `IconVideoStream` refuses the
        // result.
        let settings: [(CFString, CFTypeRef)] = [
            (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_Main_AutoLevel),
            (kVTCompressionPropertyKey_H264EntropyMode, kVTH264EntropyMode_CABAC),
            (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
            (kVTCompressionPropertyKey_MaxKeyFrameInterval, 30 as CFNumber),
            (kVTCompressionPropertyKey_ExpectedFrameRate, 30 as CFNumber),
            (kVTCompressionPropertyKey_RealTime, kCFBooleanFalse),
            (kVTCompressionPropertyKey_AverageBitRate, bitRate as CFNumber),
            ("NumberOfSlices" as CFString, 1 as CFNumber),
        ]
        for (key, value) in settings { VTSessionSetProperty(session, key: key, value: value) }
        VTCompressionSessionPrepareToEncodeFrames(session)

        let output = EncoderOutput()
        for (number, index) in film.order.enumerated() {
            if isCancelled() { throw CancellationError() }
            guard let buffer = pixelBuffer(for: film.frames[index]) else { throw AnimatedIconError.encoderFailed }
            let status = VTCompressionSessionEncodeFrame(
                session, imageBuffer: buffer,
                presentationTimeStamp: CMTime(value: CMTimeValue(number) * 1001, timescale: 30000),
                duration: CMTime(value: 1001, timescale: 30000), frameProperties: nil, infoFlagsOut: nil
            ) { status, _, sample in
                output.take(sample, status: status, number: number)
            }
            guard status == noErr else { throw AnimatedIconError.encoderFailed }
        }
        guard VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid) == noErr,
              let coded = output.result(count: film.order.count) else { throw AnimatedIconError.encoderFailed }

        var stream = try IconVideoStream(sequence: coded.sequence, picture: coded.picture)
        return try coded.pictures.map { try stream.picture($0) }
    }

    private static func pixelBuffer(for frame: Frame) -> CVPixelBuffer? {
        var created: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &created)
        guard let buffer = created else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) else { return nil }
        // Rows in the buffer can be longer than the picture is wide.
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        frame.luma.withUnsafeBytes { source in
            for row in 0..<height {
                (luma + row * lumaRow).copyMemory(from: source.baseAddress! + row * width, byteCount: width)
            }
        }
        frame.chroma.withUnsafeBytes { source in
            for row in 0..<height / 2 {
                (chroma + row * chromaRow).copyMemory(from: source.baseAddress! + row * width, byteCount: width)
            }
        }
        return buffer
    }
}

// Collects what the encoder hands back, which it does on a thread of its own.
private nonisolated final class EncoderOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var sequence: Data?
    private var picture: Data?
    private var pictures: [Int: [Data]] = [:]
    private var hasFailed = false

    func take(_ sample: CMSampleBuffer?, status: OSStatus, number: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard status == noErr, let sample, let units = units(of: sample) else {
            hasFailed = true
            return
        }
        pictures[number] = units
    }

    // The encoder's settings and every picture's units, in order, or nil if
    // any picture is missing.
    func result(count: Int) -> (sequence: Data, picture: Data, pictures: [[Data]])? {
        lock.lock()
        defer { lock.unlock() }
        guard !hasFailed, let sequence, let picture, pictures.count == count else { return nil }
        let ordered = (0..<count).compactMap { pictures[$0] }
        return ordered.count == count ? (sequence, picture, ordered) : nil
    }

    // The sample's H.264 units. Each comes behind its length, and the two
    // sets of settings travel separately, in the sample's description.
    private func units(of sample: CMSampleBuffer) -> [Data]? {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var setCount = 0
        var lengthSize: Int32 = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &setCount, nalUnitHeaderLengthOut: &lengthSize
        ) == noErr, setCount == 2, lengthSize > 0 else { return nil }
        if sequence == nil {
            var sets: [Data] = []
            for index in 0..<setCount {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                ) == noErr, let pointer else { return nil }
                sets.append(Data(bytes: pointer, count: size))
            }
            sequence = sets[0]
            picture = sets[1]
        }

        var bytes = Data(count: CMBlockBufferGetDataLength(block))
        let copied = bytes.withUnsafeMutableBytes { target -> OSStatus in
            guard let base = target.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: target.count, destination: base)
        }
        guard copied == noErr else { return nil }

        var units: [Data] = []
        var offset = 0
        while offset + Int(lengthSize) <= bytes.count {
            var length = 0
            for index in 0..<Int(lengthSize) { length = length << 8 | Int(bytes[offset + index]) }
            offset += Int(lengthSize)
            guard length > 0, offset + length <= bytes.count else { return nil }
            units.append(bytes.subdata(in: offset..<offset + length))
            offset += length
        }
        return units
    }
}
