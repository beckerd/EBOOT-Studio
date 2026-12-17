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

    var end: TimeInterval { start + duration }

    func limited(to total: TimeInterval) -> VideoTrim? {
        guard total.isFinite, start.isFinite, start >= 0, start < total,
              duration.isFinite, duration > 0 else { return nil }
        return VideoTrim(start: start, duration: min(duration, total - start, Self.maximumDuration))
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
