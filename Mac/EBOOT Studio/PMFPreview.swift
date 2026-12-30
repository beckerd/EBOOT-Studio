//
//  PMFPreview.swift
//  EBOOT Studio
//

import SwiftUI

struct PMFPreview: View {
    let data: Data
    @Environment(\.isEnabled) private var isEnabled

    @State private var decoder: PMFPreviewDecoder?
    @State private var image: CGImage?
    @State private var playing = false
    @State private var failed = false
    @State private var hovered = false

    var body: some View {
        ZStack {
            if failed {
                VStack(spacing: 5) {
                    Image(systemName: "film")
                        .font(.title2)
                    Text("Preview unavailable")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
                .help("This animated icon couldn't be decoded. You can still export or replace it.")
            } else if let image {
                Button { playing.toggle() } label: {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay {
                            Image(systemName: playing ? "pause.fill" : "play.fill")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(width: 34, height: 34)
                                .foregroundStyle(.white)
                                .background(.black.opacity(0.58), in: Circle())
                                .opacity(playing && !hovered ? 0 : 1)
                        }
                        .padding(5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 }
                .accessibilityLabel(playing ? "Pause animated icon" : "Play animated icon")
                .help(playing ? "Pause animated icon" : "Play animated icon")
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .task(id: data) {
            reset()
            do {
                let opened = try await PMFPreviewDecoder.open(data)
                let poster = try await opened.nextFrame()
                try Task.checkCancellation()
                decoder = opened
                image = poster
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .task(id: playing) {
            guard playing, let active = decoder else { return }
            let clock = ContinuousClock()
            let interval = Duration.seconds(1 / PMFWriter.picturesPerSecond)
            var deadline = clock.now
            do {
                while playing && decoder === active {
                    deadline += interval
                    try await clock.sleep(until: deadline)
                    let next = try await active.nextFrame()
                    guard !Task.isCancelled, decoder === active else { return }
                    image = next
                    // Avoid a burst of frames after the Mac wakes from sleep.
                    if deadline + interval < clock.now { deadline = clock.now }
                }
            } catch {
                if !Task.isCancelled, decoder === active {
                    failed = true
                    playing = false
                    decoder = nil
                }
            }
        }
        .onChange(of: isEnabled) { if !isEnabled { playing = false } }
        .onDisappear { reset() }
    }

    private func reset() {
        playing = false
        decoder = nil
        image = nil
        failed = false
    }
}
