#if canImport(EBOOTCore)
@testable import EBOOTCore
#endif
import Foundation
import Testing

struct ClipEditingRegression {
    @Test static func reopenedClipKeepsTrimAndFraming() {
        let framing = VideoFraming(zoom: 2.25, x: 0.15, y: 0.7)
        let saved = VideoTrim(start: 21.43, duration: 5.5, framing: framing)
        #expect(saved.limited(to: 40) == saved)
        #expect(saved.limited(to: 25) == VideoTrim(start: saved.start, duration: 25 - saved.start, framing: framing))
        #expect(saved.limited(to: saved.start) == nil)
    }

    @Test static func handlesPinTheOppositeCut() {
        let clip = VideoTrim(start: 20, duration: 10, framing: .init(zoom: 2))
        let range = 0.0...60
        let left = clip.adjusting(.start, to: 18.4, in: range)
        #expect(left.start == 18.4 && left.end == 30)
        #expect(left.framing == clip.framing)
        let right = left.adjusting(.end, to: 25, in: range)
        #expect(right.start == left.start && right.end == 25)
        #expect(clip.adjusting(.start, to: 0, in: range).start == 15)
        #expect(clip.adjusting(.end, to: 50, in: range).end == 35)
        #expect(clip.adjusting(.start, to: 50, in: range).start == 29.9)
        #expect(clip.adjusting(.end, to: 10, in: range).duration == 0.1)
    }

    @Test static func moveNearSourceEdges() {
        let clip = VideoTrim(framing: .init(zoom: 3))
        let moved = clip.adjusting(.move, to: 200, in: 0...120)
        #expect(moved.start == 105 && moved.duration == 15 && moved.framing == clip.framing)
        #expect(moved.adjusting(.move, to: -2, in: 0...120) == clip)
        let nudged = moved.nudged(.move, forward: false, in: 0...120)
        #expect(nudged.start == 104.9 && nudged.duration == 15)
    }

    @Test static func nudgeEdgesAcrossWholeSeconds() {
        let original = VideoTrim(start: 1.993, duration: 3.014, framing: .init(zoom: 2))
        var clip = original
        for step in 1...100 {
            let previousEnd = clip.end
            clip = clip.nudged(.start, forward: true, in: 0...10)
            #expect(abs(clip.start - (original.start + Double(step) / 100)) < 1e-10)
            #expect(abs(clip.end - previousEnd) < 1e-10)
            let previousStart = clip.start
            clip = clip.nudged(.end, forward: false, in: 0...10)
            #expect(abs(clip.end - (original.end - Double(step) / 100)) < 1e-10)
            #expect(clip.start == previousStart)
        }
        #expect(clip.framing == original.framing)
    }

    @Test static func edgeNudgesRespectLimits() {
        let clip = VideoTrim(start: 0.004, duration: 1.992)
        #expect(clip.nudged(.start, forward: false, in: 0...2).start == 0)
        #expect(clip.nudged(.end, forward: true, in: 0...2).end == 2)
        let longest = VideoTrim(start: 5)
        #expect(longest.nudged(.start, forward: false, in: 0...30) == longest)
        #expect(longest.nudged(.end, forward: true, in: 0...30) == longest)
        let shortest = VideoTrim(duration: 0.1)
        #expect(shortest.nudged(.start, forward: true, in: 0...30) == shortest)
        #expect(shortest.nudged(.end, forward: false, in: 0...30) == shortest)
    }

    @Test static func veryShortClip() {
        let clip = VideoTrim(duration: 0.04)
        for adjustment in [VideoTrim.Adjustment.start, .end, .move] {
            #expect(clip.adjusting(adjustment, to: 1, in: 0...0.04) == clip)
            #expect(clip.adjusting(adjustment, to: -1, in: 0...0.04) == clip)
        }
    }

    @Test static func zoomKeepsPointUnderPointer() {
        let canvas = CGSize(width: 504, height: 280)
        let source = CGSize(width: 600, height: 600)
        let point = CGPoint(x: 421, y: 75)
        let framing = VideoFraming(x: 0.5, y: 0.25)
        let zoomed = framing.zoomed(to: 2, around: point, source: source, canvas: canvas)
        let old = framing.placement(of: source, in: canvas)
        let new = zoomed.placement(of: source, in: canvas)
        #expect(abs((point.x - old.minX) * 2 - (point.x - new.minX)) < 0.0001)
        #expect(abs((point.y - old.minY) * 2 - (point.y - new.minY)) < 0.0001)
        #expect(zoomed.zoomed(to: 0, around: point, source: source, canvas: canvas) == framing)
        #expect(zoomed.zoomed(to: 5, around: point, source: source, canvas: canvas).zoom == 4)
        for mode in [VideoFraming.Mode.fit, .stretch] {
            let other = VideoFraming(mode: mode)
            #expect(other.zoomed(to: 2, around: point, source: source, canvas: canvas) == other)
        }
    }
}
