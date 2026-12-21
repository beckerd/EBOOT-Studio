//
//  ClipWaveform.swift
//  EBOOT Studio
//

import Accelerate
import AVFoundation

nonisolated enum ClipWaveform {
    // Read the same track as MenuMusic, keeping only the peaks for the visible window.
    @concurrent
    static func peaks(url: URL, range: ClosedRange<Double>, count: Int) async -> [Float] {
        guard (1...4096).contains(count), range.lowerBound >= 0, range.upperBound.isFinite,
              range.upperBound > range.lowerBound, !Task.isCancelled else { return [] }
        let start = CMTime(seconds: range.lowerBound, preferredTimescale: 1_000_000)
        let end = CMTime(seconds: range.upperBound, preferredTimescale: 1_000_000)
        guard start.isNumeric, end.isNumeric, end > start else { return [] }

        do {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .audio).first,
                  !Task.isCancelled else { return [] }
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(start: start, end: end)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 32,
                AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { return [] }
            let provider = reader.outputProvider(for: output)
            try reader.start()
            defer { if reader.status == .reading { reader.cancelReading() } }

            var bins = [Float](repeating: 0, count: count)
            var hasAudio = false
            while let sample = try await provider.next() {
                try Task.checkCancellation()
                let used = try sample.withUnsafeSampleBuffer { buffer in
                    try accumulate(buffer, range: range, bins: &bins)
                }
                hasAudio = hasAudio || used
            }
            guard hasAudio, !Task.isCancelled, reader.status == .completed else { return [] }
            guard let peak = bins.max(), peak > 0 else { return bins }
            return bins.map { $0 / peak }
        } catch {
            return []
        }
    }

    private static func accumulate(_ buffer: CMSampleBuffer, range: ClosedRange<Double>,
                                   bins: inout [Float]) throws -> Bool {
        guard let rate = buffer.formatDescription?.audioStreamBasicDescription?.mSampleRate,
              rate > 0, rate.isFinite else { return false }
        // Use source timestamps so a delayed audio track stays aligned with the movie.
        let offset = ((buffer.presentationTimeStamp.seconds - range.lowerBound) * rate).rounded()
        let framesPerBin = (range.upperBound - range.lowerBound) * rate / Double(bins.count)
        guard offset.isFinite, framesPerBin.isFinite, framesPerBin > 0 else { return false }
        return try buffer.withAudioBufferList { list, _ in
            guard let audio = list.first, let data = audio.mData, audio.mNumberChannels > 0 else { return false }
            let samples = data.assumingMemoryBound(to: Float.self)
            let channels = Int(audio.mNumberChannels)
            let frames = Int(audio.mDataByteSize) / MemoryLayout<Float>.stride / channels
            guard offset > -Double(frames), offset < framesPerBin * Double(bins.count) else { return false }

            var first = Int(max(0, -offset))
            let firstBin = Int(max(0, offset / framesPerBin))
            for bin in firstBin..<bins.count {
                let boundary = (Double(bin + 1) * framesPerBin - offset).rounded(.up)
                let end = Int(min(Double(frames), boundary))
                if end > first {
                    // Interleaved samples let either channel contribute to the peak.
                    var peak: Float = 0
                    vDSP_maxmgv(samples + first * channels, 1, &peak, vDSP_Length((end - first) * channels))
                    if peak.isFinite { bins[bin] = max(bins[bin], peak) }
                    first = end
                }
                if first == frames { break }
            }
            return first > 0
        }
    }
}
