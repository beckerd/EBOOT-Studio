//
//  VideoTrim.swift
//  EBOOT Studio
//

import Foundation
import ImageIO

// One selection on the source timeline, shared by the preview, video and audio.
nonisolated struct VideoTrim: Equatable, Sendable {
    static let maximumDuration: TimeInterval = 15
    var start: TimeInterval = 0
    var duration: TimeInterval = maximumDuration
    var framing = VideoFraming()

    var end: TimeInterval { start + duration }

    enum Adjustment {
        case start, end, move
    }

    // Each handle pins the other cut. Moving the clip keeps both cuts the
    // same distance apart, even when the clip is already 15 seconds long.
    func adjusting(_ adjustment: Adjustment, to time: TimeInterval, in range: ClosedRange<Double>) -> Self {
        let minimum = min(0.1, range.upperBound - range.lowerBound)
        var clip = self
        switch adjustment {
        case .start:
            clip.start = max(range.lowerBound, end - Self.maximumDuration, min(time, end - minimum))
            clip.duration = end - clip.start
        case .end:
            clip.duration = min(range.upperBound - start, Self.maximumDuration, max(minimum, time - start))
        case .move:
            clip.start = max(range.lowerBound, min(time, range.upperBound - duration))
        }
        return clip
    }

    func nudged(_ adjustment: Adjustment, forward: Bool, in range: ClosedRange<Double>) -> Self {
        let time = adjustment == .end ? end : start
        let ticks: Double = adjustment == .move ? 10 : 1
        // Preserve any fraction of a hundredth left by dragging a handle.
        let target = (time * 100 + (forward ? ticks : -ticks)) / 100
        return adjusting(adjustment, to: target, in: range)
    }

    func limited(to total: TimeInterval) -> VideoTrim? {
        guard total.isFinite, start.isFinite, start >= 0, start < total,
              duration.isFinite, duration > 0 else { return nil }
        var clip = self
        clip.duration = min(duration, total - start, Self.maximumDuration)
        return clip
    }
}

// Both the preview and the encoder place the entire source in this rectangle.
// Coordinates start at the top left. The pan position is a fraction of the
// excess on each axis, so the crop survives changes in preview resolution.
nonisolated struct VideoFraming: Equatable, Sendable {
    enum Mode: Sendable {
        case fill, fit, stretch
    }

    static let zoomRange: ClosedRange<CGFloat> = 1...4
    var mode: Mode = .fill
    var zoom: CGFloat = 1
    var x: CGFloat = 0.5
    var y: CGFloat = 0.5

    func placement(of source: CGSize, in canvas: CGSize) -> CGRect {
        guard source.width > 0, source.height > 0, canvas.width > 0, canvas.height > 0 else { return .zero }
        let horizontal = canvas.width / source.width
        let vertical = canvas.height / source.height
        switch mode {
        case .stretch:
            return CGRect(origin: .zero, size: canvas)
        case .fit:
            let scale = min(horizontal, vertical)
            let width = source.width * scale
            let height = source.height * scale
            return CGRect(x: (canvas.width - width) / 2, y: (canvas.height - height) / 2,
                          width: width, height: height)
        case .fill:
            let scale = max(horizontal, vertical) * min(Self.zoomRange.upperBound, max(1, zoom))
            let width = max(canvas.width, source.width * scale)
            let height = max(canvas.height, source.height * scale)
            return CGRect(x: (canvas.width - width) * min(1, max(0, x)),
                          y: (canvas.height - height) * min(1, max(0, y)),
                          width: width, height: height)
        }
    }

    func moved(by drag: CGSize, source: CGSize, canvas: CGSize) -> Self {
        guard mode == .fill else { return self }
        let rect = placement(of: source, in: canvas)
        var result = self
        if rect.width > canvas.width {
            result.x = min(1, max(0, x - drag.width / (rect.width - canvas.width)))
        }
        if rect.height > canvas.height {
            result.y = min(1, max(0, y - drag.height / (rect.height - canvas.height)))
        }
        return result
    }

    // Keep the source pixel under the pointer in place until a picture
    // edge reaches the canvas. The encoder still receives normalized pan.
    func zoomed(to value: CGFloat, around anchor: CGPoint, source: CGSize, canvas: CGSize) -> Self {
        guard mode == .fill else { return self }
        let old = placement(of: source, in: canvas)
        guard !old.isEmpty else { return self }
        var result = self
        result.zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, value))
        let new = result.placement(of: source, in: canvas)
        func offset(_ point: CGFloat, _ origin: CGFloat, _ before: CGFloat, _ after: CGFloat, _ extent: CGFloat) -> CGFloat {
            guard after > extent else { return 0.5 }
            let scaled = (point - origin) * after / before
            return min(1, max(0, (scaled - point) / (after - extent)))
        }
        result.x = offset(anchor.x, old.minX, old.width, new.width, canvas.width)
        result.y = offset(anchor.y, old.minY, old.height, new.height, canvas.height)
        return result
    }
}

// ImageIO reports a delay per GIF image. Build the timeline from metadata so
// seeking to a late clip doesn't require rendering every preceding frame.
nonisolated struct GIFTimeline: Sendable {
    private let ends: [TimeInterval]
    var duration: TimeInterval { ends.last ?? 0 }

    init(source: CGImageSource, isCancelled: () -> Bool = { false }) throws {
        var ends: [TimeInterval] = []
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw AnimatedIconError.unreadable }
        for index in 0..<count {
            if isCancelled() { throw CancellationError() }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let timing = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = timing?[kCGImagePropertyGIFUnclampedDelayTime] as? Double
                ?? timing?[kCGImagePropertyGIFDelayTime] as? Double ?? 0.1
            // Very small delays are conventionally displayed for a tenth of a second.
            ends.append((ends.last ?? 0) + (delay.isFinite && delay >= 0.011 ? delay : 0.1))
        }
        self.ends = ends
    }

    func index(at time: TimeInterval) -> Int {
        var low = 0
        var high = ends.count - 1
        while low < high {
            let middle = (low + high) / 2
            if ends[middle] <= time { low = middle + 1 } else { high = middle }
        }
        return low
    }
}
