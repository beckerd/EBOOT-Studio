//
//  CInterface.swift
//  EBOOT Studio
//
//  The engine as C functions, for the Windows app. The Mac app calls the
//  engine directly, so only the package has these.
//
//  Paths and other text are UTF-8. Whatever a function returns through a
//  pointer belongs to the caller: objects go back to eboot_release, text and
//  data to eboot_free. Functions that can fail return an Outcome, and a
//  message to show when it's `failed`.
//

#if SWIFT_PACKAGE

import Foundation

public typealias EngineText = UnsafePointer<CChar>
public typealias EngineObject = UnsafeMutableRawPointer
public typealias EngineResult = UnsafeMutablePointer<UnsafeMutableRawPointer?>
public typealias EngineProgress = @convention(c) (UnsafeMutableRawPointer?, Double, EngineText?) -> Void

private enum Outcome: Int32 {
    case success, failed, cancelled, notAGame
}

private func attempt(_ message: EngineResult, _ body: () throws -> Void) -> Int32 {
    do {
        try body()
        return Outcome.success.rawValue
    } catch is CancellationError {
        return Outcome.cancelled.rawValue
    } catch PSPISOError.notAnISO, PSPISOError.notAPSPGame {
        return Outcome.notAGame.rawValue
    } catch {
        message.pointee = copy(describe(error))
        return Outcome.failed.rawValue
    }
}

private func describe(_ error: Error) -> String {
    if let error = error as? POSIXError, error.code == .ENOENT { return "The file doesn’t exist." }
    if let text = (error as? LocalizedError)?.errorDescription { return text }
    return (error as NSError).localizedFailureReason ?? error.localizedDescription
}

// MARK: - Passing values

private func copy(_ bytes: UnsafeRawBufferPointer) -> UnsafeMutableRawPointer {
    let memory = UnsafeMutableRawPointer.allocate(byteCount: max(1, bytes.count), alignment: 16)
    if let start = bytes.baseAddress { memory.copyMemory(from: start, byteCount: bytes.count) }
    return memory
}

private func copy(_ text: String) -> UnsafeMutableRawPointer {
    text.utf8CString.withUnsafeBytes { copy($0) }
}

private func hand(_ data: Data, _ result: EngineResult, _ count: UnsafeMutablePointer<Int>) {
    result.pointee = data.withUnsafeBytes { copy($0) }
    count.pointee = data.count
}

private func json(_ value: some Encodable) throws -> UnsafeMutableRawPointer {
    copy(String(decoding: try JSONEncoder().encode(value), as: UTF8.self))
}

private func decode<Value: Decodable>(_ text: EngineText) throws -> Value {
    try JSONDecoder().decode(Value.self, from: Data(String(cString: text).utf8))
}

private func file(_ path: EngineText) -> URL {
    URL(fileURLWithPath: String(cString: path), isDirectory: false)
}

private func file(_ path: String) -> URL {
    URL(fileURLWithPath: path, isDirectory: false)
}

private func data(_ bytes: UnsafeRawPointer?, _ count: Int) -> Data {
    bytes.map { Data(bytes: $0, count: count) } ?? Data()
}

private func retain(_ object: AnyObject) -> EngineObject {
    Unmanaged.passRetained(object).toOpaque()
}

private func object<Kind: AnyObject>(_ pointer: EngineObject) -> Kind {
    unsafeDowncast(Unmanaged<AnyObject>.fromOpaque(pointer).takeUnretainedValue(), to: Kind.self)
}

@c(eboot_free)
public func freeMemory(_ memory: UnsafeMutableRawPointer?) {
    memory?.deallocate()
}

@c(eboot_release)
public func releaseObject(_ object: EngineObject?) {
    object.map { Unmanaged<AnyObject>.fromOpaque($0).release() }
}

// Before anything else: the folder with the engine's own files.
@c(eboot_start)
public func start(_ resources: EngineText) {
    EngineResources.folder = URL(fileURLWithPath: String(cString: resources), isDirectory: true)
}

@c(eboot_token_create)
public func createToken() -> EngineObject {
    retain(CancelToken())
}

@c(eboot_token_cancel)
public func cancel(_ token: EngineObject) {
    let token: CancelToken = object(token)
    token.isCancelled = true
}

// MARK: - Games

// The app can show an open game while another thread is saving it.
private final class OpenGame {
    private let lock = NSLock()
    private var game: GameFile
    private var source: URL
    private var revision: FileRevision

    init(_ game: GameFile, _ source: URL, _ revision: FileRevision) {
        self.game = game
        self.source = source
        self.revision = revision
    }

    var current: GameFile { lock.withLock { game } }

    func export(_ section: String, to destination: URL) throws {
        let (bytes, source) = lock.withLock { (game.sections[section] ?? Data(), self.source) }
        try SafeOutput.export(bytes, from: source, to: destination)
    }

    // Returns whether that made a difference.
    func replace(_ section: String, with data: Data) throws -> Bool {
        try lock.withLock {
            let old = game.sections[section] ?? Data()
            if !data.isEmpty { try GameFile.check(data, for: section, replacing: old) }
            guard data != old else { return false }
            game.sections[section] = data
            return true
        }
    }

    // The edits stay as they were when saving fails.
    func save(title: String?, to destination: URL, cancel: CancelToken, progress: (Double) -> Void) throws {
        var (saved, source, revision) = lock.withLock { (game, self.source, self.revision) }
        if let title, title != saved.title { try saved.setTitle(title) }
        revision = try saved.save(from: source, revision: revision, to: destination, cancel: cancel, progress: progress)
        saved.markSaved()
        source = destination
        lock.withLock { (game, self.source, self.revision) = (saved, source, revision) }
    }
}

private struct GameReport: Encodable {
    struct Section: Encodable {
        let size: Int
        var width, height: Int?
        var seconds: Double?
        var codec: String?
    }

    let isDisc: Bool
    let title: String?
    let profiles: [Bool]?
    let sections: [String: Section]

    init(_ game: GameFile) {
        if case .pbp(let file) = game {
            isDisc = false
            profiles = file.popsProfiles
        } else {
            isDisc = true
            profiles = nil
        }
        title = game.title
        var sections: [String: Section] = [:]
        for name in PSPISOFile.sectionNames where name != "PARAM.SFO" {
            guard let data = game.sections[name], !data.isEmpty else { continue }
            var section = Section(size: data.count)
            switch name {
            case "ICON1.PMF":
                if let size = PMFInspector.dimensions(data) { (section.width, section.height) = (size.width, size.height) }
                section.seconds = PMFInspector.duration(data)
            case "SND0.AT3":
                if let sound = AT3Inspector.info(data) { (section.codec, section.seconds) = (sound.codec, sound.duration) }
            default:
                if let size = PNGInspector.dimensions(data) { (section.width, section.height) = (size.width, size.height) }
            }
            sections[name] = section
        }
        self.sections = sections
    }
}

@c(eboot_game_open)
public func openGame(_ path: EngineText, _ token: EngineObject, _ progress: EngineProgress, _ context: UnsafeMutableRawPointer?,
                     _ result: EngineResult, _ message: EngineResult) -> Int32 {
    attempt(message) {
        let url = file(path)
        if url.pathExtension.lowercased() == "pbp" {
            let (game, revision) = try GameFile.openPBP(at: url, cancel: object(token)) { progress(context, $0, nil) }
            result.pointee = retain(OpenGame(.pbp(game), url, revision))
        } else {
            let (game, revision) = try GameFile.openDisc(at: url)
            result.pointee = retain(OpenGame(.iso(game), url, revision))
        }
    }
}

@c(eboot_game_report)
public func reportGame(_ game: EngineObject, _ result: EngineResult, _ message: EngineResult) -> Int32 {
    attempt(message) {
        let game: OpenGame = object(game)
        result.pointee = try json(GameReport(game.current))
    }
}

@c(eboot_game_section)
public func readSection(_ game: EngineObject, _ section: EngineText, _ result: EngineResult, _ count: UnsafeMutablePointer<Int>) {
    let game: OpenGame = object(game)
    hand(game.current.sections[String(cString: section)] ?? Data(), result, count)
}

// No bytes at all takes the section out.
@c(eboot_game_replace)
public func replaceSection(_ game: EngineObject, _ section: EngineText, _ bytes: UnsafeRawPointer?, _ count: Int,
                           _ changed: UnsafeMutablePointer<Int32>, _ message: EngineResult) -> Int32 {
    attempt(message) {
        let game: OpenGame = object(game)
        changed.pointee = try game.replace(String(cString: section), with: data(bytes, count)) ? 1 : 0
    }
}

@c(eboot_game_save)
public func saveGame(_ game: EngineObject, _ title: EngineText?, _ path: EngineText, _ token: EngineObject,
                     _ progress: EngineProgress, _ context: UnsafeMutableRawPointer?, _ message: EngineResult) -> Int32 {
    attempt(message) {
        let game: OpenGame = object(game)
        try game.save(title: title.map { String(cString: $0) }, to: file(path), cancel: object(token)) { progress(context, $0, nil) }
    }
}

@c(eboot_game_export)
public func exportSection(_ game: EngineObject, _ section: EngineText, _ path: EngineText, _ message: EngineResult) -> Int32 {
    attempt(message) {
        let game: OpenGame = object(game)
        try game.export(String(cString: section), to: file(path))
    }
}

// MARK: - Icons and music

@c(eboot_is_ready_made)
public func isReadyMade(_ path: EngineText, _ section: EngineText) -> Int32 {
    GameFile.isReadyMade(file(path), for: String(cString: section)) ? 1 : 0
}

// An icon's H.264 stream, for a decoder to play.
@c(eboot_icon_video)
public func iconVideo(_ bytes: UnsafeRawPointer, _ count: Int, _ result: EngineResult, _ resultCount: UnsafeMutablePointer<Int>,
                      _ pictures: UnsafeMutablePointer<Int32>, _ message: EngineResult) -> Int32 {
    attempt(message) {
        let icon = data(bytes, count)
        guard PMFInspector.isComplete(icon) else { throw PBPError.notAPMF }
        let video = try PMFReader.video(in: icon)
        pictures.pointee = Int32(clamping: PMFReader.pictureCount(in: video))
        hand(video, result, resultCount)
    }
}

// An icon from an H.264 stream encoded to its limits.
@c(eboot_icon_make)
public func makeIcon(_ bytes: UnsafeRawPointer, _ count: Int, _ result: EngineResult, _ resultCount: UnsafeMutablePointer<Int>,
                     _ message: EngineResult) -> Int32 {
    attempt(message) { hand(try PMFWriter.file(fromStream: data(bytes, count)), result, resultCount) }
}

// Music as a WAV file, to play.
@c(eboot_music_wave)
public func musicWave(_ bytes: UnsafeRawPointer, _ count: Int, _ result: EngineResult, _ resultCount: UnsafeMutablePointer<Int>,
                      _ message: EngineResult) -> Int32 {
    attempt(message) { hand(try ATRACPreviewDecoder.waveFile(from: data(bytes, count)), result, resultCount) }
}

// Music from 16-bit stereo sound at 44.1 kHz.
@c(eboot_music_make)
public func makeMusic(_ samples: UnsafePointer<Int16>, _ count: Int, _ token: EngineObject, _ progress: EngineProgress,
                      _ context: UnsafeMutableRawPointer?, _ result: EngineResult, _ resultCount: UnsafeMutablePointer<Int>,
                      _ message: EngineResult) -> Int32 {
    attempt(message) {
        let token: CancelToken = object(token)
        let music = try AT3Encoder.file(fromStereo44k: Array(UnsafeBufferPointer(start: samples, count: count)),
                                        progress: { progress(context, $0, nil) }, isCancelled: { token.isCancelled })
        hand(music, result, resultCount)
    }
}

// MARK: - Clips

private final class Clip {
    let edit: ClipEdit
    init(_ edit: ClipEdit) { self.edit = edit }
}

// Remembers a video or sound file as it is now.
@c(eboot_clip_open)
public func openClip(_ path: EngineText, _ result: EngineResult, _ message: EngineResult) -> Int32 {
    attempt(message) { result.pointee = retain(Clip(try ClipEdit(url: file(path)))) }
}

// Fails once the file has changed or gone.
@c(eboot_clip_check)
public func checkClip(_ clip: EngineObject, _ message: EngineResult) -> Int32 {
    attempt(message) {
        let clip: Clip = object(clip)
        try clip.edit.checkSource()
    }
}

// A trim is six numbers: its start and duration, then the framing's mode,
// zoom, x and y.
public typealias EngineTrim = UnsafeMutablePointer<Double>

private let framingModes: [VideoFraming.Mode] = [.fill, .fit, .stretch]
private let adjustments: [VideoTrim.Adjustment] = [.start, .end, .move]

private func change(_ values: EngineTrim, _ body: (VideoTrim) -> VideoTrim) {
    let framing = VideoFraming(mode: framingModes[Int(values[2])], zoom: values[3], x: values[4], y: values[5])
    let trim = body(VideoTrim(start: values[0], duration: values[1], framing: framing))
    values[0] = trim.start
    values[1] = trim.duration
    values[3] = Double(trim.framing.zoom)
    values[4] = Double(trim.framing.x)
    values[5] = Double(trim.framing.y)
}

@c(eboot_trim_adjust)
public func adjustTrim(_ trim: EngineTrim, _ adjustment: Int32, _ time: Double, _ lower: Double, _ upper: Double) {
    change(trim) { $0.adjusting(adjustments[Int(adjustment)], to: time, in: lower...upper) }
}

@c(eboot_trim_nudge)
public func nudgeTrim(_ trim: EngineTrim, _ adjustment: Int32, _ forward: Int32, _ lower: Double, _ upper: Double) {
    change(trim) { $0.nudged(adjustments[Int(adjustment)], forward: forward != 0, in: lower...upper) }
}

// Returns 0 when the clip lies outside a source this long.
@c(eboot_trim_limit)
public func limitTrim(_ trim: EngineTrim, _ total: Double) -> Int32 {
    var fits: Int32 = 0
    change(trim) {
        guard let limited = $0.limited(to: total) else { return $0 }
        fits = 1
        return limited
    }
    return fits
}

@c(eboot_framing_place)
public func placeFraming(_ trim: EngineTrim, _ width: Double, _ height: Double, _ canvasWidth: Double, _ canvasHeight: Double,
                         _ rect: UnsafeMutablePointer<Double>) {
    change(trim) {
        let place = $0.framing.placement(of: CGSize(width: width, height: height), in: CGSize(width: canvasWidth, height: canvasHeight))
        (rect[0], rect[1]) = (Double(place.origin.x), Double(place.origin.y))
        (rect[2], rect[3]) = (Double(place.width), Double(place.height))
        return $0
    }
}

@c(eboot_framing_move)
public func moveFraming(_ trim: EngineTrim, _ x: Double, _ y: Double, _ width: Double, _ height: Double,
                        _ canvasWidth: Double, _ canvasHeight: Double) {
    change(trim) {
        var trim = $0
        trim.framing = trim.framing.moved(by: CGSize(width: x, height: y), source: CGSize(width: width, height: height),
                                          canvas: CGSize(width: canvasWidth, height: canvasHeight))
        return trim
    }
}

@c(eboot_framing_zoom)
public func zoomFraming(_ trim: EngineTrim, _ zoom: Double, _ x: Double, _ y: Double, _ width: Double, _ height: Double,
                        _ canvasWidth: Double, _ canvasHeight: Double) {
    change(trim) {
        var trim = $0
        trim.framing = trim.framing.zoomed(to: zoom, around: CGPoint(x: x, y: y), source: CGSize(width: width, height: height),
                                           canvas: CGSize(width: canvasWidth, height: canvasHeight))
        return trim
    }
}

// MARK: - PSX discs

private struct DiscFiles: Decodable {
    let images: [String]
    let sheet: String?
}

// How the images belong together: their order, as positions in the list that
// came in, and what the sheet says about them.
private struct DiscReport: Encodable {
    var order: [Int] = []
    var issue: String?
    var files = 0
    var tracks = 0
    var hasAudio = false
    var canEncodeAudio = false
}

@c(eboot_disc_report)
public func reportDisc(_ request: EngineText, _ result: EngineResult, _ message: EngineResult) -> Int32 {
    attempt(message) {
        let files: DiscFiles = try decode(request)
        let images = files.images.map { file($0) }
        var report = DiscReport()
        report.order = images.indices.sorted {
            images[$0].lastPathComponent.localizedStandardCompare(images[$1].lastPathComponent) == .orderedAscending
        }
        if let sheet = files.sheet {
            do {
                var disc = PSXConversionOptions.Disc(imageURLs: images, discID: "")
                try disc.readSheet(at: file(sheet))
                if let cue = disc.cue {
                    report.files = cue.files.count
                    report.tracks = cue.tracks.count
                    report.hasAudio = cue.hasAudio
                    report.canEncodeAudio = cue.canEncodeAudio
                    report.order = try cue.orderedImages(images).compactMap { images.firstIndex(of: $0) }
                }
            } catch {
                report.issue = describe(error)
            }
        }
        result.pointee = try json(report)
    }
}

@c(eboot_is_psp_disc)
public func isPSPDisc(_ path: EngineText) -> Int32 {
    (try? PSPISOFile(url: file(path))) == nil ? 0 : 1
}

private struct Conversion: Decodable {
    struct Disc: Decodable {
        let images: [String]
        let sheet, subchannel, profile: String?
        let id: String
        let useRawAudio: Bool
    }

    let discs: [Disc]
    let output, title: String
    let useOriginalBootScreen, useBuiltInProfiles: Bool
}

@c(eboot_convert)
public func convert(_ request: EngineText, _ token: EngineObject, _ progress: EngineProgress,
                    _ context: UnsafeMutableRawPointer?, _ message: EngineResult) -> Int32 {
    attempt(message) {
        let token: CancelToken = object(token)
        let conversion: Conversion = try decode(request)
        let discs = try conversion.discs.map { files in
            if token.isCancelled { throw CancellationError() }
            var disc = PSXConversionOptions.Disc(
                imageURLs: files.images.map { file($0) }, discID: files.id.trimmingCharacters(in: .whitespacesAndNewlines),
                subURL: files.subchannel.map { file($0) }, configURL: files.profile.map { file($0) }, useRawAudio: files.useRawAudio)
            if let sheet = files.sheet { try disc.readSheet(at: file(sheet)) }
            return disc
        }
        var options = PSXConversionOptions(discs: discs, outputURL: file(conversion.output), gameTitle: conversion.title,
                                           icon0PNG: nil, pic0PNG: nil, pic1PNG: nil)
        if conversion.useOriginalBootScreen, let url = EngineResources.url("ps1_boot", "png") {
            options.bootLogoPNG = try Data(contentsOf: url)
        }
        if !conversion.useBuiltInProfiles { options.automaticProfiles = nil }
        try PSXConverter.convert(options: options, isCancelled: { token.isCancelled }) { value, status in
            status.withCString { progress(context, value, $0) }
        }
    }
}

#endif
