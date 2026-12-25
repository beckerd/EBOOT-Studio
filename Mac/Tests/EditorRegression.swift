import AppKit
import AVFoundation
import Foundation
import Testing

struct EditorRegression {
    @MainActor private final class WindowDelegate: NSObject, NSWindowDelegate {
        var allowsClose = false
        func windowShouldClose(_ sender: NSWindow) -> Bool { allowsClose }
    }

    @Test @MainActor static func preservesDelegateAcrossWorkflowChanges() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                              backing: .buffered, defer: true)
        let original = WindowDelegate()
        window.delegate = original
        let welcome = EditorWindow.Observer()
        let editor = EditorWindow.Observer()
        window.contentView?.addSubview(welcome)
        window.contentView?.addSubview(editor)
        welcome.removeFromSuperview()
        #expect(window.delegate === editor.guardDelegate)
        #expect(editor.guardDelegate.original === original)
        #expect(window.delegate?.windowShouldClose?(window) == false)
        original.allowsClose = true
        #expect(window.delegate?.windowShouldClose?(window) == true)
        editor.removeFromSuperview()
        #expect(window.delegate === original)
    }

    @Test @MainActor static func closeAndQuitProtection() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable],
                              backing: .buffered, defer: true)
        let observer = EditorWindow.Observer()
        let guardDelegate = observer.guardDelegate
        var confirmations = 0
        guardDelegate.confirmClose = { confirmations += 1; return false }
        window.contentView = observer
        #expect(window.delegate === guardDelegate)
        #expect(CloseGuard.unsavedCount(in: [window]) == 0)

        observer.edited = true
        guardDelegate.hasPendingChanges = { true }
        observer.connect()
        #expect(window.isDocumentEdited)
        #expect(CloseGuard.unsavedCount(in: [window]) == 1)
        guardDelegate.saving = { true }
        #expect(window.delegate?.windowShouldClose?(window) == false)
        #expect(confirmations == 0)
        guardDelegate.saving = { false }
        #expect(window.delegate?.windowShouldClose?(window) == false)
        #expect(confirmations == 1)
        #expect(CloseGuard.unsavedCount(in: [window]) == 1)

        guardDelegate.confirmClose = { true }
        #expect(window.delegate?.windowShouldClose?(window) == true)
        // AppKit may ask to terminate after closing the last window.
        #expect(CloseGuard.unsavedCount(in: [window]) == 0)
        observer.disconnect()
        #expect(window.delegate == nil)
    }

    private static func pbp(offsets: [UInt32]) -> Data {
        var value = PBPFile.magic
        value.appendUInt32LE(0x10000)
        for offset in offsets { value.appendUInt32LE(offset) }
        value.append(contentsOf: 1...16)
        return value
    }

    @Test static func invalidPBPRanges() throws {
        for offsets: [UInt32] in [
            [39, 40, 40, 40, 44, 48, 48, 56],
            [40, 44, 40, 44, 44, 48, 48, 56],
            [40, 40, 40, 40, 40, 40, 55, 57],
            [40, 40, 40, 40, 40, 40, 40, .max],
        ] {
            #expect(throws: PBPError.self) { try PBPFile(data: pbp(offsets: offsets)) }
        }
        let original = pbp(offsets: [44, 44, 44, 44, 44, 48, 48, 56])
        let game = try PBPFile(data: original)
        #expect(game.sections["ICON1.PMF"]?.isEmpty == true)
        #expect(game.sections["DATA.PSAR"]?.isEmpty == true)
        let roundTrip = try game.serializedParts().reduce(into: Data()) { $0.append($1) }
        #expect(original == roundTrip)
    }

    @Test static func checksFreeSpaceBeforeWriting() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("game.iso")
        let original = Data([1, 2, 3])
        try original.write(to: destination)
        do {
            try SafeOutput.write(to: destination) { draft in
                try SafeOutput.requireSpace(bytes: 1, at: draft)
                try SafeOutput.requireSpace(bytes: UInt64.max, at: draft)
                Issue.record("Did not report insufficient disk space")
            }
        } catch SafeOutput.WriteError.insufficientSpace(let required, let available) {
            #expect(required > available)
        }
        #expect(try Data(contentsOf: destination) == original)
    }

    @Test(arguments: [1, 2])
    static func atrac3plusPreview(channels: Int) throws {
        // A single muted channel unit followed by a terminator.
        let header: [UInt8] = channels == 1 ? [0, 0x80, 0x30] : [0x20, 0x80, 0, 0x18]
        let frameSize = 0x2e8
        let frame = Data(header) + Data(count: frameSize - header.count)
        var track = Data("RIFF".utf8)
        track.appendUInt32LE(UInt32(60 + frameSize * 2))
        track.append(Data("WAVEfmt ".utf8))
        track.appendUInt32LE(40)
        track.appendUInt16LE(0xfffe)
        track.appendUInt16LE(UInt16(channels))
        track.appendUInt32LE(44100)
        track.appendUInt32LE(UInt32(44100 * frameSize / 2048))
        track.appendUInt16LE(UInt16(frameSize))
        track.appendUInt16LE(0)
        track.appendUInt16LE(22)
        track.appendUInt16LE(0)
        track.appendUInt32LE(channels == 1 ? 4 : 3)
        track.append(contentsOf: [0xbf, 0xaa, 0x23, 0xe9, 0x58, 0xcb, 0x71, 0x44,
                                  0xa1, 0x19, 0xff, 0xfa, 0x01, 0xe4, 0xce, 0x62])
        track.append(Data("data".utf8))
        track.appendUInt32LE(UInt32(frameSize * 2))
        track.append(frame)
        track.append(frame)
        let samples = try ATRACPreviewDecoder.samples(from: track)
        #expect(samples.count == 4096 * channels)
        #expect(samples.allSatisfy { $0 == 0 })
        // An early terminator must never replay the previous samples.
        track[track.count - frameSize] = 0x60
        #expect(throws: ATRACPreviewDecoder.Failure.self) {
            try ATRACPreviewDecoder.samples(from: track)
        }
    }

    @Test(arguments: [105, 132])
    static func musicPreview(kbps: Int) async throws {
        let count = 16_384
        let radiansPerSample = 2 * Double.pi * 440 / 44_100
        var input: [Int16] = []
        for i in 0..<count {
            input.append(Int16(12_000 * sin(Double(i) * radiansPerSample)))
            input.append(0)
        }
        let sound = try AT3Encoder.file(fromStereo44k: input, kbps: kbps)
        let pcm = try ATRACPreviewDecoder.samples(from: sound)
        try #require(pcm.count == input.count)
        var peak = 0
        var silent = 0
        var crossings = 0
        for i in 1..<count {
            peak = max(peak, abs(Int(pcm[2*i])))
            silent = max(silent, abs(Int(pcm[2*i+1])))
            if pcm[2*i-2] < 0, pcm[2*i] >= 0 { crossings += 1 }
        }
        #expect(peak > 5000 && peak < 20000)
        #expect(silent < 10)
        #expect((155...175).contains(crossings))
        let wave = try await ATRACPreviewDecoder.wave(from: sound)
        let audio = try AVAudioPlayer(data: wave)
        #expect(audio.numberOfChannels == 2)
        #expect(abs(audio.duration - Double(count) / 44100) < 0.002)
        #expect(throws: ATRACPreviewDecoder.Failure.self) {
            try ATRACPreviewDecoder.samples(from: sound.dropLast())
        }
    }
}
