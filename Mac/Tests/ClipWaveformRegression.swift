import AVFoundation
import Testing

struct ClipWaveformRegression {
    @Test static func peaksUseBothChannelsAndNormalizeWithinWindow() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try writePulses(to: url)

        let full = await ClipWaveform.peaks(url: url, range: 0...1, count: 4)
        #expect(full == [1, 0, 0.25, 0.5])

        let zoomed = await ClipWaveform.peaks(url: url, range: 0.5...1, count: 2)
        #expect(zoomed == [0.5, 1])

        let silent = await ClipWaveform.peaks(url: url, range: 0.25...0.5, count: 3)
        #expect(silent == [0, 0, 0])
    }

    @Test static func unavailableWaveformReturnsEmpty() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        #expect(await ClipWaveform.peaks(url: url, range: 0...1, count: 4).isEmpty)
        defer { try? FileManager.default.removeItem(at: url) }
        try writePulses(to: url)
        #expect(await ClipWaveform.peaks(url: url, range: 0...0, count: 4).isEmpty)
        #expect(await ClipWaveform.peaks(url: url, range: 0...1, count: Int.max).isEmpty)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await ClipWaveform.peaks(url: url, range: 0...1, count: 4)
        }
        #expect(await cancelled.value.isEmpty)
    }

    private static func writePulses(to url: URL) throws {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100,
                                                channels: 2, interleaved: true))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100))
        buffer.frameLength = buffer.frameCapacity
        let channels = try #require(buffer.floatChannelData)
        for channel in 0..<2 {
            channels[channel].update(repeating: 0, count: Int(buffer.frameLength))
        }
        channels[1][4_000] = -0.5
        channels[0][24_000] = 0.125
        channels[1][40_000] = -0.25
        try file.write(from: buffer)
        file.close()
    }
}
