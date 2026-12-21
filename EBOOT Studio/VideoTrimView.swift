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
    var initialTrim: VideoTrim? = nil
    let onApply: (VideoTrim) -> Void
    let onCancel: () -> Void

    @State private var total: TimeInterval = 0
    @State private var selection = VideoTrim()
    @State private var position: TimeInterval = 0
    @State private var playing = false
    @State private var player: AVPlayer?
    @State private var hasVideo = false
    @State private var sourceSize: CGSize = .zero
    @GestureState private var adjustment: VideoFraming?
    @State private var slidingZoom = false
    @State private var gif: GIFPreviewSource?
    @State private var gifImage: CGImage?
    @State private var scoped = false
    @State private var error: String?

    private let canvas = CGSize(width: 540, height: 300)
    private var crop: VideoFraming { adjustment ?? selection.framing }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(audioOnly ? "Trim Music" : "Edit Animated Icon")
                    .font(.system(size: 22, weight: .bold))
                HStack {
                    Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if total > 0 { Text(ClipTimelineView.clock(total)).monospacedDigit() }
                }
                .foregroundStyle(.secondary)
                .font(.callout)
            }
            if let error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else if total == 0 {
                ProgressView("Opening…").frame(maxWidth: .infinity, minHeight: 100)
            } else {
                if hasVideo { preview }
                playbackControls
                ClipTimelineView(url: url, audioOnly: audioOnly, total: total, clip: selection,
                                 position: position) { clip, time in
                    selection = clip
                    seek(to: time)
                }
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
        .frame(width: canvas.width)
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
            .frame(height: canvas.height)
            .overlay {
                if audioOnly, let player {
                    MoviePreview(player: player, gravity: .resizeAspect)
                } else {
                    picture
                        .allowsHitTesting(false)
                    if crop.mode == .fill {
                        cropSurface
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private var picture: some View {
        let rect = crop.placement(of: sourceSize, in: canvas)
        if let gif {
            Color.clear
                .overlay {
                    if let gifImage {
                        Image(decorative: gifImage, scale: 1)
                            .resizable()
                            .frame(width: rect.width, height: rect.height)
                            .position(x: rect.midX, y: rect.midY)
                    }
                }
                .task(id: gif.timeline.index(at: previewTime(position))) {
                    // Several drag events can arrive before SwiftUI starts
                    // the task. Decode the latest playhead position.
                    let index = gif.timeline.index(at: previewTime(position))
                    let image = await gif.thumbnail(at: index)
                    guard !Task.isCancelled, let image else { return }
                    sourceSize = CGSize(width: image.width, height: image.height)
                    gifImage = image
                }
        } else if let player {
            MoviePreview(player: player, gravity: .resize)
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
        }
    }

    private var cropSurface: some View {
        Color.clear
            .contentShape(Rectangle())
            .overlay {
                if adjustment != nil || slidingZoom {
                    Path { path in
                        for fraction in [1.0 / 3, 2.0 / 3] {
                            let x = canvas.width * fraction
                            let y = canvas.height * fraction
                            path.move(to: CGPoint(x: x, y: 0))
                            path.addLine(to: CGPoint(x: x, y: canvas.height))
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: canvas.width, y: y))
                        }
                    }
                    .stroke(.white.opacity(0.75), lineWidth: 1)
                    .shadow(color: .black, radius: 1)
                    .allowsHitTesting(false)
                }
            }
            .gesture(DragGesture(minimumDistance: 2)
                .updating($adjustment) { value, state, _ in
                    state = moved(value.translation)
                }
                .onEnded { selection.framing = moved($0.translation) })
            .simultaneousGesture(MagnifyGesture()
                .updating($adjustment) { value, state, _ in
                    state = magnified(value)
                }
                .onEnded { selection.framing = magnified($0) })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { value in
                selection.framing = selection.framing.zoomed(to: crop.zoom > 1 ? 1 : 2,
                                                             around: value.location, source: sourceSize, canvas: canvas)
            })
            .focusable()
            .accessibilityLabel("Crop position")
            .accessibilityHint("Drag or use arrow keys to move the picture. Pinch or double-click to zoom.")
            .help("Drag to reposition • Pinch or double-click to zoom")
            .onMoveCommand { direction in
                let step: CGSize
                switch direction {
                case .up: step = CGSize(width: 0, height: -6)
                case .down: step = CGSize(width: 0, height: 6)
                case .left: step = CGSize(width: -6, height: 0)
                case .right: step = CGSize(width: 6, height: 0)
                @unknown default: return
                }
                selection.framing = moved(step)
            }
    }

    private func moved(_ translation: CGSize) -> VideoFraming {
        selection.framing.moved(by: translation, source: sourceSize, canvas: canvas)
    }

    private func magnified(_ value: MagnifyGesture.Value) -> VideoFraming {
        let anchor = CGPoint(x: value.startAnchor.x * canvas.width, y: value.startAnchor.y * canvas.height)
        return selection.framing.zoomed(to: selection.framing.zoom * value.magnification,
                                        around: anchor, source: sourceSize, canvas: canvas)
    }

    private func zoom(to value: CGFloat) {
        selection.framing = selection.framing.zoomed(to: value, around: CGPoint(x: canvas.width / 2, y: canvas.height / 2),
                                                     source: sourceSize, canvas: canvas)
    }

    private var playbackControls: some View {
        HStack(spacing: 10) {
            Button(action: togglePlayback) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.body.bold())
                    .frame(width: 30, height: 30)
                    .background(.primary.opacity(0.09), in: Circle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(playing ? "Pause" : "Play selection")
            .help("Play or pause the selection (Space)")
            Text(ClipTimelineView.clock(position))
                .monospacedDigit()
                .fontWeight(.medium)
            if !audioOnly {
                Spacer(minLength: 24)
                framingControls
            }
        }
    }

    private var framingControls: some View {
        HStack(spacing: 16) {
            Picker("Crop", selection: $selection.framing.mode) {
                Text("Fill").tag(VideoFraming.Mode.fill)
                Text("Fit").tag(VideoFraming.Mode.fit)
                Text("Stretch").tag(VideoFraming.Mode.stretch)
            }
            .pickerStyle(.menu)
            .frame(width: 130)
            .help("Fill crops to the icon. Fit preserves the full frame. Stretch changes the proportions.")
            Group {
                if crop.mode == .fill {
                    HStack(spacing: 8) {
                        zoomButton(-0.1)
                        Slider(value: Binding(get: { crop.zoom }, set: zoom), in: VideoFraming.zoomRange,
                               onEditingChanged: { slidingZoom = $0 })
                            .accessibilityLabel("Crop zoom")
                            .help("Zoom to crop out black bars. Drag the picture to reposition it.")
                        zoomButton(0.1)
                        Text(String(format: "%.2f×", crop.zoom))
                            .monospacedDigit()
                            .frame(width: 46, alignment: .trailing)
                    }
                } else {
                    Text(crop.mode == .fit ? "Show the full frame with padding." : "Stretch the full frame to fit the icon.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 228)
        }
        .font(.callout)
    }

    private func zoomButton(_ step: CGFloat) -> some View {
        Button { zoom(to: crop.zoom + step) } label: {
            Image(systemName: step < 0 ? "minus.circle" : "plus.circle")
                .font(.body)
                .frame(width: 20, height: 22)
        }
        .disabled(step < 0 ? crop.zoom <= VideoFraming.zoomRange.lowerBound : crop.zoom >= VideoFraming.zoomRange.upperBound)
        .buttonStyle(.borderless)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel(step < 0 ? "Zoom out" : "Zoom in")
        .help(step < 0 ? "Zoom out" : "Zoom in")
    }

    private func loadSource() async {
        scoped = url.startAccessingSecurityScopedResource()
        do {
            let duration: TimeInterval
            if !audioOnly && url.pathExtension.lowercased() == "gif" {
                let url = url
                let source = try await Task.detached { try GIFPreviewSource(url: url) }.value
                guard !Task.isCancelled else { return }
                gif = source
                hasVideo = true
                duration = source.timeline.duration
            } else {
                let asset = AVURLAsset(url: url)
                duration = try await asset.load(.duration).seconds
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
                player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            }
            guard let clip = (initialTrim ?? VideoTrim()).limited(to: duration) else {
                error = "The selected clip is outside the source. Choose the file again to select a new clip."
                return
            }
            total = duration
            selection = clip
            seek(to: clip.start)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func pause() {
        player?.pause()
        playing = false
    }

    // The end is exclusive. Show the last frame inside the cut for both
    // movies and GIFs while keeping the playhead exactly on the handle.
    private func previewTime(_ seconds: TimeInterval) -> TimeInterval {
        max(selection.start, min(seconds, selection.end - 0.001))
    }

    private func seek(to seconds: TimeInterval) {
        pause()
        position = seconds
        player?.currentItem?.forwardPlaybackEndTime = CMTime(seconds: selection.end, preferredTimescale: 30_000)
        let time = CMTime(seconds: previewTime(seconds), preferredTimescale: 30_000)
        player?.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func togglePlayback() {
        if playing {
            pause()
        } else {
            if position >= selection.end - 0.001 { seek(to: selection.start) }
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
                if current.isFinite { position = max(selection.start, min(selection.end, current)) }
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
            kCGImageSourceThumbnailMaxPixelSize: 1008
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
    }
}
