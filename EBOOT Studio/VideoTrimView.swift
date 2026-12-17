//
//  VideoTrimView.swift
//  EBOOT Studio
//

import AVFoundation
import ImageIO
import SwiftUI

struct VideoTrimView: View {
    let url: URL
    let audioOnly: Bool
    let onApply: (VideoTrim) -> Void
    let onCancel: () -> Void

    @State private var total: TimeInterval = 0
    @State private var start: TimeInterval = 0
    @State private var length = VideoTrim.maximumDuration
    @State private var position: TimeInterval = 0
    @State private var playing = false
    @State private var player: AVPlayer?
    @State private var hasVideo = false
    @State private var sourceSize: CGSize = .zero
    @State private var framing = VideoFraming()
    @GestureState private var drag: CGSize = .zero
    @State private var gif: GIFPreviewSource?
    @State private var gifImage: CGImage?
    @State private var scoped = false
    @State private var error: String?

    private var selection: VideoTrim {
        VideoTrim(start: start, duration: min(length, total - start), framing: framing)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(audioOnly ? "Trim Music" : "Trim & Crop Animated Icon")
                    .font(.system(size: 22, weight: .bold))
                HStack {
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if total > 0 { Text(clock(total)).monospacedDigit() }
                }
                .foregroundStyle(.secondary)
                .font(.callout)
            }
            if let error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if total == 0 {
                ProgressView("Opening…").frame(maxWidth: .infinity, minHeight: 100)
            } else {
                preview
                transport
                if !audioOnly { framingControls }
                controls
                Divider()
            }
            HStack {
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Use Clip") { onApply(selection) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(total <= 0 || error != nil)
            }
            .controlSize(.large)
        }
        .frame(width: 432)
        .padding(22)
        .task { await loadSource() }
        .task(id: playing) { if playing { await followPlayback() } }
        .onDisappear {
            pause()
            player?.replaceCurrentItem(with: nil)
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
    }

    private var preview: some View {
        Color.black
            .frame(height: hasVideo ? 240 : 72)
            .overlay {
                if audioOnly, hasVideo, let player {
                    MoviePreview(player: player, gravity: .resizeAspect)
                } else if hasVideo {
                    GeometryReader { geometry in
                        framedPreview(in: geometry.size)
                    }
                } else {
                    Image(systemName: "waveform")
                        .font(.system(size: 32))
                        .symbolEffect(.variableColor, options: .repeating, isActive: playing)
                        .foregroundStyle(.white)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func framedPreview(in canvas: CGSize) -> some View {
        let crop = framing.moved(by: drag, source: sourceSize, canvas: canvas)
        let rect = crop.placement(of: sourceSize, in: canvas)
        return ZStack {
            if let gif {
                let index = gif.timeline.index(at: position)
                Color.clear
                    .overlay {
                        if let gifImage {
                            Image(decorative: gifImage, scale: 1)
                                .resizable()
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                        }
                    }
                    .task(id: index) {
                        let image = await gif.thumbnail(at: index)
                        guard !Task.isCancelled, let image else { return }
                        sourceSize = CGSize(width: image.width, height: image.height)
                        gifImage = image
                    }
                    .allowsHitTesting(false)
            } else if let player {
                MoviePreview(player: player, gravity: .resize)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .allowsHitTesting(false)
            }
            if crop.mode == .fill {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 1)
                        .updating($drag) { value, state, _ in state = value.translation }
                        .onEnded { value in
                            framing = framing.moved(by: value.translation, source: sourceSize, canvas: canvas)
                        })
                    .focusable()
                    .accessibilityLabel("Crop position")
                    .accessibilityHint("Drag or use the arrow keys to move the picture.")
                    .onMoveCommand { direction in
                        let step: CGSize
                        switch direction {
                        case .up: step = CGSize(width: 0, height: -6)
                        case .down: step = CGSize(width: 0, height: 6)
                        case .left: step = CGSize(width: -6, height: 0)
                        case .right: step = CGSize(width: 6, height: 0)
                        @unknown default: return
                        }
                        framing = framing.moved(by: step, source: sourceSize, canvas: canvas)
                    }
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .clipped()
    }

    private var framingControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Text("Crop").frame(width: 48, alignment: .leading)
                Picker("Crop", selection: $framing.mode) {
                    Text("Fill").tag(VideoFraming.Mode.fill)
                    Text("Fit").tag(VideoFraming.Mode.fit)
                    Text("Stretch").tag(VideoFraming.Mode.stretch)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }
            HStack(spacing: 10) {
                Text("Zoom").frame(width: 48, alignment: .leading)
                Slider(value: framing.mode == .fill ? $framing.zoom : .constant(1), in: VideoFraming.zoomRange)
                    .accessibilityLabel("Crop zoom")
                    .disabled(framing.mode != .fill)
                Text(String(format: "%.2f×", framing.mode == .fill ? framing.zoom : 1))
                    .monospacedDigit()
                    .frame(minWidth: 48, alignment: .trailing)
                Button("Reset Crop") { framing = VideoFraming() }
                    .disabled(framing == VideoFraming())
            }
            Text(framingHint).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private var framingHint: String {
        switch framing.mode {
        case .fill: "Drag to reposition the picture. Zoom in to crop out black bars."
        case .fit: "Show the whole picture with black bars where needed."
        case .stretch: "Show the whole picture by stretching it to fill the icon."
        }
    }

    private var transport: some View {
        HStack(spacing: 12) {
            Button(action: togglePlayback) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(playing ? "Pause" : "Play selection")
            Slider(value: Binding(get: { position }, set: seek), in: start...selection.end)
                .accessibilityLabel("Preview position")
            Text(clock(position))
                .monospacedDigit()
                .font(.callout)
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Choose up to 15 seconds.").foregroundStyle(.secondary)
                Spacer()
                Button(audioOnly ? "Reset" : "Reset Trim") {
                    start = 0
                    length = VideoTrim.maximumDuration
                    seek(to: 0)
                }
                .buttonStyle(.link)
            }
            .font(.callout)

            let minimum = min(total, 0.1)
            timeControl("Start", value: start, minimum: 0, maximum: total - minimum) { value in
                start = value
                seek(to: value)
            }
            timeControl("Length", value: selection.duration, minimum: minimum,
                        maximum: min(total - start, VideoTrim.maximumDuration)) { value in
                length = value
                // Show the last frame of the proposed cut. Playback will
                // restart at the beginning of the selection.
                seek(to: selection.end)
            }
        }
    }

    private func timeControl(_ label: String, value: Double, minimum: Double, maximum: Double,
                             set: @escaping (Double) -> Void) -> some View {
        let binding = Binding(get: { value }, set: { set(max(minimum, min(maximum, $0))) })
        // SwiftUI sliders need a nonempty interval even when disabled.
        let range = minimum...max(minimum + 0.0001, maximum)
        return HStack(spacing: 10) {
            Text(label).frame(width: 48, alignment: .leading)
            Slider(value: binding, in: range)
                .accessibilityLabel(label)
            Text(clock(value)).monospacedDigit().frame(minWidth: 66, alignment: .trailing)
            Stepper(label, value: binding, in: range, step: 0.1)
                .labelsHidden()
        }
        .disabled(maximum <= minimum + 0.0001)
    }

    private func clock(_ seconds: Double) -> String {
        let ticks = Int((seconds * 100).rounded())
        return String(format: "%d:%02d.%02d", ticks / 6000, ticks / 100 % 60, ticks % 100)
    }

    private func loadSource() async {
        scoped = url.startAccessingSecurityScopedResource()
        do {
            if !audioOnly && url.pathExtension.lowercased() == "gif" {
                let url = url
                let source = try await Task.detached { try GIFPreviewSource(url: url) }.value
                guard !Task.isCancelled else { return }
                gif = source
                hasVideo = true
                total = source.timeline.duration
            } else {
                let asset = AVURLAsset(url: url)
                let duration = try await asset.load(.duration).seconds
                guard duration.isFinite, duration > 0 else { throw AnimatedIconError.unreadable }
                let video = try await asset.loadTracks(withMediaType: .video)
                if audioOnly {
                    guard try await !asset.loadTracks(withMediaType: .audio).isEmpty else {
                        throw MenuMusicError.noSound
                    }
                } else if video.isEmpty {
                    throw AnimatedIconError.unreadable
                }
                if !audioOnly, let track = video.first {
                    let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
                    let size = CGRect(origin: .zero, size: natural).applying(transform).size
                    guard size.width > 0, size.height > 0 else { throw AnimatedIconError.unreadable }
                    sourceSize = size
                }
                guard !Task.isCancelled else { return }
                hasVideo = !video.isEmpty
                total = duration
                player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                seek(to: 0)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func pause() {
        player?.pause()
        playing = false
    }

    private func seek(to seconds: TimeInterval) {
        pause()
        position = seconds
        let end = selection.end
        player?.currentItem?.forwardPlaybackEndTime = CMTime(seconds: end, preferredTimescale: 30_000)
        let time = CMTime(seconds: min(seconds, max(start, end - 0.001)), preferredTimescale: 30_000)
        player?.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func togglePlayback() {
        if playing {
            pause()
        } else {
            if position >= selection.end - 0.001 { seek(to: start) }
            playing = true
            player?.play()
        }
    }

    // AVPlayer stops itself exactly at the selected boundary. The periodic
    // update only drives the scrubber and advances GIFs without an audio clock.
    private func followPlayback() async {
        let base = position
        let began = ProcessInfo.processInfo.systemUptime
        while playing && !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            if let player {
                if player.currentItem?.status == .failed {
                    pause()
                    error = player.currentItem?.error?.localizedDescription ?? "The preview failed."
                    return
                }
                let current = player.currentTime().seconds
                if current.isFinite { position = max(start, min(selection.end, current)) }
            } else {
                position = min(selection.end, base + ProcessInfo.processInfo.systemUptime - began)
            }
            if position >= selection.end - 0.001 {
                pause()
                position = selection.end
            }
        }
    }
}

// Keep the native playback controls hidden so a seek can't escape the clip.
private struct MoviePreview: NSViewRepresentable {
    let player: AVPlayer
    let gravity: AVLayerVideoGravity

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let layer = AVPlayerLayer(player: player)
        // The outer SwiftUI frame already accounts for aspect ratio and pan.
        layer.videoGravity = gravity
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

private actor GIFPreviewSource {
    let timeline: GIFTimeline
    private let source: CGImageSource

    init(url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw AnimatedIconError.unreadable }
        self.source = source
        timeline = try GIFTimeline(source: source)
    }

    func thumbnail(at index: Int) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 864
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
    }
}
