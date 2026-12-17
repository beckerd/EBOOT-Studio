//
//  MenuMusic.swift
//  EBOOT Studio
//
//  Turns a sound file, or the sound of a video, into menu music (SND0.AT3).
//

import AVFoundation
import UniformTypeIdentifiers

nonisolated enum MenuMusicError: LocalizedError {
    case unreadable
    case noSound

    var errorDescription: String? {
        switch self {
        case .unreadable:
            return "The file isn't a sound or video this Mac can read."
        case .noSound:
            return "The file has no sound in it."
        }
    }
}

// The menu plays ATRAC3 at 44.1 kHz in stereo. Whatever the Mac can read is
// brought to that, using the same clip as the animated icon.
nonisolated enum MenuMusic {
    // What can be converted. A finished AT3 is used as it is instead.
    static let sourceTypes: [UTType] = [.audio, .movie]

    // As long as the longest animated icon, and for the same reason: the two
    // share about 500 kB, and at the usual quality this much is half of it.
    static let longest = VideoTrim.maximumDuration
    static let sampleRate = 44_100
    // A sound that had to be cut fades out over its last second, so that it
    // doesn't break off, or click each time the menu starts it again.
    private static let fade: TimeInterval = 1

    // The finished SND0.AT3 for the sound or video at `url`.
    @concurrent
    static func make(from url: URL, trim: VideoTrim = .init(), progress: @escaping (Double) -> Void,
                     isCancelled: @escaping () -> Bool) async throws -> Data {
        let samples = try await samples(from: url, trim: trim, isCancelled: isCancelled)
        progress(0.2)
        return try AT3Encoder.file(fromStereo44k: samples, progress: { progress(0.2 + $0 * 0.8) },
                                   isCancelled: isCancelled)
    }

    // The selected sound as 16-bit stereo at 44.1 kHz, left and
    // right taking turns.
    static func samples(from url: URL, trim: VideoTrim = .init(), isCancelled: () -> Bool) async throws -> [Int16] {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration),
              let tracks = try? await asset.loadTracks(withMediaType: .audio) else {
            throw MenuMusicError.unreadable
        }
        guard let track = tracks.first, let selection = trim.limited(to: duration.seconds) else {
            throw MenuMusicError.noSound
        }

        var stereo = AudioChannelLayout()
        stereo.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        let format: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 2,
            AVChannelLayoutKey: Data(bytes: &stereo, count: MemoryLayout<AudioChannelLayout>.size),
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        guard let reader = try? AVAssetReader(asset: asset) else { throw MenuMusicError.unreadable }
        // The mixing output is the one that also resamples and folds any
        // number of channels down to two.
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: format)
        guard reader.canAdd(output) else { throw MenuMusicError.unreadable }
        reader.add(output)
        let startTime = CMTime(seconds: selection.start, preferredTimescale: CMTimeScale(sampleRate))
        let length = CMTime(seconds: selection.duration, preferredTimescale: CMTimeScale(sampleRate))
        reader.timeRange = CMTimeRange(start: startTime, duration: length)
        guard reader.startReading() else { throw MenuMusicError.unreadable }

        let limit = Int(length.value) * 2
        var samples: [Int16] = []
        samples.reserveCapacity(limit)
        while samples.count < limit, let buffer = output.copyNextSampleBuffer() {
            if isCancelled() {
                reader.cancelReading()
                throw CancellationError()
            }
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var bytes = [UInt8](repeating: 0, count: CMBlockBufferGetDataLength(block))
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes.count, destination: &bytes) == noErr else {
                throw MenuMusicError.unreadable
            }
            bytes.withUnsafeBytes { raw in
                samples.append(contentsOf: raw.bindMemory(to: Int16.self).prefix((limit - samples.count)))
            }
        }
        guard reader.status != .failed else { throw MenuMusicError.unreadable }
        // Left and right always come as a pair.
        samples.removeLast(samples.count % 2)
        guard !samples.isEmpty else { throw MenuMusicError.noSound }

        if duration.seconds > selection.end + 0.05 {
            let length = min(Int(fade * Double(sampleRate)), samples.count / 2)
            let start = samples.count / 2 - length
            for index in 0..<length {
                let gain = Double(length - index) / Double(length)
                samples[(start + index) * 2] = Int16(Double(samples[(start + index) * 2]) * gain)
                samples[(start + index) * 2 + 1] = Int16(Double(samples[(start + index) * 2 + 1]) * gain)
            }
        }
        return samples
    }
}
