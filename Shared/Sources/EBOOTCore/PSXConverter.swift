//
//  PSXConverter.swift
//  EBOOT Studio
//
//  PSX BIN/CUE -> PSP EBOOT.PBP converter.
//  Ported from pop-fe/popstation.py (Ronnie Sahlberg, LGPLv2.1). Supports
//  multi-disc EBOOTs (up to 5 discs) and Q position overrides.
//  Supports BIN/CUE CD audio and PSP ATRAC3 track tables.
//

import Foundation
#if !EBOOT_PORTABLE
import Compression
import CryptoKit
#endif

struct PSXConversionOptions {
    struct Disc {
        // Explicitly selected files. Preserve the supplied order without a CUE.
        var imageURLs: [URL]
        var discID: String     // Empty requests detection after ECM decoding.
        // Optional pre-built TOC (e.g. from a .ccd). If nil, a fake single-track
        // TOC is generated from the image size.
        var toc: Data? = nil
        var sheetURL: URL? = nil
        var subURL: URL? = nil
        var configURL: URL? = nil
        var cue: CueSheet? = nil
        var useRawAudio = false

        // The .cue or .ccd that says how the disc's files fit together.
        mutating func readSheet(at url: URL) throws {
            sheetURL = url
            if url.pathExtension.lowercased() == "ccd" {
                toc = try CCDParser.parseTOC(url: url)
            } else {
                cue = try CueParser.parse(url: url)
            }
        }
    }

    var discs: [Disc]          // 1..5 discs; first disc's ID is the game ID
    var outputURL: URL         // where to write EBOOT.PBP
    var gameTitle: String
    var icon0PNG: Data?        // 144x80 recommended
    var pic0PNG: Data?         // 310x180 recommended
    var pic1PNG: Data?         // 480x272 recommended
    // Optional replacement for the POPS boot splash shown at launch.
    // Must fit within the stock logo slot; it is zero-padded to that size.
    var bootLogoPNG: Data? = nil
    var automaticProfiles: POPSProfiles? = .bundled
}

enum PSXConverter {
    static let blockSize = 0x9300 // 16 sectors * 2352 bytes
    static let psarAlign = 0x10000
    static let psisoAlign = 0x8000
    static let psarLeadInReserved = 0x100000
    private static let audioFrameSize = 2 * AT3Encoder.cdAudioUnitSize

    // Progress: 0.0 ... 1.0
    static func convert(
        options: PSXConversionOptions,
        isCancelled: () -> Bool = { false },
        progress: @escaping (Double, String) -> Void
    ) throws {
        progress(0.0, "Preparing…")
        guard !options.discs.isEmpty else { throw PSXConversionError.noDiscs }
        guard options.discs.count <= 5 else { throw PSXConversionError.tooManyDiscs }

        if isCancelled() { throw CancellationError() }
        for disc in options.discs {
            let sources = disc.imageURLs + [disc.sheetURL, disc.subURL, disc.configURL].compactMap { $0 }
            if sources.contains(where: { SafeOutput.isSameFile($0, options.outputURL) }) {
                throw PSXConversionError.overwritesInput
            }
        }

        // Disc headers are patched after writing the disc data. Publish only
        // once the last seek, write, sync and close have all succeeded.
        try SafeOutput.write(to: options.outputURL, isCancelled: isCancelled) { draft in
            guard FileManager.default.createFile(atPath: draft.path, contents: nil) else {
                throw PSXConversionError.cannotWriteOutput
            }
            let out = try FileHandle(forWritingTo: draft)
            do {
                try writePBP(options: options, to: out, draft: draft, isCancelled: isCancelled, progress: progress)
                try out.synchronize()
                try out.close()
            } catch {
                try? out.close()
                throw error
            }
        }
        progress(1.0, "Done")
    }

    private static func writePBP(
        options: PSXConversionOptions,
        to out: FileHandle,
        draft: URL,
        isCancelled: () -> Bool,
        progress: @escaping (Double, String) -> Void
    ) throws {
        // Match the selected URLs before giving decoded ECM images temporary names.
        var effectiveDiscs = options.discs
        for (index, disc) in options.discs.enumerated() {
            if let cue = disc.cue {
                effectiveDiscs[index].imageURLs = try cue.orderedImages(disc.imageURLs)
            }
        }
        // Each disc has a fixed 1 MiB header, at least one compressed block,
        // and 16-byte trailing alignment. All subsequent discs start at 32 KiB.
        let count = effectiveDiscs.count
        let templates = try PopstationBlobs()
        let minimumPSAR = count * (psisoAlign + psarLeadInReserved) + 16 + templates.bootBytes
        try SafeOutput.requireSpace(bytes: UInt64(psarAlign + minimumPSAR), at: draft)

        // 0) Any .ecm inputs need to be decompressed to a temp file first.
        var tempFilesToDelete: [URL] = []
        defer {
            for url in tempFilesToDelete { try? FileManager.default.removeItem(at: url) }
        }
        // ECM decompression gets 40% of the overall progress bar (0.00 → 0.40)
        // divided evenly across ECM files (across all discs).
        var ecmToDecode: [(discIndex: Int, urlIndex: Int)] = []
        for (di, d) in effectiveDiscs.enumerated() {
            for (ui, u) in d.imageURLs.enumerated() where u.pathExtension.lowercased() == "ecm" {
                ecmToDecode.append((di, ui))
            }
        }
        let ecmShare = ecmToDecode.isEmpty ? 0.0 : 0.40 / Double(ecmToDecode.count)
        for (order, ref) in ecmToDecode.enumerated() {
            if isCancelled() { throw CancellationError() }
            let src = effectiveDiscs[ref.discIndex].imageURLs[ref.urlIndex]
            let baseProgress = Double(order) * ecmShare
            let discLabel = options.discs.count == 1 ? "Decompressing ECM" : "Decompressing ECM (disc \(ref.discIndex + 1))"
            progress(baseProgress, "\(discLabel) 0%")
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("psxswap-\(UUID().uuidString).bin")
            tempFilesToDelete.append(tmp)
            try ECMDecoder.decode(inputURL: src, outputURL: tmp, isCancelled: isCancelled) { p in
                let pct = Int((p * 100).rounded())
                progress(baseProgress + p * ecmShare, "\(discLabel) \(pct)%")
            }
            effectiveDiscs[ref.discIndex].imageURLs[ref.urlIndex] = tmp
        }

        // A custom export ID changes metadata. Match the actual disc first
        // so an override never selects a different executable’s settings.
        var profiles = [Data?]()
        for (index, disc) in effectiveDiscs.enumerated() {
            if isCancelled() { throw CancellationError() }
            guard let first = disc.imageURLs.first else { throw PSXConversionError.emptyImage }
            let requested = disc.discID.trimmingCharacters(in: .whitespacesAndNewlines)
            let detected = PSXDiscID.detect(in: first)
            effectiveDiscs[index].discID = requested.isEmpty ? (detected ?? "SLUS00000") : requested
            if let url = disc.configURL {
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                guard let profile = try input.read(upToCount: 273), [140, 272].contains(profile.count) else {
                    throw PSXConversionError.invalidProfile(disc: index + 1)
                }
                profiles.append(profile)
            } else {
                profiles.append(try options.automaticProfiles?.profile(for: detected ?? requested))
            }
        }

        // 1) Build PARAM.SFO using the first disc's ID as the game ID.
        let sfo = buildSFO(title: options.gameTitle, discID: effectiveDiscs[0].discID)

        // 2) Compute PBP header offsets.
        var curOffset: UInt32 = 0x28
        var offsets = [UInt32](repeating: 0, count: 8)
        offsets[0] = curOffset                            // PARAM.SFO
        curOffset += UInt32(sfo.count)
        offsets[1] = curOffset                            // ICON0.PNG
        curOffset += UInt32(options.icon0PNG?.count ?? 0)
        offsets[2] = curOffset                            // ICON1.PMF (empty)
        // ICON1 empty
        offsets[3] = curOffset                            // PIC0.PNG
        curOffset += UInt32(options.pic0PNG?.count ?? 0)
        offsets[4] = curOffset                            // PIC1.PNG
        curOffset += UInt32(options.pic1PNG?.count ?? 0)
        offsets[5] = curOffset                            // SND0.AT3 (empty)
        offsets[6] = curOffset                            // DATA.PSP

        // pop-fe reserves 30632 bytes for DATA.PSP even though the embedded
        // stub is smaller; the tail is left as implicit zero-fill.
        let reservedDataPSP: UInt32 = 30632
        var psarStart = curOffset + reservedDataPSP
        if psarStart % UInt32(psarAlign) != 0 {
            psarStart += UInt32(psarAlign) - (psarStart % UInt32(psarAlign))
        }
        offsets[7] = psarStart                            // DATA.PSAR
        try SafeOutput.requireSpace(bytes: UInt64(psarStart) + UInt64(minimumPSAR), at: draft)

        // 3) Write PBP header.
        var header = Data(count: 0x28)
        header.replaceSubrange(0..<4, with: [0x00, 0x50, 0x42, 0x50]) // "\0PBP"
        writeUInt32LE(&header, at: 4, 0x10000)
        for i in 0..<8 {
            writeUInt32LE(&header, at: 8 + i * 4, offsets[i])
        }
        try out.write(contentsOf: header)

        progress(ecmToDecode.isEmpty ? 0.02 : 0.40, "Writing header…")

        // 4) Write PARAM.SFO + images (or nothing) in the exact declared order.
        try out.write(contentsOf: sfo)
        if let d = options.icon0PNG { try out.write(contentsOf: d) }
        // icon1 empty
        if let d = options.pic0PNG { try out.write(contentsOf: d) }
        if let d = options.pic1PNG { try out.write(contentsOf: d) }
        // snd0 empty

        // 5) DATA.PSP body. Extend with zero fill to the reserved size.
        try out.write(contentsOf: templates.dataPSPBody)
        let bodyLen = UInt32(templates.dataPSPBody.count)
        let pspEnd = offsets[6] + reservedDataPSP
        if bodyLen < reservedDataPSP {
            try out.write(contentsOf: Data(count: Int(reservedDataPSP - bodyLen)))
        }
        // Pad to PSAR alignment.
        if pspEnd < psarStart {
            try out.write(contentsOf: Data(count: Int(psarStart - pspEnd)))
        }

        // 6) PSTITLE placeholder at PSAR start. Re-written at the end with the
        // final STARTDAT offset and game metadata.
        var psTitle = templates.psTitleData
        try out.write(contentsOf: psTitle)

        // Compression phase spans from (after ECM) to 95% of the bar.
        let compressionStart = ecmToDecode.isEmpty ? 0.05 : 0.40
        let compressionTotal = 0.95 - compressionStart
        progress(compressionStart, "Compressing disc image 0%")

        // 7) For each disc: align to 0x8000, record offset in PSTITLE, encode PSISO.
        let discCount = effectiveDiscs.count
        for (discIndex, disc) in effectiveDiscs.enumerated() {
            if isCancelled() { throw CancellationError() }
            try alignFile(out, to: psisoAlign)
            let psisoOffset = try out.offset()
            guard psisoOffset <= UInt32.max else { throw PSXConversionError.outputTooLarge }
            writeUInt32LE(&psTitle, at: 0x200 + discIndex * 4, UInt32(psisoOffset - UInt64(psarStart)))

            let discShare = compressionTotal / Double(discCount)
            let baseFraction = compressionStart + discShare * Double(discIndex)
            let label = discCount == 1 ? "Compressing disc image" : "Compressing disc \(discIndex + 1) of \(discCount)"
            try encodePSISO(
                disc: disc,
                templates: templates,
                profile: profiles[discIndex],
                title: options.gameTitle,
                out: out,
                draft: draft,
                remainingDiscs: discCount - discIndex - 1,
                psisoOffset: psisoOffset,
                discNumber: discIndex + 1,
                isCancelled: isCancelled,
                progress: { p, msg in
                    let pct = Int((p * 100).rounded())
                    let statusBase = msg.isEmpty ? label : msg
                    progress(baseFraction + p * discShare, "\(statusBase) \(pct)%")
                }
            )
            try alignFile(out, to: 16)
        }

        // 8) Align, then write STARTDAT.
        try alignFile(out, to: 16)
        if isCancelled() { throw CancellationError() }
        let startDatOffset = try out.offset()
        guard startDatOffset + UInt64(templates.bootBytes) <= UInt32.max else { throw PSXConversionError.outputTooLarge }

        // Patch PSTITLE with final values.
        psTitle.replaceSubrange(0..<16, with: "PSTITLEIMG000000".data(using: .ascii)!)
        writeUInt32LE(&psTitle, at: 0x10, UInt32(startDatOffset - UInt64(psarStart)))
        writeUInt32LE(&psTitle, at: 0x284, UInt32(startDatOffset - UInt64(psarStart) + 0x2d31))
        // Disc ID at 0x264 as "_SLUS_00000" (11 ASCII bytes, no dot).
        let gid = normalizedDiscID(effectiveDiscs[0].discID)
        let idBytes = psisoDiscIDBytes(gid)
        for (i, b) in idBytes.enumerated() where 0x264 + i < psTitle.count {
            psTitle[0x264 + i] = b
        }
        // Title at 0x30c.
        let titleBytes = Array(options.gameTitle.utf8.prefix(128))
        for (i, b) in titleBytes.enumerated() where 0x30c + i < psTitle.count {
            psTitle[0x30c + i] = b
        }

        try out.seek(toOffset: UInt64(psarStart))
        try out.write(contentsOf: psTitle)

        try out.seek(toOffset: startDatOffset)
        // A custom boot screen is zero-padded into the stock logo slot so the
        // STARTDAT layout (and every offset derived from it) stays unchanged.
        var logo = templates.logoBuffer
        if let png = options.bootLogoPNG {
            guard png.count <= logo.count else { throw PSXConversionError.bootScreenTooLarge }
            logo = png + Data(count: logo.count - png.count)
        }
        // STARTDAT header: patch offset 20 with logo length.
        var startDat = templates.startDatHeader
        writeUInt32LE(&startDat, at: 20, UInt32(logo.count))
        try out.write(contentsOf: startDat)
        try out.write(contentsOf: logo)
        try out.write(contentsOf: templates.startDatFooter)
        guard try out.offset() <= UInt32.max else { throw PSXConversionError.outputTooLarge }
        progress(0.98, "Finishing…")
    }

    // MARK: - PSISO encoding

    private static func encodePSISO(
        disc: PSXConversionOptions.Disc,
        templates: PopstationBlobs,
        profile: Data?,
        title: String,
        out: FileHandle,
        draft: URL,
        remainingDiscs: Int,
        psisoOffset: UInt64,
        discNumber: Int,
        isCancelled: () -> Bool,
        progress: (Double, String) -> Void
    ) throws {
        guard !disc.imageURLs.isEmpty else { throw PSXConversionError.emptyImage }
        var inputs: [FileHandle] = []
        var sizes: [Int] = []
        defer { for fh in inputs { try? fh.close() } }
        var fileSize: UInt64 = 0
        for u in disc.imageURLs {
            let input = try FileHandle(forReadingFrom: u)
            inputs.append(input)
            let size = try input.seekToEnd()
            try input.seek(toOffset: 0)
            guard size > 0 else { throw PSXConversionError.emptyImage }
            fileSize += size
            guard fileSize <= UInt32.max else { throw PSXConversionError.discTooLarge }
            sizes.append(Int(size))
        }

        let layout = try disc.cue.map { try CueLayout(sheet: $0, sizes: sizes) }
        if let layout { fileSize = UInt64(layout.byteCount) }
        let encodeAudio = disc.cue?.canEncodeAudio == true && !disc.useRawAudio
        let audioTracks = encodeAudio ? layout?.audio ?? [] : []
        let audioLayouts = try audioTracks.map { try AT3Encoder.Layout(pairs: $0.bytes.count / 4, loops: false) }
        let frameCount = audioLayouts.reduce(0) { $0 + $1.frameCount }
        let reserved = UInt64(remainingDiscs * (psarLeadInReserved + 16) + templates.bootBytes + frameCount * audioFrameSize)
        let minimum = UInt64(psarLeadInReserved + 16) + reserved
        guard psisoOffset + minimum <= UInt32.max else { throw PSXConversionError.outputTooLarge }
        try SafeOutput.requireSpace(bytes: minimum, at: draft)

        // Round isosize up to blockSize.
        var isoSize = fileSize
        if isoSize % UInt64(blockSize) != 0 {
            isoSize += UInt64(blockSize) - (isoSize % UInt64(blockSize))
        }

        guard isoSize + UInt64(psarLeadInReserved) <= UInt32.max else {
            throw PSXConversionError.discTooLarge
        }

        // Block #1: PSISOIMG0000 header. Length filled in later.
        var block1 = Data(count: 1024)
        block1.replaceSubrange(0..<12, with: "PSISOIMG0000".data(using: .ascii)!)
        writeUInt32LE(&block1, at: 12, UInt32(isoSize + UInt64(psarLeadInReserved)))
        try out.write(contentsOf: block1)

        // Block #2: disc ID as "_SLUS_00000" (11 ASCII bytes, no dot).
        var block2 = Data(count: 1024)
        let gid = normalizedDiscID(disc.discID)
        let idBytes = psisoDiscIDBytes(gid)
        block2.replaceSubrange(0..<idBytes.count, with: idBytes)
        // A POPS profile belongs to this disc, starting at PSISO + 0x420.
        if let profile {
            block2.replaceSubrange(0x20..<(0x20 + profile.count), with: profile)
        }
        try out.write(contentsOf: block2)

        // Block #3: TOC. Use a provided TOC (from CCD/etc) if available,
        // otherwise fall back to a fake single-track TOC.
        var block3 = Data(count: 1024)
        let toc = layout?.toc ?? disc.toc ?? basicTOC(templates.basicTOC, isoSize: fileSize.isMultiple(of: 2352) ? fileSize : isoSize)
        guard toc.count <= block3.count - 4 else { throw PSXConversionError.tocTooLarge }
        block3.replaceSubrange(0..<toc.count, with: toc)
        writeUInt32LE(&block3, at: 0x3fc, UInt32(psarLeadInReserved))
        try out.write(contentsOf: block3)

        // Block #4: 98 possible audio tracks, patched after encoding.
        let audioTableOffset = try out.offset()
        try out.write(contentsOf: Data(count: 1568))

        // Block #5: P2 block (game title + magic word).
        let p2Offset = try out.offset()
        var block5 = Data(count: 480)
        block5[8] = 0xff
        block5[9] = 0x07
        // Keep the title in its 128-byte field. A long title must never
        // populate the optional subchannel pointer farther into this block.
        let titleBytes = title.utf8.prefix(128)
        block5.replaceSubrange(12..<(12 + titleBytes.count), with: titleBytes)
        try out.write(contentsOf: block5)

        // Blocks 6..16 padding.
        try out.write(contentsOf: Data(count: 11264))

        // Reserve index table area (32 bytes per compressed block).
        let indexOffset = try out.offset()
        let blockCount = Int(isoSize / UInt64(blockSize))
        let discStart = psisoOffset + UInt64(psarLeadInReserved)
        let subFileOffset = indexOffset + UInt64(blockCount * 32)
        guard subFileOffset <= discStart else { throw PSXConversionError.discTooLarge }
        try out.write(contentsOf: Data(count: blockCount * 32))

        // Only the compact position overrides belong here. An ordinary disc
        // needs no table, so leave the offset and record count zero.
        let sub = try disc.subURL.map {
            try SubchannelReader.table(from: $0, imageBytes: Int(fileSize), toc: toc,
                                       disc: discNumber, isCancelled: isCancelled)
        }
        if let sub, !sub.isEmpty {
            let available = Int(discStart - subFileOffset)
            guard sub.count <= available else {
                throw PSXConversionError.subchannelTooLarge(disc: discNumber, bytes: sub.count, available: available)
            }
            var header = Data(count: 8)
            writeUInt32LE(&header, at: 0, UInt32(subFileOffset - psisoOffset))
            writeUInt32LE(&header, at: 4, UInt32(sub.count / 12))
            try out.seek(toOffset: psisoOffset + 0x12d4)
            try out.write(contentsOf: header)
            try out.seek(toOffset: subFileOffset)
            try out.write(contentsOf: sub)
        }

        // Pad up to the first disc sector.
        let currentOffset = try out.offset()
        if currentOffset < discStart {
            try out.write(contentsOf: Data(count: Int(discStart - currentOffset)))
        }

        // Stream one or more BINs sequentially and compress each block. Reads
        // that span a file boundary continue into the next BIN in order.
        var inputIndex = 0
        let gaps = layout?.gaps ?? []
        var nextGap = 0
        let compressionShare = audioTracks.isEmpty ? 1.0 : 0.5

        var indexes = Data(capacity: blockCount * 32)
        var relativeOffset: UInt32 = 0
        var readBytes: UInt64 = 0
        var blocksDone = 0

        while readBytes < fileSize {
            if isCancelled() { throw CancellationError() }
            var buf = Data(capacity: blockSize)
            while buf.count < blockSize && inputIndex < inputs.count {
                var need = blockSize - buf.count
                if nextGap < gaps.count {
                    let gap = gaps[nextGap]
                    let position = Int(readBytes) + buf.count
                    if position >= gap.startByte {
                        let padding = min(need, gap.endByte - position)
                        buf.append(Data(count: padding))
                        if position + padding == gap.endByte { nextGap += 1 }
                        continue
                    }
                    need = min(need, gap.startByte - position)
                }
                if let chunk = try inputs[inputIndex].read(upToCount: need), !chunk.isEmpty {
                    buf.append(chunk)
                } else {
                    inputIndex += 1
                }
            }
            guard buf.count == min(blockSize, Int(fileSize - readBytes)) else {
                throw PSXConversionError.cannotReadImage
            }
            readBytes += UInt64(buf.count)
            if buf.count < blockSize {
                buf.append(Data(count: blockSize - buf.count))
            }

            let compressed = rawDeflate(buf) ?? buf

            var idx = Data(count: 32)
            writeUInt32LE(&idx, at: 0, relativeOffset)

            // SHA-1 of the *uncompressed* block, first 16 bytes.
            let hash = Insecure.SHA1.hash(data: buf)
            let hashBytes = Array(hash).prefix(16)
            for (i, b) in hashBytes.enumerated() { idx[8 + i] = b }

            if compressed.count >= blockSize {
                writeUInt16LE(&idx, at: 4, UInt16(blockSize))
                try out.write(contentsOf: buf)
                relativeOffset &+= UInt32(blockSize)
            } else {
                writeUInt16LE(&idx, at: 4, UInt16(compressed.count))
                try out.write(contentsOf: compressed)
                relativeOffset &+= UInt32(compressed.count)
            }
            indexes.append(idx)
            blocksDone += 1

            if blocksDone.isMultiple(of: 512) || blocksDone == blockCount {
                try SafeOutput.requireSpace(bytes: reserved, at: draft)
                guard discStart + UInt64(relativeOffset) + reserved <= UInt32.max else {
                    throw PSXConversionError.outputTooLarge
                }
            }
            if blocksDone.isMultiple(of: 32) {
                let fraction = Double(readBytes) / Double(fileSize)
                progress(fraction * compressionShare, "Compressing \(blocksDone)/\(blockCount) blocks…")
            }
        }

        // As in popstation.py, the audio table stores offsets relative to
        // the first compressed block. Each entry describes raw ATRAC3 frames
        // without a RIFF header, at 132 kbit/s (384 bytes per stereo frame).
        try alignFile(out, to: 16)
        var audioTable = Data(count: audioTracks.count * 16)
        var completedFrames = 0
        for (track, timing) in zip(audioTracks, audioLayouts) {
            let entry = (track.number - 2) * 16
            let offset = try out.offset() - discStart
            writeUInt32LE(&audioTable, at: entry, UInt32(offset))
            writeUInt32LE(&audioTable, at: entry + 4, UInt32(timing.frameCount * audioFrameSize))
            let input = inputs[track.file]
            try input.seek(toOffset: UInt64(track.bytes.lowerBound))
            var pending = Data(capacity: 128 * audioFrameSize)
            try AT3Encoder.encodeFrames(layout: timing, unitSize: AT3Encoder.cdAudioUnitSize, read: { range in
                if isCancelled() { throw CancellationError() }
                let bytes = range.count * 4
                guard let data = try input.read(upToCount: bytes), data.count == bytes else {
                    throw PSXConversionError.cannotReadImage
                }
                return data.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
            }) { frame, bytes in
                if isCancelled() { throw CancellationError() }
                pending.append(contentsOf: bytes)
                if pending.count >= 128 * audioFrameSize || frame + 1 == timing.frameCount {
                    try out.write(contentsOf: pending)
                    pending.removeAll(keepingCapacity: true)
                }
                completedFrames += 1
                if frame.isMultiple(of: 32) || frame + 1 == timing.frameCount {
                    let fraction = Double(completedFrames) / Double(frameCount)
                    progress(compressionShare + (1 - compressionShare) * fraction,
                             "Encoding CD audio track \(track.number) on disc \(discNumber)")
                }
            }
        }
        let afterEnd = try out.offset()
        let endOffset = afterEnd - psisoOffset
        if !audioTable.isEmpty {
            try out.seek(toOffset: audioTableOffset)
            try out.write(contentsOf: audioTable)
        }

        // Write compressed-block index table.
        try out.seek(toOffset: indexOffset)
        try out.write(contentsOf: indexes)

        // Update the PSISOIMG length at psisoOffset + 12.
        var lenBuf = Data(count: 4)
        writeUInt32LE(&lenBuf, at: 0, UInt32(endOffset))
        try out.seek(toOffset: psisoOffset + 12)
        try out.write(contentsOf: lenBuf)

        // Update the length at p2Offset (endOffset + 0x2d31).
        var p2Buf = Data(count: 4)
        writeUInt32LE(&p2Buf, at: 0, UInt32(endOffset + 0x2d31))
        try out.seek(toOffset: p2Offset)
        try out.write(contentsOf: p2Buf)

        try out.seek(toOffset: afterEnd)
    }

    // MARK: - Helpers

    private static func basicTOC(_ template: Data, isoSize: UInt64) -> Data {
        var toc = template
        // Size of image plus 2 seconds pre-gap.
        let sectors = (isoSize + 352800) / 2352
        let frames = Int(sectors % 75)
        let secondsTotal = sectors / 75
        let secs = Int(secondsTotal % 60)
        let mins = Int(secondsTotal / 60)
        toc[29] = bcd(frames)
        toc[28] = bcd(secs)
        toc[27] = bcd(mins)
        return toc
    }

    private static func bcd(_ i: Int) -> UInt8 {
        return UInt8(i % 10) + 16 * UInt8((i / 10) % 10)
    }

    private static func alignFile(_ fh: FileHandle, to alignment: Int) throws {
        let pos = try fh.offset()
        let aligned = (pos + UInt64(alignment - 1)) & ~UInt64(alignment - 1)
        if aligned > pos {
            try fh.write(contentsOf: Data(count: Int(aligned - pos)))
        }
    }

    private static func writeUInt16LE(_ data: inout Data, at offset: Int, _ value: UInt16) {
        data[offset] = UInt8(value & 0xff)
        data[offset + 1] = UInt8((value >> 8) & 0xff)
    }

    private static func writeUInt32LE(_ data: inout Data, at offset: Int, _ value: UInt32) {
        data[offset] = UInt8(value & 0xff)
        data[offset + 1] = UInt8((value >> 8) & 0xff)
        data[offset + 2] = UInt8((value >> 16) & 0xff)
        data[offset + 3] = UInt8((value >> 24) & 0xff)
    }

    // Raw DEFLATE (RFC 1951), matching Python's zlib.compress(buf, 1)[2:-4].
    private static func rawDeflate(_ input: Data) -> Data? {
        let scratchSize = input.count + 1024
        var scratch = Data(count: scratchSize)
        let produced = input.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
            scratch.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
                guard let srcPtr = src.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let dstPtr = dst.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return 0
                }
                return compression_encode_buffer(dstPtr, scratchSize, srcPtr, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard produced > 0 else { return nil }
        return scratch.prefix(produced)
    }

    // "SLUS00000" -> "_SLUS_00000" (11 ASCII bytes, no dot). Matches the
    // encoding pop-fe writes into both PSISO Block #2 and PSTITLE at 0x264.
    private static func psisoDiscIDBytes(_ gid: String) -> [UInt8] {
        var out: [UInt8] = []
        out.append(0x5F) // _
        out.append(contentsOf: Array(gid.utf8.prefix(4)))
        out.append(0x5F) // _
        out.append(contentsOf: Array(gid.utf8.dropFirst(4).prefix(5)))
        // Pad to 11 in case the input was shorter.
        while out.count < 11 { out.append(0x30) } // '0'
        return Array(out.prefix(11))
    }

    private static func normalizedDiscID(_ raw: String) -> String {
        // Strip non-alphanumeric to get 9-char form "SLUS00000".
        let filtered = raw.filter { $0.isLetter || $0.isNumber }.uppercased()
        if filtered.count >= 9 { return String(filtered.prefix(9)) }
        return filtered.padding(toLength: 9, withPad: "0", startingAt: 0)
    }

    // MARK: - SFO builder

    private static func buildSFO(title: String, discID: String) -> Data {
        // Recreate the entry set pop-fe writes.
        var sfo = ParamSFO(version: 0x00000101, entries: [
            ParamSFO.Entry(key: "BOOTABLE", format: ParamSFO.formatInt32,
                           data: uint32LE(1), maxLength: 4),
            ParamSFO.Entry(key: "CATEGORY", format: ParamSFO.formatUTF8,
                           data: nullTerm("ME"), maxLength: 4),
            ParamSFO.Entry(key: "DISC_ID", format: ParamSFO.formatUTF8,
                           data: nullTerm(normalizedDiscID(discID)), maxLength: 16),
            ParamSFO.Entry(key: "DISC_VERSION", format: ParamSFO.formatUTF8,
                           data: nullTerm("1.00"), maxLength: 8),
            ParamSFO.Entry(key: "LICENSE", format: ParamSFO.formatUTF8,
                           data: nullTerm("Copyright(C) Sony Computer Entertainment America Inc."),
                           maxLength: 512),
            ParamSFO.Entry(key: "PARENTAL_LEVEL", format: ParamSFO.formatInt32,
                           data: uint32LE(3), maxLength: 4),
            ParamSFO.Entry(key: "PSP_SYSTEM_VER", format: ParamSFO.formatUTF8,
                           data: nullTerm("3.01"), maxLength: 8),
            ParamSFO.Entry(key: "REGION", format: ParamSFO.formatInt32,
                           data: uint32LE(32768), maxLength: 4),
            ParamSFO.Entry(key: "TITLE", format: ParamSFO.formatUTF8,
                           data: nullTerm(title), maxLength: 128),
        ])
        // Ensure TITLE fits in 128 padded bytes; ParamSFO.setString would grow if needed.
        sfo.setString(title, forKey: "TITLE")
        sfo.setString(normalizedDiscID(discID), forKey: "DISC_ID")
        return sfo.serialize()
    }

    private static func nullTerm(_ s: String) -> Data {
        var d = s.data(using: .utf8) ?? Data()
        d.append(0)
        return d
    }

    private static func uint32LE(_ v: UInt32) -> Data {
        var d = Data(count: 4)
        writeUInt32LE(&d, at: 0, v)
        return d
    }
}

enum PSXConversionError: LocalizedError {
    case cannotWriteOutput
    case cannotReadImage
    case emptyImage
    case noDiscs
    case tooManyDiscs
    case bootScreenTooLarge
    case overwritesInput
    case discTooLarge
    case tocTooLarge
    case outputTooLarge
    case invalidSubchannel(disc: Int)
    case subchannelMismatch(disc: Int, sectors: Int)
    case invalidProfile(disc: Int)
    case profileLibrary
    case subchannelTooLarge(disc: Int, bytes: Int, available: Int)

    var errorDescription: String? {
        switch self {
        case .cannotWriteOutput: return "Could not open the output file for writing."
        case .cannotReadImage: return "Could not read the source disc image."
        case .emptyImage: return "The disc image is empty."
        case .noDiscs: return "No discs were provided."
        case .tooManyDiscs: return "Only up to 5 discs are supported."
        case .overwritesInput: return "Choose a destination that doesn't replace one of your source files."
        case .discTooLarge: return "This disc image is too large for the EBOOT disc index."
        case .tocTooLarge: return "The table of contents has too many entries for a PSP disc."
        case .outputTooLarge: return "The combined discs exceed the EBOOT file size limit. Convert fewer discs at a time."
        case .invalidSubchannel(let disc):
            return "Disc \(disc) has unreadable or misaligned Q positions. Choose a matching CloneCD SUB and a raw 2352-byte disc image."
        case .subchannelMismatch(let disc, let sectors):
            return "The SUB file doesn’t match disc \(disc) (\(sectors) sectors). Choose a SUB from the same rip with 96, 16, or 12 bytes per sector."
        case .invalidProfile(let disc):
            return "The POPS profile for disc \(disc) must be a 140-byte or 272-byte .pspconfig file."
        case .profileLibrary:
            return "The built-in POPS profiles couldn’t be read. Reinstall EBOOT Studio or turn off automatic profiles."
        case .subchannelTooLarge(let disc, let bytes, let available):
            return "Disc \(disc) needs \(bytes) bytes for Q position overrides, but only \(available) fit. Check that the SUB and track layout match this disc."
        case .bootScreenTooLarge: return "The boot screen image is too large for the logo slot."
        }
    }
}
