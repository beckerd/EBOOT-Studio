//
//  ConvertPSXView.swift
//  EBOOT Studio
//

import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct ConvertPSXView: View {
    var initialURLs: [URL] = []
    var onConverted: (URL) -> Void
    var onCancel: () -> Void

    @State private var didApplyInitial = false

    struct DiscRow: Identifiable {
        let id = UUID()
        // For split BINs, use the CUE's FILE order if present.
        var imageURLs: [URL] = []
        var tocURL: URL?          // .cue or .ccd
        var cue: CueSheet?
        var issue: String?
        var useRawAudio = false
        var subURL: URL?          // .sub (optional)
        var configURL: URL?       // .pspconfig (optional)
        var discID = ""

        var attachments: [URL] { [tocURL, subURL, configURL].compactMap { $0 } }

        mutating func orderImages() {
            if let cue {
                do {
                    imageURLs = try cue.orderedImages(imageURLs)
                    issue = nil
                } catch {
                    issue = error.localizedDescription
                }
            } else {
                imageURLs.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            }
        }
    }

    @State private var discs: [DiscRow] = [DiscRow()]
    @State private var title: String = ""
    @State private var useOriginalBootScreen = false
    @State private var useBuiltInProfiles = true
    @State private var conversionToken: CancelToken?
    @State private var isCancelling = false
    private var isConverting: Bool { conversionToken != nil }
    @State private var progress: Double = 0
    @State private var statusMessage: String = ""
    @State private var errorMessage: String?
    // The disc row a drag is hovering over, if any.
    @State private var targetedDisc: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Convert PSX → PSP")
                .font(.system(size: 22, weight: .bold))

            VStack(alignment: .leading, spacing: 6) {
                fieldLabel("Title")
                TextField("Game title", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .disabled(isConverting)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    fieldLabel("Discs")
                    Spacer()
                    Button {
                        if discs.count < 5 { discs.append(DiscRow()) }
                    } label: {
                        Label("Add Disc", systemImage: "plus")
                    }
                    .controlSize(.small)
                    .disabled(discs.count >= 5)
                }

                ViewThatFits(in: .vertical) {
                    discList
                    ScrollView { discList }
                }
                .frame(maxHeight: 350)
                Toggle("Apply matching POPS profiles automatically", isOn: $useBuiltInProfiles)
                    .controlSize(.small)
                Text("Profiles adjust playback for specific discs. Add a .pspconfig file to override the built-in settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(isConverting)

            VStack(alignment: .leading, spacing: 6) {
                fieldLabel("Opening Screen")
                Picker("Opening Screen", selection: $useOriginalBootScreen) {
                    Text("POPS default").tag(false)
                    Text("Original").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(isConverting)
                Text("Keep the POPS splash shown at launch, or replace it with the classic boot screen.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if isConverting {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: progress)
                    Text(isCancelling ? "Cancelling…" : statusMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let msg = errorMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isCancelling)
                Spacer()
                Button("Convert…", action: startConversion)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canConvert)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 560)
        .interactiveDismissDisabled(isConverting)
        .onAppear {
            guard !didApplyInitial else { return }
            didApplyInitial = true
            for url in initialURLs {
                accept(url, into: 0)
            }
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
    }

    private var canConvert: Bool {
        !isConverting
            && !title.isEmpty
            && discs.allSatisfy { !$0.imageURLs.isEmpty && $0.issue == nil }
    }

    private var discList: some View {
        VStack(spacing: 8) {
            ForEach(discs.indices, id: \.self) { i in
                discRow(index: i)
            }
        }
    }

    private func discRow(index i: Int) -> some View {
        let disc = discs[i]
        let allExist = !disc.imageURLs.isEmpty && disc.imageURLs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
        let binStatus: PillStatus
        if disc.imageURLs.isEmpty { binStatus = .requiredMissing }
        else if !allExist { binStatus = .notFound }
        else { binStatus = .provided }

        return HStack(alignment: .top, spacing: 10) {
            Text("\(i + 1)")
                .font(.caption.monospacedDigit())
                .frame(width: 18, height: 24, alignment: .center)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 4) {
                imageFilesPill(disc: disc, status: binStatus)
                filePill(
                    label: tocLabel(disc.tocURL),
                    url: disc.tocURL,
                    status: disc.tocURL != nil ? .provided : .optionalMissing
                )
                removableFilePill(label: "SUB", name: "SUB file", url: disc.subURL, disc: i) {
                    discs[i].subURL = nil
                }
                if let config = disc.configURL {
                    removableFilePill(label: "CFG", name: "POPS profile", url: config, disc: i) {
                        discs[i].configURL = nil
                    }
                }
                if let issue = disc.issue {
                    Text(issue)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if let cue = disc.cue, cue.hasAudio {
                    if cue.canEncodeAudio {
                        Toggle("Include ATRAC3 for CD audio", isOn: Binding(
                            get: { !discs[i].useRawAudio },
                            set: { discs[i].useRawAudio = !$0 }
                        ))
                        .controlSize(.small)
                    }
                    Text(cue.canEncodeAudio && !disc.useRawAudio
                         ? "CD audio playback depends on the game and PSP firmware."
                         : "Only raw CD audio will be included. Some games may play without music.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if disc.imageURLs.count > 1 && disc.tocURL == nil {
                    Text("Without a CUE, these files become one track in filename order. Add a CUE to preserve track positions and CD audio.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if disc.imageURLs.isEmpty && disc.tocURL == nil && disc.subURL == nil {
                    Text("Drop the disc data (.bin/.img/.iso/.ecm) and optionally .cue/.ccd/.sub.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .padding(.horizontal, 10)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.045)))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(.tint, lineWidth: 2)
                    .opacity(targetedDisc == i ? 1 : 0)
            )
            .onDrop(of: [.fileURL], isTargeted: Binding(
                get: { targetedDisc == i },
                set: { targeted in
                    if targeted { targetedDisc = i } else if targetedDisc == i { targetedDisc = nil }
                }
            )) { providers in
                handleDrop(providers, into: i)
            }

            VStack(spacing: 4) {
                TextField("Auto ID", text: Binding(
                    get: { discs[i].discID },
                    set: { discs[i].discID = $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .frame(width: 110)
                .help("Leave blank to detect the disc ID during conversion, or enter it manually.")
                .accessibilityLabel("Disc ID for disc \(i + 1)")

                HStack(spacing: 4) {
                    Button("Choose…") { pickImage(for: i) }
                        .controlSize(.small)
                    Button {
                        discs[i] = DiscRow()
                        errorMessage = nil
                    } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Clear this disc")
                    .disabled(disc.imageURLs.isEmpty && disc.attachments.isEmpty && disc.discID.isEmpty)
                    Button {
                        if discs.count > 1 { discs.remove(at: i) }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Remove this disc row")
                    .disabled(discs.count <= 1)
                }
            }
        }
    }

    enum PillStatus {
        case provided            // green — user dropped/picked directly
        case notFound            // red — path was set but file doesn't exist
        case requiredMissing     // orange dashed — user still needs to add it
        case optionalMissing     // gray dashed — not needed but slot exists
    }

    private func imageFilesPill(disc: DiscRow, status: PillStatus) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: pillIcon(status))
                .foregroundStyle(pillColor(status))
                .frame(width: 14)
            Text("IMG")
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 26, alignment: .leading)
            if disc.imageURLs.isEmpty {
                Text("missing")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .italic()
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(disc.imageURLs.prefix(2), id: \.self) { url in
                        Text(url.lastPathComponent)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if let cue = disc.cue, cue.tracks.count > 1 {
                        Text("\(disc.imageURLs.count) of \(cue.files.count) files selected · \(cue.tracks.count) tracks in CUE")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else if disc.imageURLs.count > 1 {
                        Text("\(disc.imageURLs.count) files in filename order")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .help(disc.imageURLs.map(\.lastPathComponent).joined(separator: "\n"))
            }
        }
    }

    private func filePill(label: String, url: URL?, status: PillStatus) -> some View {
        HStack(spacing: 6) {
            Image(systemName: pillIcon(status))
                .foregroundStyle(pillColor(status))
                .frame(width: 14)
            Text(label)
                .font(.caption2.monospaced().weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 26, alignment: .leading)
            if let url = url {
                Text(url.lastPathComponent)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let suffix = pillSuffix(status) {
                    Text(suffix)
                        .font(.caption2)
                        .foregroundStyle(pillColor(status))
                }
            } else {
                Text(status == .optionalMissing ? "not provided (optional)" : "missing")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .italic()
            }
        }
    }

    private func removableFilePill(label: String, name: String, url: URL?, disc: Int,
                                   remove: @escaping () -> Void) -> some View {
        HStack {
            filePill(label: label, url: url, status: url == nil ? .optionalMissing : .provided)
            if url != nil {
                Button {
                    remove()
                    errorMessage = nil
                } label: {
                    Image(systemName: "xmark.circle")
                }
                .buttonStyle(.borderless)
                .help("Remove the \(name)")
                .accessibilityLabel("Remove the \(name) for disc \(disc + 1)")
            }
        }
    }

    private func pillIcon(_ s: PillStatus) -> String {
        switch s {
        case .provided: return "checkmark.circle.fill"
        case .notFound: return "exclamationmark.triangle.fill"
        case .requiredMissing: return "circle.dashed"
        case .optionalMissing: return "circle.dashed"
        }
    }

    private func pillColor(_ s: PillStatus) -> Color {
        switch s {
        case .provided: return .green
        case .notFound: return .red
        case .requiredMissing: return .orange
        case .optionalMissing: return Color.secondary.opacity(0.6)
        }
    }

    private func pillSuffix(_ s: PillStatus) -> String? {
        s == .notFound ? "(not found)" : nil
    }

    private func tocLabel(_ url: URL?) -> String {
        guard let ext = url?.pathExtension.lowercased() else { return "TOC" }
        return ext == "ccd" ? "CCD" : "CUE"
    }

    // MARK: - File handling

    private func pickImage(for index: Int) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [
            UTType(filenameExtension: "bin") ?? .data,
            UTType(filenameExtension: "img") ?? .data,
            UTType(filenameExtension: "iso") ?? .data,
            UTType(filenameExtension: "ecm") ?? .data,
            UTType(filenameExtension: "cue") ?? .data,
            UTType(filenameExtension: "ccd") ?? .data,
            UTType(filenameExtension: "sub") ?? .data,
            UTType(filenameExtension: "pspconfig") ?? .data,
        ]
        if panel.runModal() == .OK {
            for url in panel.urls { accept(url, into: index) }
        }
    }

    private func handleDrop(_ providers: [NSItemProvider], into index: Int) -> Bool {
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url = url else { return }
                DispatchQueue.main.async { accept(url, into: index) }
            }
        }
        return !providers.isEmpty
    }

    private func accept(_ url: URL, into index: Int) {
        guard !isConverting, index < discs.count else { return }
        let ext = url.pathExtension.lowercased()

        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }

        switch ext {
        case "cue", "ccd":
            discs[index].tocURL = url
            discs[index].cue = nil
            discs[index].useRawAudio = false
            discs[index].issue = nil
            errorMessage = nil
            do {
                if ext == "cue" {
                    discs[index].cue = try CueParser.parse(url: url)
                } else {
                    _ = try CCDParser.parseTOC(url: url)
                }
            } catch {
                discs[index].issue = error.localizedDescription
            }
        case "bin", "iso", "img", "ecm", "cso":
            // A CSO is always a PSP game, and an .iso can be one.
            if ext == "cso" || (ext == "iso" && (try? PSPISOFile(url: url)) != nil) {
                errorMessage = "\(url.lastPathComponent) is a PSP game, not a PSX disc. Open it from the main window to edit its artwork."
                return
            }
            if !discs[index].imageURLs.contains(url) {
                discs[index].imageURLs.append(url)
            }
        case "sub":
            discs[index].subURL = url
            errorMessage = nil
        case "pspconfig":
            discs[index].configURL = url
            errorMessage = nil
            return
        default:
            errorMessage = "Choose a .bin, .img, .iso, .ecm, .cue, .ccd, .sub, or .pspconfig file."
            return
        }
        discs[index].orderImages()
        if title.isEmpty {
            var stem = url.deletingPathExtension().lastPathComponent
            // Strip trailing "(Track N)" so multi-BIN drops get a clean title.
            if let range = stem.range(of: #"\s*\(Track\s*\d+\)\s*$"#, options: .regularExpression) {
                stem.removeSubrange(range)
            }
            title = stem
        }
    }

    // MARK: - Conversion

    private func cancel() {
        guard let token = conversionToken else {
            onCancel()
            return
        }
        // Keep the sheet up until the worker has abandoned the draft or
        // confirmed that the final replacement already went through.
        isCancelling = true
        token.isCancelled = true
    }

    private func startConversion() {
        guard canConvert else { return }
        errorMessage = nil

        let bootLogoPNG: Data?
        if useOriginalBootScreen {
            guard let url = Bundle.main.url(forResource: "ps1_boot", withExtension: "png"),
                  let data = try? Data(contentsOf: url) else {
                errorMessage = "The bundled boot screen image is missing."
                return
            }
            bootLogoPNG = data
        } else {
            bootLogoPNG = nil
        }

        let panel = NSSavePanel()
        // No allowedContentTypes: the panel would append a lowercase ".pbp"
        // to the already-uppercase "EBOOT.PBP" name.
        panel.nameFieldStringValue = "EBOOT.PBP"
        panel.message = "Choose where to save the EBOOT.PBP"
        guard panel.runModal() == .OK, let outURL = panel.url else { return }

        let rows = discs
        let gameTitle = title
        let matchProfiles = useBuiltInProfiles
        let attachments = rows.flatMap(\.attachments)
        let scopedURLs = rows.flatMap(\.imageURLs) + attachments
        let started = scopedURLs.map { $0.startAccessingSecurityScopedResource() }

        let token = CancelToken()
        conversionToken = token
        progress = 0
        statusMessage = "Starting…"
        SaveActivity.begin()

        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result<Void, Error> {
                defer {
                    for (u, s) in zip(scopedURLs, started) where s {
                        u.stopAccessingSecurityScopedResource()
                    }
                }
                if attachments.contains(where: { SafeOutput.isSameFile($0, outURL) }) {
                    throw PSXConversionError.overwritesInput
                }
                let entries = try rows.map { row in
                    if token.isCancelled { throw CancellationError() }
                    var toc: Data?
                    var cue: CueSheet?
                    if let url = row.tocURL {
                        if url.pathExtension.lowercased() == "ccd" {
                            toc = try CCDParser.parseTOC(url: url)
                        } else {
                            cue = try CueParser.parse(url: url)
                        }
                    }
                    return PSXConversionOptions.Disc(imageURLs: row.imageURLs,
                                                     discID: row.discID.trimmingCharacters(in: .whitespacesAndNewlines),
                                                     toc: toc, subURL: row.subURL, configURL: row.configURL,
                                                     cue: cue, useRawAudio: row.useRawAudio)
                }
                let options = PSXConversionOptions(discs: entries, outputURL: outURL, gameTitle: gameTitle,
                                                   icon0PNG: nil, pic0PNG: nil, pic1PNG: nil, bootLogoPNG: bootLogoPNG,
                                                   automaticProfiles: matchProfiles ? .bundled : nil)
                try PSXConverter.convert(options: options, isCancelled: { token.isCancelled }) { p, msg in
                    DispatchQueue.main.async {
                        guard conversionToken === token, !token.isCancelled else { return }
                        progress = p
                        statusMessage = msg
                    }
                }
            }
            DispatchQueue.main.async {
                defer { SaveActivity.end() }
                guard conversionToken === token else { return }
                conversionToken = nil
                isCancelling = false
                switch result {
                case .success:
                    onConverted(outURL)
                case .failure(is CancellationError):
                    onCancel()
                case .failure(let error):
                    errorMessage = "Conversion failed: \(error.localizedDescription)"
                }
            }
        }
    }
}
