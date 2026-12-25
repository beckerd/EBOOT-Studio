//
//  ClipThumbnails.swift
//  EBOOT Studio
//

import AVFoundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum ClipThumbnails {
    private static let maximumSize = 180

    @concurrent
    static func load(url: URL, duration: Double, count: Int, range: ClosedRange<Double>) async -> [CGImage?] {
        guard count > 0 else { return [] }
        var images = [CGImage?](repeating: nil, count: count)
        let start = max(0, range.lowerBound)
        let end = min(duration, range.upperBound)
        guard !Task.isCancelled, duration.isFinite, start < end else { return images }
        let interval = (end - start) / Double(count)
        let times = images.indices.map { start + (Double($0) + 0.5) * interval }

        if UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .gif) == true {
            let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
                  let timeline = try? GIFTimeline(source: source, isCancelled: { Task.isCancelled }) else { return images }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumSize,
                kCGImageSourceShouldCacheImmediately: true
            ]
            var previousIndex: Int?
            for (slot, time) in times.enumerated() {
                if Task.isCancelled { break }
                let index = timeline.index(at: time)
                if index == previousIndex {
                    images[slot] = images[slot - 1]
                } else {
                    images[slot] = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
                    previousIndex = index
                }
            }
            return images
        }

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maximumSize, height: maximumSize)
        // Allow a nearby keyframe within the cell when the timeline spans a long movie.
        let tolerance = CMTime(seconds: interval / 2, preferredTimescale: 60_000)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        // Results can arrive out of order, and very short cells can share a timestamp.
        var slots = [CMTime: [Int]]()
        for (slot, time) in times.enumerated() {
            slots[CMTime(seconds: time, preferredTimescale: 60_000), default: []].append(slot)
        }
        let requests = slots.keys.sorted()
        for await result in generator.images(for: requests) {
            if Task.isCancelled { break }
            if let positions = slots[result.requestedTime], let image = try? result.image {
                for slot in positions { images[slot] = image }
            }
        }
        if Task.isCancelled {
            generator.cancelAllCGImageGeneration()
            return images
        }
        // A batch can fail on repeated requests for a movie's final frame.
        // Seek once and reuse it only for empty cells within that frame.
        if images[count - 1] == nil, let last = requests.last {
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            if let frame = try? await generator.image(at: last) {
                for slot in images.indices.reversed() {
                    guard images[slot] == nil, times[slot] >= frame.actualTime.seconds else { break }
                    images[slot] = frame.image
                }
            }
        }
        return images
    }
}
