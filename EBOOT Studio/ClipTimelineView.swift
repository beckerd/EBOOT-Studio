//
//  ClipTimelineView.swift
//  EBOOT Studio
//

import SwiftUI

struct ClipTimelineView: View {
    let url: URL
    let audioOnly: Bool
    let total: Double
    let clip: VideoTrim
    let position: Double
    let onEdit: (VideoTrim, Double) -> Void

    @State private var drag: Drag?
    @State private var hoverPoint: CGPoint?
    @GestureState private var isDragging = false
    @FocusState private var focus: Target?

    private enum Target {
        case start, end, playhead, selection
    }

    private struct Drag {
        let target: Target
        let original: VideoTrim
        let origin: Double
        var moving = false
    }

    private let handleWidth: CGFloat = 16
    private let stripHeight: CGFloat = 54
    private let trimColor = Color(red: 1, green: 0.81, blue: 0.12)
    private var canMove: Bool { total - clip.duration > 0.0001 }

    var body: some View {
        VStack(spacing: 8) {
            GeometryReader { geometry in
                strip(width: geometry.size.width)
            }
            .frame(height: stripHeight + 10)
            HStack {
                timeLabel(.start)
                Spacer()
                timeLabel(.end)
            }
            .overlay {
                HStack(spacing: 5) {
                    Text(String(format: "%.2f s", clip.duration)).fontWeight(.semibold)
                    Text(String(format: "/ %.0f s", VideoTrim.maximumDuration)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Selected length")
                .accessibilityValue(String(format: "%.2f seconds", clip.duration))
            }
            .font(.callout.monospacedDigit())
        }
    }

    private func timeLabel(_ target: Target) -> some View {
        let time = target == .start ? clip.start : clip.end
        return HStack(spacing: 5) {
            Text(target == .start ? "Start" : "End").foregroundStyle(.secondary)
            Text(Self.clock(time)).fontWeight(.medium)
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(focus == target ? trimColor.opacity(0.22) : .clear, in: Capsule())
        .contentShape(Rectangle())
        .onTapGesture {
            focus = target
            scrub(time)
        }
        .help("Click to select this edge, then use ← or → to adjust by 0.01 seconds.")
    }

    private func strip(width: CGFloat) -> some View {
        // The filmstrip reaches both sides. Map time between the inner
        // edges of the handles so neither handle can leave the view.
        let scale = (width - 2 * handleWidth) / total
        let left = handleWidth + clip.start * scale
        let right = handleWidth + clip.end * scale
        let head = handleWidth + position * scale
        let selectionWidth = max(0, right - left)
        let hovered = hoverPoint.map { beginDrag(at: $0, scale: scale, left: left, right: right, head: head).target }
        let cursor: PointerStyle = hovered == .start || hovered == .end ? .columnResize : .grabIdle
        return ZStack(alignment: .leading) {
            ClipStrip(url: url, audioOnly: audioOnly, total: total, endInset: handleWidth)
                .frame(width: width, height: stripHeight)
                .overlay(alignment: .leading) {
                    Color.black.opacity(0.56).frame(width: max(0, left))
                }
                .overlay(alignment: .trailing) {
                    Color.black.opacity(0.56).frame(width: max(0, width - right))
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .accessibilityHidden(true)

            HStack(spacing: 0) {
                handle(.start)
                Color.clear
                    .frame(width: selectionWidth)
                    .overlay(alignment: .top) { trimColor.frame(height: 3) }
                    .overlay(alignment: .bottom) { trimColor.frame(height: 3) }
                    .accessibilityElement()
                    .accessibilityLabel("Move clip")
                    .accessibilityValue(Self.clock(clip.start))
                    .modifier(TimelineControl(target: .selection, focus: $focus, nudge: nudge))
                handle(.end)
            }
            .frame(height: stripHeight)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .offset(x: left - handleWidth)

            Capsule()
                .fill(.white)
                .frame(width: 2, height: stripHeight + 10)
                .overlay(alignment: .top) { Capsule().fill(.white).frame(width: 8, height: 5) }
                .shadow(color: .black.opacity(0.8), radius: 1)
                .frame(width: 12)
                .offset(x: head - 6)
                .accessibilityElement()
                .accessibilityLabel("Playhead")
                .accessibilityValue(Self.clock(position))
                .modifier(TimelineControl(target: .playhead, focus: $focus, nudge: nudge))
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hoverPoint = point
            case .ended: hoverPoint = nil
            }
        }
        .pointerStyle(drag == nil ? cursor : .grabActive)
        .gesture(DragGesture(minimumDistance: 0)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { value in
                if drag == nil {
                    drag = beginDrag(at: value.startLocation, scale: scale, left: left, right: right, head: head)
                }
                updateDrag(value, scale: scale)
            }
            .onEnded { _ in drag = nil })
        .onChange(of: isDragging) { if !isDragging { drag = nil } }
        .help("Drag the handles to trim. Click inside to seek or outside to move the clip. Click a handle and use ← or → to adjust it by 0.01 seconds.")
    }

    private func beginDrag(at point: CGPoint, scale: CGFloat, left: CGFloat, right: CGFloat, head: CGFloat) -> Drag {
        let x = point.x
        let time = (x - handleWidth) / scale
        // The playhead cap is still grabbable when it sits on a handle.
        let overCap = point.y <= 5 || point.y >= stripHeight + 5
        if abs(x - head) < (overCap ? 8 : 3) {
            return Drag(target: .playhead, original: clip, origin: position)
        }
        if x < left && x >= left - handleWidth {
            return Drag(target: .start, original: clip, origin: clip.start)
        }
        if x > right && x <= right + handleWidth {
            return Drag(target: .end, original: clip, origin: clip.end)
        }
        if abs(x - head) < 7 {
            return Drag(target: .playhead, original: clip, origin: position)
        }
        if !canMove {
            return Drag(target: .playhead, original: clip, origin: time)
        }
        if x < left || x > right {
            return Drag(target: .selection, original: clip, origin: time - clip.duration / 2, moving: true)
        }
        return Drag(target: .selection, original: clip, origin: clip.start)
    }

    private func updateDrag(_ value: DragGesture.Value, scale: CGFloat) {
        guard let drag else { return }
        let time = drag.origin + value.translation.width / scale
        if drag.target == .selection && !drag.moving && abs(value.translation.width) <= 2 {
            focus = .playhead
            scrub((value.location.x - handleWidth) / scale)
            return
        }
        focus = drag.target
        switch drag.target {
        case .start: edit(drag.original, .start, to: time)
        case .end: edit(drag.original, .end, to: time)
        case .playhead: scrub(time)
        case .selection:
            // Keep moving even when the pointer returns to its starting point.
            self.drag?.moving = true
            edit(drag.original, .move, to: time)
        }
    }

    private func handle(_ target: Target) -> some View {
        Image(systemName: target == .start ? "chevron.right" : "chevron.left")
            .font(.system(size: 11, weight: .heavy))
            .foregroundStyle(.black)
            .frame(width: handleWidth, height: stripHeight)
            .background(trimColor)
            .accessibilityLabel(target == .start ? "Clip start" : "Clip end")
            .accessibilityValue(Self.clock(target == .start ? clip.start : clip.end))
            .accessibilityHint("Use the left and right arrows to adjust by 0.01 seconds.")
            .modifier(TimelineControl(target: target, focus: $focus, nudge: nudge))
    }

    private func scrub(_ time: Double) {
        onEdit(clip, max(clip.start, min(clip.end, time)))
    }

    private func edit(_ original: VideoTrim, _ adjustment: VideoTrim.Adjustment, to time: Double) {
        let updated = original.adjusting(adjustment, to: time, in: 0...total)
        onEdit(updated, adjustment == .end ? updated.end : updated.start)
    }

    private func nudge(_ target: Target, forward: Bool) {
        let adjustment: VideoTrim.Adjustment
        switch target {
        case .start: adjustment = .start
        case .end: adjustment = .end
        case .selection: adjustment = .move
        case .playhead:
            scrub(position + (forward ? 0.1 : -0.1))
            return
        }
        let updated = clip.nudged(adjustment, forward: forward, in: 0...total)
        onEdit(updated, target == .end ? updated.end : updated.start)
    }

    private struct TimelineControl: ViewModifier {
        let target: Target
        var focus: FocusState<Target?>.Binding
        let nudge: (Target, Bool) -> Void

        func body(content: Content) -> some View {
            content
                .focusable()
                .focused(focus, equals: target)
                .onMoveCommand { direction in
                    if direction == .left { nudge(target, false) }
                    if direction == .right { nudge(target, true) }
                }
                .accessibilityAdjustableAction { direction in
                    nudge(target, direction == .increment)
                }
        }
    }

    static func clock(_ seconds: Double) -> String {
        let ticks = Int((seconds * 100).rounded())
        return String(format: "%d:%02d.%02d", ticks / 6000, ticks / 100 % 60, ticks % 100)
    }
}

private struct ClipStrip: View {
    let url: URL
    let audioOnly: Bool
    let total: Double
    let endInset: CGFloat
    @State private var frames: [CGImage?] = []
    @State private var peaks: [Float] = []

    var body: some View {
        Color(white: 0.16)
            .overlay {
                if peaks.isEmpty && !frames.contains(where: { $0 != nil }) {
                    // Keep the timeline readable during loading or if no preview is available.
                    HStack(spacing: 0) {
                        ForEach(0..<61) { tick in
                            Rectangle().fill(.white.opacity(0.4))
                                .frame(width: 1, height: tick.isMultiple(of: 5) ? 22 : 10)
                                .frame(maxWidth: .infinity)
                        }
                    }
                } else if audioOnly {
                    Canvas { context, size in
                        let step = (size.width - 2 * endInset) / CGFloat(peaks.count)
                        let baseline = CGRect(x: 0, y: size.height / 2 - 0.5, width: size.width, height: 1)
                        context.fill(Path(baseline), with: .color(.mint.opacity(0.55)))
                        for (index, peak) in peaks.enumerated() {
                            let height = max(2, CGFloat(peak) * (size.height - 10))
                            let rect = CGRect(x: endInset + CGFloat(index) * step, y: (size.height - height) / 2,
                                              width: step * 0.7, height: height)
                            context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(.mint))
                        }
                    }
                } else {
                    GeometryReader { geometry in
                        let cell = (geometry.size.width - 2 * endInset) / CGFloat(frames.count)
                        HStack(spacing: 0) {
                            ForEach(frames.enumerated(), id: \.offset) { index, frame in
                                // Extend only the outer thumbnails so the others
                                // stay centered on their original sample times.
                                let edge = index == 0 || index == frames.count - 1
                                Color.clear
                                    .frame(width: cell + (edge ? endInset : 0))
                                    .overlay {
                                        if let frame {
                                            Image(decorative: frame, scale: 1).resizable().scaledToFill()
                                        }
                                    }
                                    .clipped()
                            }
                        }
                    }
                }
            }
            .task(id: url) {
                if audioOnly {
                    peaks = []
                    let samples = await ClipWaveform.peaks(url: url, range: 0...total, count: 164)
                    if !Task.isCancelled { peaks = samples }
                } else {
                    frames = []
                    let cells = await ClipThumbnails.load(url: url, duration: total, count: 9, range: 0...total)
                    if !Task.isCancelled { frames = cells }
                }
            }
    }
}
