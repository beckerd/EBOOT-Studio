//
//  ContentView.swift
//  EBOOT Studio
//

import SwiftUI
import UniformTypeIdentifiers
import AppKit

// The window's backdrop: white in light appearance, near-black in dark.
private let canvas = Color(nsColor: .textBackgroundColor)

struct ContentView: View {
    @State private var game: GameFile?
    @State private var sourceURL: URL?
    @State private var hasArtworkChanges = false
    @State private var isTargeted = false
    @State private var errorMessage: String?
    @State private var titleText: String = ""
    @State private var titleAvailable: Bool = false
    @FocusState private var focus: FocusTarget?
    @State private var conversionRequest: ConversionRequest?

    // Bundles the "open the converter" trigger and its pre-loaded URLs into
    // a single Identifiable value so the sheet presentation is atomic with
    // its payload (no risk of the sheet opening before the URLs are set).
    struct ConversionRequest: Identifiable {
        let id = UUID()
        let urls: [URL]
    }
    @State private var isSaving = false
    @State private var saveProgress: Double = 0
    @State private var savedFileURL: URL?
    @State private var saveTaskToken: CancelToken?
    @State private var isLoading = false
    @State private var loadProgress: Double = 0
    @State private var loadTaskToken: CancelToken?
    @State private var isConverting = false
    @State private var convertProgress: Double = 0
    @State private var convertTaskToken: CancelToken?
    // The sound of a video that became the icon, when the game already had
    // music and the user is being asked which to keep.
    @State private var offeredMusic: Data?

    // Reference type so background threads can flip cancellation cooperatively.
    nonisolated final class CancelToken: @unchecked Sendable {
        var isCancelled = false
    }

    enum FocusTarget {
        case editWorkflow, convertWorkflow, title
    }

    var body: some View {
        Group {
            if game != nil {
                editorView
            } else {
                welcomeView
            }
        }
        .frame(minWidth: 560, minHeight: 480)
        .background(canvas.ignoresSafeArea())
        .overlay {
            if isSaving {
                progressOverlay(title: "Saving…", progress: saveProgress) {
                    cancelSave()
                }
            } else if isLoading {
                progressOverlay(title: "Opening…", progress: loadProgress) {
                    cancelLoad()
                }
            } else if isConverting {
                progressOverlay(title: "Converting…", progress: convertProgress) {
                    cancelConversion()
                }
            } else if let url = savedFileURL {
                savedConfirmation(url: url)
            }
        }
        .alert("Error", isPresented: showError, presenting: errorMessage) { _ in
            Button("OK") { errorMessage = nil }
        } message: { message in
            Text(message)
        }
        .alert("Use the video's sound as the music?", isPresented: offersMusic) {
            Button("Replace Music") { useOfferedMusic() }
            Button("Keep Current Music", role: .cancel) { offeredMusic = nil }
        } message: {
            Text("This game already has music. The video's sound would take its place.")
        }
        .sheet(item: $conversionRequest) { request in
            ConvertPSXView(
                initialURLs: request.urls,
                onConverted: { url in
                    conversionRequest = nil
                    loadPBP(from: url)
                },
                onCancel: {
                    conversionRequest = nil
                }
            )
        }
    }

    private var showError: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private var offersMusic: Binding<Bool> {
        Binding(get: { offeredMusic != nil }, set: { if !$0 { offeredMusic = nil } })
    }

    // MARK: - Welcome

    private var welcomeView: some View {
        VStack(spacing: 30) {
            VStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 120, height: 120)
                VStack(spacing: 6) {
                    Text("EBOOT Studio")
                        .font(.system(size: 28, weight: .bold))
                    Text("Drop a file here, or pick a workflow.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 6) {
                WorkflowRow(
                    symbol: "paintbrush.pointed.fill",
                    tint: .orange,
                    title: "Edit a PBP or ISO",
                    subtitle: "Swap the icon, backgrounds, and name of an EBOOT.PBP, ISO, or CSO.",
                    action: chooseGame
                )
                .focused($focus, equals: .editWorkflow)
                WorkflowRow(
                    symbol: "opticaldisc.fill",
                    tint: .accentColor,
                    title: "Convert PSX → PSP",
                    subtitle: "Turn a PSX disc rip (BIN/CUE, CCD/IMG/SUB, or ECM) into a fresh EBOOT.PBP.",
                    action: { conversionRequest = ConversionRequest(urls: []) }
                )
                .focused($focus, equals: .convertWorkflow)
            }
            .frame(maxWidth: 440)
        }
        .padding(40)
        // Centred in the window rather than in the space below the title bar.
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The whole window takes drops; a tinted frame shows when one is
        // about to land.
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.tint.opacity(0.06))
                .strokeBorder(.tint, lineWidth: 2.5)
                .padding(EdgeInsets(top: 4, leading: 12, bottom: 12, trailing: 12))
                .opacity(isTargeted ? 1 : 0)
                .animation(.easeInOut(duration: 0.15), value: isTargeted)
                .allowsHitTesting(false)
        }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            loadURLs(from: providers) { open($0) }
            return !providers.isEmpty
        }
        .onAppear(perform: clearInitialFocus)
    }

    // A window hands the keyboard focus to its first control as it appears.
    // Here that would ring the first workflow on launch, or select the whole
    // game name so that one stray key wipes it. Tab still reaches both.
    private func clearInitialFocus() {
        DispatchQueue.main.async { focus = nil }
    }

    // MARK: - Editor

    private var editorView: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    heading
                    VStack(alignment: .leading, spacing: 0) {
                        // A line above each group, none inside one.
                        ForEach(ArtworkSlot.groups.indices, id: \.self) { index in
                            Divider()
                            ForEach(ArtworkSlot.groups[index]) { slot in
                                ArtworkRow(
                                    slot: slot,
                                    data: game?.sections[slot.section] ?? Data(),
                                    caution: caution(for: slot),
                                    onExport: { exportSection(slot) },
                                    onReplace: { url in replaceSection(slot, from: url) },
                                    onRemove: slot.isExtra ? { removeSection(slot) } : nil
                                )
                            }
                        }
                    }
                }
                .frame(maxWidth: 600, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.top, 14)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
            Divider()
            HStack {
                Button("Start Over", action: resetToEmpty)
                Spacer()
                Button("Save As…", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("s", modifiers: [.command])
            }
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
    }

    // The game's name, set in large type like a page title and editable in
    // place, under a line saying which file is open.
    private var heading: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: isISO ? "opticaldisc" : "gamecontroller")
                Text(sourceURL?.lastPathComponent ?? "EBOOT.PBP")
                    .lineLimit(1)
                    .truncationMode(.middle)
                if isEdited {
                    Text("Edited")
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .help(sourceURL?.path ?? "")

            if titleAvailable {
                TextField("Game Title", text: $titleText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 28, weight: .bold))
                    .focused($focus, equals: .title)
                    .onAppear(perform: clearInitialFocus)
                Text("The name shown on the PSP. Click it to rename the game.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            } else {
                Text("Untitled")
                    .font(.system(size: 28, weight: .bold))
                    .foregroundStyle(.secondary)
                Text("This file has no PARAM.SFO, so its name can't be changed.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var isISO: Bool {
        if case .iso = game { return true }
        return false
    }

    private var isEdited: Bool {
        hasArtworkChanges || (titleAvailable && titleText != (game?.title ?? ""))
    }

    // The PSP is reported to play a game's animated icon and music only while
    // the two together stay under about 500 kB.
    private func caution(for slot: ArtworkSlot) -> String? {
        guard slot.isExtra, let sections = game?.sections else { return nil }
        let video = sections["ICON1.PMF"]?.count ?? 0
        let sound = sections["SND0.AT3"]?.count ?? 0
        guard video + sound > 500_000 else { return nil }
        guard video > 0, sound > 0 else { return "Above about 500 kB the PSP may not play this." }
        let total = Int64(video + sound).formatted(.byteCount(style: .file))
        return "The animated icon and the music come to \(total) together. Above about 500 kB the PSP may not play them."
    }

    // MARK: - Overlays

    private func savedConfirmation(url: URL) -> some View {
        overlayCard {
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 56, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.green)

                Text("Saved")
                    .font(.system(size: 22, weight: .bold))

                VStack(spacing: 2) {
                    Text(url.lastPathComponent)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(url.deletingLastPathComponent().path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: 300)

                HStack(spacing: 10) {
                    Button("Continue Editing") {
                        savedFileURL = nil
                    }
                    Button("Done") {
                        savedFileURL = nil
                        resetToEmpty()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
                .controlSize(.large)
                .padding(.top, 6)
            }
            .frame(minWidth: 300)
        }
    }

    private func progressOverlay(title: String, progress: Double, onCancel: @escaping () -> Void) -> some View {
        overlayCard {
            VStack(spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .font(.headline)
                    Spacer()
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }
            .frame(width: 300)
        }
    }

    // A floating card over the dimmed window, which also keeps clicks away
    // from whatever is underneath.
    private func overlayCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            Color.black.opacity(0.25)
                .ignoresSafeArea()
            content()
                .padding(28)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(canvas))
                .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
        }
    }

    // MARK: - Opening

    private func chooseGame() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["pbp", "iso", "cso"].map { UTType(filenameExtension: $0) ?? .data }
        if panel.runModal() == .OK, let url = panel.url {
            open([url])
        }
    }

    // Opens whatever was dropped or chosen. A PBP or a PSP ISO or CSO goes to
    // the editor; anything else is taken for a PS1 disc rip and goes to the
    // converter.
    private func open(_ urls: [URL]) {
        if let pbp = urls.first(where: { $0.pathExtension.lowercased() == "pbp" }) {
            loadPBP(from: pbp)
            return
        }
        for url in urls where ["iso", "cso"].contains(url.pathExtension.lowercased()) {
            let didStart = url.startAccessingSecurityScopedResource()
            defer { if didStart { url.stopAccessingSecurityScopedResource() } }
            do {
                show(.iso(try PSPISOFile(url: url)), from: url)
                return
            } catch PSPISOError.notAnISO, PSPISOError.notAPSPGame {
                // Some other disc: a PS1 rip can be a plain .iso too. A CSO
                // can only be a PSP game.
                if url.pathExtension.lowercased() == "iso" { continue }
                errorMessage = "\(url.lastPathComponent) isn't a PSP game."
                return
            } catch {
                errorMessage = "Could not open \(url.lastPathComponent): \(error.localizedDescription)"
                return
            }
        }
        if let compressed = urls.first(where: { ["zso", "jso", "dax"].contains($0.pathExtension.lowercased()) }) {
            errorMessage = "\(compressed.lastPathComponent) is compressed in a way this app can't read. Convert it to an ISO or a CSO to edit it."
            return
        }
        guard !urls.isEmpty else { return }
        conversionRequest = ConversionRequest(urls: urls)
    }

    // Resolves every dropped item to a file URL, then hands them over together.
    private func loadURLs(from providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        var collected: [URL] = []
        var remaining = providers.count
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                DispatchQueue.main.async {
                    if let url = url { collected.append(url) }
                    remaining -= 1
                    if remaining == 0 { completion(collected) }
                }
            }
        }
    }

    private func show(_ file: GameFile, from url: URL) {
        game = file
        sourceURL = url
        hasArtworkChanges = false
        titleText = file.title ?? ""
        titleAvailable = file.title != nil
    }

    private func resetToEmpty() {
        game = nil
        sourceURL = nil
        hasArtworkChanges = false
        titleText = ""
        titleAvailable = false
        errorMessage = nil
    }

    private func loadPBP(from url: URL) {
        // Kick off cancellable, chunked background read so the UI stays
        // responsive when the file lives on slow removable media.
        let token = CancelToken()
        loadTaskToken = token
        isLoading = true
        loadProgress = 0

        DispatchQueue.global(qos: .userInitiated).async {
            let didStart = url.startAccessingSecurityScopedResource()
            defer { if didStart { url.stopAccessingSecurityScopedResource() } }

            let result: Result<PBPFile, Error>
            do {
                let data = try readInChunks(url: url, cancel: token) { p in
                    DispatchQueue.main.async {
                        if !token.isCancelled { loadProgress = p }
                    }
                }
                if token.isCancelled {
                    DispatchQueue.main.async {
                        if loadTaskToken === token { isLoading = false }
                    }
                    return
                }
                result = .success(try PBPFile(data: data))
            } catch {
                result = .failure(error)
            }

            DispatchQueue.main.async {
                guard loadTaskToken === token else { return }
                isLoading = false
                loadTaskToken = nil
                switch result {
                case .success(let file):
                    show(.pbp(file), from: url)
                case .failure(let error):
                    errorMessage = "Could not open file: \(error.localizedDescription)"
                }
            }
        }
    }

    private func cancelLoad() {
        loadTaskToken?.isCancelled = true
        loadTaskToken = nil
        isLoading = false
    }

    // Reads a file in 4 MB chunks, checking the cancel token between chunks
    // so a slow read can be aborted without corruption.
    private func readInChunks(url: URL, cancel: CancelToken, progress: @escaping (Double) -> Void) throws -> Data {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let total = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        guard total > 0 else {
            throw NSError(domain: "EBOOTStudio", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "File is empty."])
        }
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }

        var data = Data()
        data.reserveCapacity(Int(total))
        let chunkSize = 4 * 1024 * 1024
        var read: UInt64 = 0
        while read < total {
            if cancel.isCancelled { throw CancellationError() }
            let want = min(UInt64(chunkSize), total - read)
            let chunk = fh.readData(ofLength: Int(want))
            if chunk.isEmpty { break }
            data.append(chunk)
            read += UInt64(chunk.count)
            progress(Double(read) / Double(total))
        }
        return data
    }

    // MARK: - Saving

    private func save() {
        guard var game = game else { return }
        if titleAvailable, titleText != game.title {
            do {
                try game.setTitle(titleText)
            } catch {
                errorMessage = "Could not update title: \(error.localizedDescription)"
                return
            }
        }
        let panel = NSSavePanel()
        // No allowedContentTypes: the panel would append a lowercase ".pbp"
        // to the already-uppercase "EBOOT.PBP" name.
        panel.nameFieldStringValue = sourceURL?.lastPathComponent ?? "EBOOT.PBP"
        // Start beside the original, so saving over it is one click away. For
        // a plain ISO that's also the quick way: it's patched where it is.
        panel.directoryURL = sourceURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        write(game, to: url)
    }

    private func write(_ game: GameFile, to url: URL) {
        let token = CancelToken()
        saveTaskToken = token
        isSaving = true
        saveProgress = 0
        // Until the writing below has ended, one way or the other, the app
        // doesn't quit.
        SaveActivity.begin()
        let report: (Double) -> Void = { p in
            DispatchQueue.main.async {
                if !token.isCancelled { saveProgress = p }
            }
        }

        // A PBP is written out whole. A plain ISO saved over itself only has
        // its changed files patched; saved anywhere else, it's copied there
        // first and the copy is patched. A CSO is always written out afresh,
        // and one saved over itself takes the original's place at the end.
        let source = sourceURL
        var pbpData = Data()
        var replacesSource = false
        switch game {
        case .pbp(let pbp): pbpData = pbp.serialize()
        case .iso: replacesSource = source.map { isSameFile($0, url) } ?? false
        }

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                switch game {
                case .pbp:
                    try writeInChunks(data: pbpData, to: url, cancel: token, progress: report)
                case .iso(let iso) where iso.isCompressed:
                    guard let source = source else { throw CocoaError(.fileNoSuchFile) }
                    let didStart = source.startAccessingSecurityScopedResource()
                    defer { if didStart { source.stopAccessingSecurityScopedResource() } }
                    try writeCSO(iso, from: source, to: url, replacingSource: replacesSource, cancel: token, progress: report)
                case .iso(let iso):
                    if !replacesSource {
                        guard let source = source else { throw CocoaError(.fileNoSuchFile) }
                        let didStart = source.startAccessingSecurityScopedResource()
                        defer { if didStart { source.stopAccessingSecurityScopedResource() } }
                        try copyInChunks(from: source, to: url, cancel: token, progress: report)
                    }
                    try iso.write(to: url)
                }
                DispatchQueue.main.async {
                    defer { SaveActivity.end() }
                    guard saveTaskToken === token else {
                        // Cancelled just as it finished.
                        if !replacesSource { try? FileManager.default.removeItem(at: url) }
                        return
                    }
                    self.game = game
                    hasArtworkChanges = false
                    sourceURL = url
                    isSaving = false
                    saveTaskToken = nil
                    saveProgress = 1
                    savedFileURL = url
                }
            } catch {
                // Don't leave half a file behind.
                if !replacesSource { try? FileManager.default.removeItem(at: url) }
                DispatchQueue.main.async {
                    defer { SaveActivity.end() }
                    guard saveTaskToken === token else { return }
                    isSaving = false
                    saveTaskToken = nil
                    errorMessage = "Save failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func cancelSave() {
        saveTaskToken?.isCancelled = true
        saveTaskToken = nil
        isSaving = false
    }

    // Whether two URLs lead to the same file on disk, however they're spelled.
    private func isSameFile(_ first: URL, _ second: URL) -> Bool {
        let first = first.resolvingSymlinksInPath().standardizedFileURL
        let second = second.resolvingSymlinksInPath().standardizedFileURL
        // The same path is the same file, even on a disk that can't vouch
        // for a file's identity.
        if first.path == second.path { return true }
        func identifier(_ url: URL) -> (any NSObjectProtocol)? {
            try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        }
        guard let a = identifier(first), let b = identifier(second) else { return false }
        return a.isEqual(b)
    }

    // Writes `data` to `url` in 4 MB chunks with cancellation checks.
    private func writeInChunks(data: Data, to url: URL, cancel: CancelToken, progress: @escaping (Double) -> Void) throws {
        if !FileManager.default.createFile(atPath: url.path, contents: nil) {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES),
                          userInfo: [NSLocalizedDescriptionKey: "Could not create \(url.lastPathComponent)."])
        }
        let fh = try FileHandle(forWritingTo: url)
        defer { try? fh.close() }

        let chunkSize = 4 * 1024 * 1024
        var offset = 0
        while offset < data.count {
            if cancel.isCancelled { throw CancellationError() }
            let end = min(offset + chunkSize, data.count)
            fh.write(data[offset..<end])
            offset = end
            progress(Double(offset) / Double(data.count))
        }
        try fh.synchronize()
    }

    // Writes an edited CSO. Its blocks can't be changed where they are, so
    // one that's saved over the original is put together in a temporary file
    // on the same disk, and swapped in once it's complete.
    private func writeCSO(
        _ iso: PSPISOFile, from source: URL, to destination: URL, replacingSource: Bool,
        cancel: CancelToken, progress: @escaping (Double) -> Void
    ) throws {
        guard replacingSource else {
            try iso.writeCompressed(from: source, to: destination, progress: progress, isCancelled: { cancel.isCancelled })
            return
        }
        // If the name is a link, it's the file behind it that's replaced.
        let original = destination.resolvingSymlinksInPath()
        let folder = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: original, create: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let draft = folder.appendingPathComponent(original.lastPathComponent)
        try iso.writeCompressed(from: source, to: draft, progress: progress, isCancelled: { cancel.isCancelled })
        if cancel.isCancelled { throw CancellationError() }
        _ = try FileManager.default.replaceItemAt(original, withItemAt: draft)
    }

    // Copies a file: as an instant clone where the file system can make one,
    // otherwise in 4 MB chunks with cancellation checks.
    private func copyInChunks(from source: URL, to destination: URL, cancel: CancelToken, progress: @escaping (Double) -> Void) throws {
        try? FileManager.default.removeItem(at: destination)
        if clonefile(source.path, destination.path, 0) == 0 {
            progress(1)
            return
        }

        let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
        let total = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        if !FileManager.default.createFile(atPath: destination.path, contents: nil) {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES),
                          userInfo: [NSLocalizedDescriptionKey: "Could not create \(destination.lastPathComponent)."])
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        var copied: UInt64 = 0
        var reachedEnd = false
        while !reachedEnd {
            if cancel.isCancelled { throw CancellationError() }
            // Each chunk is released before the next is read.
            try autoreleasepool {
                guard let chunk = try input.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty else {
                    reachedEnd = true
                    return
                }
                try output.write(contentsOf: chunk)
                copied += UInt64(chunk.count)
            }
            if total > 0 { progress(min(1, Double(copied) / Double(total))) }
        }
    }

    // MARK: - Artwork

    private func exportSection(_ slot: ArtworkSlot) {
        guard let data = game?.sections[slot.section], !data.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = slot.section
        // Only for images: given a type the system doesn't know, the panel
        // would add a second, lowercase extension to the name.
        if slot.kind == .image { panel.allowedContentTypes = [.png] }
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                errorMessage = "Could not save \(slot.section): \(error.localizedDescription)"
            }
        }
    }

    private func removeSection(_ slot: ArtworkSlot) {
        guard var updated = game else { return }
        updated.sections[slot.section] = Data()
        game = updated
        hasArtworkChanges = true
    }

    private func replaceSection(_ slot: ArtworkSlot, from url: URL) {
        guard game != nil else { return }

        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }

        // An ordinary video, GIF or sound is turned into the PSP's kind
        // first. Only a file that's already of that kind goes in as it is.
        if slot.kind != .image, !isReadyMade(url, for: slot) {
            convert(url, for: slot)
            return
        }

        do {
            place(try Data(contentsOf: url), in: slot)
        } catch {
            errorMessage = "Could not read replacement file: \(error.localizedDescription)"
        }
    }

    private func place(_ data: Data, in slot: ArtworkSlot) {
        guard var updated = game else { return }
        do {
            try check(data, for: slot, replacing: updated.sections[slot.section] ?? Data())
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        updated.sections[slot.section] = data
        game = updated
        hasArtworkChanges = true
    }

    // Whether the file is already in the format `slot` holds, going by how
    // it begins, so that a long video doesn't have to be read to find out.
    private func isReadyMade(_ url: URL, for slot: ArtworkSlot) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let start = try? handle.read(upToCount: 64 * 1024) else { return false }
        switch slot.kind {
        case .image: return true
        case .video: return start.starts(with: PMFInspector.signature)
        case .sound: return AT3Inspector.info(start) != nil
        }
    }

    // Converts the file at `url` into what `slot` holds, in the background.
    // A video headed for the animated icon brings its sound along as the
    // music.
    private func convert(_ url: URL, for slot: ArtworkSlot) {
        let token = CancelToken()
        convertTaskToken = token
        convertProgress = 0
        isConverting = true

        let didStart = url.startAccessingSecurityScopedResource()
        let report: (Double) -> Void = { value in
            DispatchQueue.main.async {
                if !token.isCancelled { convertProgress = value }
            }
        }
        let makesIcon = slot.kind == .video
        Task.detached(priority: .userInitiated) {
            let isCancelled = { token.isCancelled }
            let result: Result<(icon: Data?, music: Data?), Error>
            do {
                if makesIcon {
                    let icon = try await AnimatedIcon.make(from: url, progress: { report($0 * 0.75) }, isCancelled: isCancelled)
                    // A GIF or a silent video simply has no sound to give.
                    let music = try? await MenuMusic.make(from: url, progress: { report(0.75 + $0 * 0.25) }, isCancelled: isCancelled)
                    result = .success((icon, music))
                } else {
                    result = .success((nil, try await MenuMusic.make(from: url, progress: report, isCancelled: isCancelled)))
                }
            } catch {
                result = .failure(error)
            }

            DispatchQueue.main.async {
                if didStart { url.stopAccessingSecurityScopedResource() }
                guard convertTaskToken === token else { return }
                isConverting = false
                convertTaskToken = nil
                switch result {
                case .success(let made):
                    if let icon = made.icon { place(icon, in: slot) }
                    guard let music = made.music, let musicSlot = ArtworkSlot.named("SND0.AT3") else { return }
                    // Music that's already there isn't replaced unasked.
                    if makesIcon, game?.sections[musicSlot.section]?.isEmpty == false {
                        offeredMusic = music
                    } else {
                        place(music, in: musicSlot)
                    }
                case .failure(let error):
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    // Puts the sound that came with a video in place of the game's music.
    private func useOfferedMusic() {
        guard let music = offeredMusic, let slot = ArtworkSlot.named("SND0.AT3") else { return }
        offeredMusic = nil
        place(music, in: slot)
    }

    private func cancelConversion() {
        convertTaskToken?.isCancelled = true
        convertTaskToken = nil
        isConverting = false
    }

    // Makes sure `data` is the kind of file `slot` holds: a PNG the size of
    // the image it replaces, a 144 × 80 PMF video, or ATRAC3 audio.
    private func check(_ data: Data, for slot: ArtworkSlot, replacing current: Data) throws {
        switch slot.kind {
        case .image:
            guard PNGInspector.isPNG(data) else { throw PBPError.notAPNG }
            if let currentSize = PNGInspector.dimensions(current),
               let newSize = PNGInspector.dimensions(data),
               currentSize != newSize {
                throw PBPError.dimensionMismatch(
                    expectedWidth: currentSize.width,
                    expectedHeight: currentSize.height,
                    gotWidth: newSize.width,
                    gotHeight: newSize.height
                )
            }
        case .video:
            guard let size = PMFInspector.dimensions(data) else { throw PBPError.notAPMF }
            guard size.width == 144, size.height == 80 else {
                throw PBPError.wrongVideoSize(width: size.width, height: size.height)
            }
        case .sound:
            guard AT3Inspector.info(data) != nil else { throw PBPError.notAnAT3 }
        }
    }
}

// MARK: - Artwork rows

// What a game shows and plays in the PSP's menu: three images, a video and
// music. `section` is the name each goes by inside a PBP and inside an ISO's
// PSP_GAME folder.
private struct ArtworkSlot: Identifiable {
    enum Kind {
        case image, video, sound
    }

    let section: String
    let kind: Kind
    let title: String
    // What belongs here, shown while it's empty.
    let format: String
    let detail: String

    var id: String { section }

    // The video and the music are extras, which a game can also have taken out.
    var isExtra: Bool { kind != .image }

    // The types of file that go in: the section's own, by its extension,
    // and for the video and the music anything that can be converted.
    var contentTypes: [UTType] {
        let own = UTType(filenameExtension: (section as NSString).pathExtension.lowercased()) ?? .data
        switch kind {
        case .image: return [own]
        case .video: return [own] + AnimatedIcon.sourceTypes
        case .sound: return [own] + MenuMusic.sourceTypes
        }
    }

    static func named(_ section: String) -> ArtworkSlot? {
        groups.joined().first { $0.section == section }
    }

    // In the order they're shown, grouped: the two that nearly every edit is
    // about, then the ones that move and play, then the rarely used panel.
    static let groups = [
        [
            ArtworkSlot(
                section: "ICON0.PNG",
                kind: .image,
                title: "Game Icon",
                format: "144 × 80 recommended",
                detail: "The icon shown in the PSP's game list. This is the one everyone sees."
            ),
            ArtworkSlot(
                section: "PIC1.PNG",
                kind: .image,
                title: "Background",
                format: "480 × 272 recommended",
                detail: "Full-screen backdrop shown behind the menu while the game is highlighted."
            ),
        ],
        [
            ArtworkSlot(
                section: "ICON1.PMF",
                kind: .video,
                title: "Animated Icon",
                format: "MP4, MOV, GIF or PMF",
                detail: "A short video that takes over from the icon while the game is highlighted. A video or GIF is converted, up to its first 15 seconds, and a video's sound becomes the music."
            ),
            ArtworkSlot(
                section: "SND0.AT3",
                kind: .sound,
                title: "Music",
                format: "WAV, MP3, MP4 or AT3",
                detail: "Music that plays while the game is highlighted. A sound file, or the sound of a video, is converted, up to its first 15 seconds."
            ),
        ],
        [
            ArtworkSlot(
                section: "PIC0.PNG",
                kind: .image,
                title: "Info Panel",
                format: "310 × 180 recommended",
                detail: "Small panel drawn on top of the background when highlighted. Most games leave this empty."
            ),
        ],
    ]
}

private struct ArtworkRow: View {
    let slot: ArtworkSlot
    let data: Data
    // A warning about what's here, if there's one to give.
    let caution: String?
    let onExport: () -> Void
    let onReplace: (URL) -> Void
    // Nil where the game can't do without the file.
    let onRemove: (() -> Void)?

    @State private var isTargeted = false

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            preview

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(slot.title)
                        .font(.headline)
                    Spacer()
                    Text(slot.section)
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                }
                Text(slot.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                if let caution, !data.isEmpty {
                    Text(caution)
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button(data.isEmpty ? "Add…" : "Replace…", action: chooseFile)
                    Button("Export…", action: onExport)
                        .disabled(data.isEmpty)
                    if let onRemove {
                        Button("Remove", action: onRemove)
                            .disabled(data.isEmpty)
                    }
                }
                .padding(.top, 6)
            }
        }
        .padding(.vertical, 18)
    }

    // The image, or a symbol standing for the video or the music, which the
    // Mac can't play. It's also where a replacement file can be dropped.
    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
            if slot.kind == .image, let image = NSImage(data: data) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .padding(5)
            } else if !data.isEmpty {
                Image(systemName: symbol)
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
            } else {
                VStack(spacing: 4) {
                    Image(systemName: symbol)
                        .font(.title2)
                    Text(dropPrompt)
                        .font(.caption)
                }
                .foregroundStyle(.tertiary)
            }
        }
        .frame(width: 176, height: 104)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.08)),
                              lineWidth: isTargeted ? 2 : 1)
        )
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url = url else { return }
                DispatchQueue.main.async {
                    onReplace(url)
                }
            }
            return true
        }
    }

    private var symbol: String {
        switch slot.kind {
        case .image: return "photo"
        case .video: return "film"
        case .sound: return "waveform"
        }
    }

    private var dropPrompt: String {
        switch slot.kind {
        case .image: return "Drop a PNG"
        case .video: return "Drop a video or GIF"
        case .sound: return "Drop a sound or video"
        }
    }

    // What's here, such as "144 × 80 · 5 sec · 102 kB".
    private var summary: String {
        guard !data.isEmpty else { return "Empty · \(slot.format)" }
        var parts: [String] = []
        switch slot.kind {
        case .image:
            if let size = PNGInspector.dimensions(data) { parts.append("\(size.width) × \(size.height)") }
        case .video:
            if let size = PMFInspector.dimensions(data) { parts.append("\(size.width) × \(size.height)") }
            if let seconds = PMFInspector.duration(data) { parts.append(ArtworkRow.length(seconds)) }
        case .sound:
            if let info = AT3Inspector.info(data) {
                parts.append(info.codec)
                if let seconds = info.duration { parts.append(ArtworkRow.length(seconds)) }
            }
        }
        parts.append(Int64(data.count).formatted(.byteCount(style: .file)))
        return parts.joined(separator: " · ")
    }

    private static func length(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated))
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = slot.contentTypes
        if panel.runModal() == .OK, let url = panel.url {
            onReplace(url)
        }
    }
}

// MARK: - Welcome rows

// One of the two things the app does, as a row on the welcome screen.
private struct WorkflowRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(isHovered ? 0.09 : 0.045))
            )
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeInOut(duration: 0.12), value: isHovered)
    }
}

#Preview {
    ContentView()
}
