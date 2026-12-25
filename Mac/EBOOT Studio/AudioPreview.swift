//
//  AudioPreview.swift
//  EBOOT Studio
//

import AVFoundation
import SwiftUI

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
