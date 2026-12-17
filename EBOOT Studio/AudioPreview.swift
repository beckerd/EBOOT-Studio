//
//  AudioPreview.swift
//  EBOOT Studio
//

import AVFoundation
import SwiftUI

// Decode the actual SND0 bytes, including existing and imported tracks.
// No source URL, player installation, temporary sound file or microphone needed.
nonisolated enum ATRACPreviewDecoder {
    enum Failure: LocalizedError {
        case unsupported, damaged, unavailable

        var errorDescription: String? {
            switch self {
            case .unsupported: return "This track’s format isn’t supported for preview."
            case .damaged: return "This music file is incomplete or couldn’t be decoded."
            case .unavailable: return "The Mac couldn’t start audio playback."
            }
        }
    }

    static func samples(from data: Data) throws -> [Int16] {
        guard let sound = AT3Inspector.parse(data) else { throw Failure.damaged }
        return try decode(data, sound: sound)
    }

    private static func decode(_ data: Data, sound: AT3Inspector.Sound) throws -> [Int16] {
        guard (1...2).contains(sound.channels), (8000...96000).contains(sound.rate),
              (8...2048).contains(sound.frameSize) else { throw Failure.unsupported }
        let channels = Int32(sound.channels)
        let size = Int32(sound.frameSize)
        let plus = sound.codec == "ATRAC3plus"
        let decoder: OpaquePointer?
        if plus {
            decoder = ebs_atrac_create(channels, size, nil)
        } else {
            guard let extra = sound.extra, extra.count == 14 else { throw Failure.unsupported }
            decoder = extra.withUnsafeBytes { raw in
                ebs_atrac_create(channels, size, raw.bindMemory(to: UInt8.self).baseAddress)
            }
        }
        guard let decoder else { throw Failure.unsupported }
        defer { ebs_atrac_free(decoder) }

        let block = plus ? 2048 : 1024
        let total = sound.length / sound.frameSize * block
        let delay = plus ? 368 : 69
        // The fact chunk specifies the leading padding separately from
        // the codec's synthesis delay. Ignore inconsistent padding metadata.
        let valid = min(sound.samples ?? total, total)
        let skip = sound.firstSample + delay
        let start = skip + valid <= total ? skip : 0
        // Bound memory for unusually long imported tracks.
        let limit = min(valid, sound.rate * 120)
        guard limit > 0, start < block * 8 else { throw Failure.damaged }
        var pcm = [Int16]()
        pcm.reserveCapacity(limit * sound.channels)
        var output = [Int16](repeating: 0, count: 2048 * sound.channels)
        try data.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { throw Failure.damaged }
            for frame in 0..<(start + limit + block - 1) / block {
                try Task.checkCancellation()
                let input = base + sound.offset + frame * sound.frameSize
                guard ebs_atrac_decode(decoder, input, &output) == block else { throw Failure.damaged }
                let first = max(0, start - frame * block)
                let last = min(block, start + limit - frame * block)
                if first < last {
                    pcm.append(contentsOf: output[first * sound.channels..<last * sound.channels])
                }
            }
        }
        return pcm
    }

    @concurrent
    static func wave(from data: Data) async throws -> Data {
        guard let sound = AT3Inspector.parse(data) else { throw Failure.damaged }
        let samples = try decode(data, sound: sound)
        let payload = samples.count * 2
        var file = Data("RIFF".utf8)
        file.appendUInt32LE(UInt32(payload + 36))
        file.append(Data("WAVEfmt ".utf8))
        file.appendUInt32LE(16)
        file.appendUInt16LE(1)
        file.appendUInt16LE(UInt16(sound.channels))
        file.appendUInt32LE(UInt32(sound.rate))
        file.appendUInt32LE(UInt32(sound.rate * sound.channels * 2))
        file.appendUInt16LE(UInt16(sound.channels * 2))
        file.appendUInt16LE(16)
        file.append(Data("data".utf8))
        file.appendUInt32LE(UInt32(payload))
        samples.withUnsafeBytes { file.append(contentsOf: $0) }
        return file
    }
}

struct MusicPreview: View {
    let data: Data
    @Environment(\.isEnabled) private var isEnabled
    @State private var player: AVAudioPlayer?
    @State private var loading = false
    @State private var error: String?
    @State private var playing = false

    var body: some View {
        VStack(spacing: 5) {
            if let error {
                Text(error)
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .padding(4)
            } else if loading {
                ProgressView().controlSize(.small)
            } else {
                Button(action: toggle) {
                    Image(systemName: playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 34, height: 34)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.58), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(playing ? "Pause music" : "Play music")
                .help(playing ? "Pause music" : "Play music")
                if let player {
                    TimelineView(.animation(minimumInterval: 0.1, paused: !playing)) { _ in
                        let time = player.currentTime
                        VStack(spacing: 3) {
                            ProgressView(value: min(time, player.duration), total: player.duration)
                                .progressViewStyle(.linear)
                                .frame(width: 126)
                            Text("\(clock(time)) / \(clock(player.duration))")
                                .monospacedDigit()
                                .font(.caption)
                        }
                    }
                } else {
                    Text("Play music").font(.caption)
                }
            }
        }
        .task(id: loading) {
            guard loading else { return }
            do {
                let wave = try await ATRACPreviewDecoder.wave(from: data)
                try Task.checkCancellation()
                let audio = try AVAudioPlayer(data: wave)
                audio.numberOfLoops = -1
                player = audio
                toggle()
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
            if !Task.isCancelled { loading = false }
        }
        .onChange(of: data) { reset() }
        .onChange(of: isEnabled) { if !isEnabled { reset() } }
        .onDisappear { reset() }
    }

    private func clock(_ seconds: Double) -> String {
        String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }

    private func toggle() {
        guard let player else { loading = true; return }
        if playing {
            player.pause()
            playing = false
        } else {
            playing = player.play()
            if !playing { error = ATRACPreviewDecoder.Failure.unavailable.localizedDescription }
        }
    }

    private func reset() {
        player?.stop()
        player = nil
        playing = false
        loading = false
        error = nil
    }
}
