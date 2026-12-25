import Foundation
import Testing

struct VideoTimingRegression {
    @Test static func checkVideoTiming() throws {
        let first = AnimatedIcon.Frame(luma: [40], chroma: [])
        let second = AnimatedIcon.Frame(luma: [80], chroma: [])
        let video = try AnimatedIcon.film(fromVideoFrames: [nil, nil, first, nil, second, nil])
        #expect(video.frames.map(\.luma) == [[40], [80]])
        #expect(video.order == [0, 0, 0, 0, 1, 1], "Missing pictures shifted the video timeline")
        do {
            _ = try AnimatedIcon.film(fromVideoFrames: [nil, nil])
            Issue.record("Accepted video with no pictures")
        } catch AnimatedIconError.unreadable {}
    }
}
