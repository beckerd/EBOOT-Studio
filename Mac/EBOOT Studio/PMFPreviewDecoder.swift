//
//  PMFPreviewDecoder.swift
//  EBOOT Studio
//

import CoreMedia
import Foundation
import Synchronization
import VideoToolbox

// The pictures of an animated icon, the way VideoToolbox takes them.
nonisolated struct PMFPreviewStream {
    let format: CMVideoFormatDescription
    let pictures: [Data]

    init(data: Data) throws {
        guard PMFInspector.isComplete(data) else { throw PMFError.unexpectedStream }
        let bytes = try PMFReader.video(in: data)
        var sequence: Data?
        var picture: Data?
        var frames: [Data] = []
        var frame = Data()

        // In the PMF, NAL units start with 00 00 01 or 00 00 00 01.
        // VideoToolbox wants a four-byte size before each slice and the
        // parameter sets supplied separately.
        let marker = Data([0, 0, 1])
        var start = bytes.range(of: marker)?.upperBound
        while let index = start, index < bytes.endIndex {
            try Task.checkCancellation()
            let next = bytes.range(of: marker, in: index..<bytes.endIndex)
            var end = next?.lowerBound ?? bytes.endIndex
            while end > index, bytes[end - 1] == 0 { end -= 1 }
            guard end > index else { throw PMFError.unexpectedStream }
            switch bytes[index] & 0x1f {
            case 7:
                if sequence == nil { sequence = bytes.subdata(in: index..<end) }
            case 8:
                if picture == nil { picture = bytes.subdata(in: index..<end) }
            case 9:
                if !frame.isEmpty { frames.append(frame); frame = Data() }
            case 1, 5:
                guard index + 1 < end else { throw PMFError.unexpectedStream }
                // Some icons omit the delimiter. The Exp-Golomb code for
                // first_mb_in_slice == 0 then signals the next picture.
                if !frame.isEmpty, bytes[index + 1] & 0x80 != 0 {
                    frames.append(frame)
                    frame = Data()
                }
                withUnsafeBytes(of: UInt32(end - index).bigEndian) { frame.append(contentsOf: $0) }
                frame.append(bytes[index..<end])
            default:
                break
            }
            start = next?.upperBound
        }
        if !frame.isEmpty { frames.append(frame) }
        guard let sequence, let picture, !frames.isEmpty else { throw PMFError.noPictures }
        let description = try CMVideoFormatDescription(h264ParameterSets: [sequence, picture])
        let size = description.dimensions
        guard size.width > 0, size.width <= 480, size.height > 0, size.height <= 272 else {
            throw PMFError.unexpectedStream
        }
        self.format = description
        self.pictures = frames
    }
}

// Keep only the compressed samples and the current picture in memory. Each
// trip through the loop begins with the same independently coded picture.
actor PMFPreviewDecoder {
    private let stream: PMFPreviewStream
    private let session: VTDecompressionSession
    private var index = 0

    @concurrent
    static func open(_ data: Data) async throws -> PMFPreviewDecoder {
        try PMFPreviewDecoder(stream: PMFPreviewStream(data: data))
    }

    private init(stream: PMFPreviewStream) throws {
        var created: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: stream.format,
                                           decoderSpecification: nil, imageBufferAttributes: nil,
                                           outputCallback: nil, decompressionSessionOut: &created) == noErr,
              let created else { throw PMFError.unexpectedStream }
        self.stream = stream
        self.session = created
    }

    deinit { VTDecompressionSessionInvalidate(session) }

    func nextFrame() throws -> CGImage {
        try Task.checkCancellation()
        let picture = stream.pictures[index]
        let block = try CMBlockBuffer(length: picture.count)
        try picture.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1001, timescale: 30000),
                                        presentationTimeStamp: CMTime(value: Int64(index) * 1001, timescale: 30000),
                                        decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(dataBuffer: block, formatDescription: stream.format,
                                        numSamples: 1, sampleTimings: [timing], sampleSizes: [picture.count])

        // With both asynchronous decoding and reordering off, VideoToolbox
        // invokes the callback before returning from this call.
        let output = Mutex<CGImage?>(nil)
        let status = VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            status, _, buffer, _, _ in
            guard status == noErr, let buffer else { return }
            var image: CGImage?
            if VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &image) == noErr {
                output.withLock { $0 = image }
            }
        }
        guard status == noErr, let image = output.withLock({ $0 }) else { throw PMFError.unexpectedStream }
        index = (index + 1) % stream.pictures.count
        return image
    }
}
