//
//  PSPISO.swift
//  EBOOT Studio
//
//  Reads and replaces the artwork and title inside a PSP game ISO or CSO.
//

import Foundation

// A PSP game ISO is an ISO 9660 image of a UMD. What the PSP's menu shows for
// it comes from files in the PSP_GAME folder that carry the same names as a
// PBP's sections, so the editor handles both the same way.
//
// An image can be well over a gigabyte, so only those few small files are held
// in memory, and saving patches the image instead of rebuilding it:
//   - a replacement that fits in the sectors of the file it replaces is written
//     over it, as long as nothing else in the image uses those sectors;
//   - anything else is added to the end of the image, and the file's directory
//     record is pointed at the new copy.
//
// A CSO is the same image in compressed blocks. It gets the same changes, but
// its blocks can't be rewritten where they are, so it's saved as a new file
// (see CSOImage).
struct PSPISOFile: Equatable {
    static let sectionNames = ["PARAM.SFO", "ICON0.PNG", "ICON1.PMF", "PIC0.PNG", "PIC1.PNG", "SND0.AT3"]

    // Contents of each editable file, empty for those the image doesn't have.
    var sections: [String: Data]
    // Swift shares unchanged Data with the editor until a section is replaced.
    private var originalSections: [String: Data]
    // Whether the image is a CSO. It's saved in the form it was opened in.
    let isCompressed: Bool

    // Throws PSPISOError.notAnISO or .notAPSPGame for other kinds of disc image.
    init(url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        // Told apart by what the file holds, not by what it's called.
        let cso = try CSOImage(handle: handle)
        let image = try ISOImage(storage: cso ?? PlainImage(handle: handle))
        var loaded: [String: Data] = [:]
        for name in PSPISOFile.sectionNames {
            loaded[name] = try image.contents(of: name) ?? Data()
        }
        sections = loaded
        originalSections = loaded
        isCompressed = cso != nil
    }

    // A clone shares the existing data. Allow for changed sectors and the
    // directory and volume metadata that are updated with them.
    var patchSpace: UInt64 {
        Self.sectionNames.reduce(0) { total, name in
            guard sections[name] != originalSections[name] else { return total }
            let changed = max(sections[name]?.count ?? 0, originalSections[name]?.count ?? 0)
            return total + UInt64(((changed + 2047) / 2048 + 2) * 2048)
        }
    }

    // Advance the baseline only after the draft has replaced the destination.
    mutating func markSaved() {
        originalSections = sections
    }

    // Patch a writable draft of the source. If any patch fails, the caller
    // discards the draft and the original remains untouched.
    func write(to url: URL) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        var image = try ISOImage(storage: PlainImage(handle: handle))
        try apply(to: &image)
        try handle.synchronize()
    }

    // Writes the CSO at `source` to `destination`, a different file, with
    // `sections` brought in line on the way.
    func writeCompressed(
        from source: URL, to destination: URL,
        progress: (Double) -> Void, isCancelled: () -> Bool
    ) throws {
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        guard let cso = try CSOImage(handle: handle) else { throw PSPISOError.notAnISO }
        var image = try ISOImage(storage: cso)
        try apply(to: &image)
        try cso.write(to: destination, progress: progress, isCancelled: isCancelled)
    }

    private func apply(to image: inout ISOImage) throws {
        // A second window may have saved since this one opened. Check every
        // section before the first write, including the ones we didn't edit.
        for name in PSPISOFile.sectionNames {
            let current = try image.contents(of: name) ?? Data()
            guard current == (originalSections[name] ?? Data()) else {
                throw PSPISOError.sourceChanged
            }
        }
        for name in PSPISOFile.sectionNames {
            let wanted = sections[name] ?? Data()
            guard wanted != (originalSections[name] ?? Data()) else { continue }
            if wanted.isEmpty {
                try image.remove(name)
            } else {
                try image.store(wanted, as: name)
            }
        }
    }
}

// Where an image's bytes are kept: as they are in the file for a plain ISO,
// in compressed blocks for a CSO.
protocol ImageStorage: AnyObject {
    var length: UInt64 { get throws }
    func read(_ count: Int, at offset: UInt64) throws -> Data
    func write(_ data: Data, at offset: UInt64) throws
}

private final class PlainImage: ImageStorage {
    private let handle: FileHandle

    init(handle: FileHandle) {
        self.handle = handle
    }

    var length: UInt64 {
        get throws { try handle.seekToEnd() }
    }

    func read(_ count: Int, at offset: UInt64) throws -> Data {
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count), data.count == count else {
            throw PSPISOError.damaged
        }
        return data
    }

    func write(_ data: Data, at offset: UInt64) throws {
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: data)
    }
}

enum PSPISOError: LocalizedError {
    case notAnISO
    case notAPSPGame
    case damaged
    case sourceChanged
    case unsupportedLayout(String)
    case tooLarge(String)
    case directoryFull(String)
    case imageFull

    var errorDescription: String? {
        switch self {
        case .notAnISO:
            return "This file isn't an ISO disc image."
        case .notAPSPGame:
            return "This disc image doesn't contain a PSP game."
        case .damaged:
            return "The disc image is damaged or incomplete."
        case .sourceChanged:
            return "The disc image changed since you opened it. Reopen it before saving to avoid overwriting other edits."
        case .unsupportedLayout(let name):
            return "\(name) is stored in a way this app can't edit."
        case .tooLarge(let name):
            return "\(name) is too large to store in a disc image."
        case .directoryFull(let name):
            return "There's no room in this disc image's PSP_GAME folder to add \(name)."
        case .imageFull:
            return "The disc image is too large to add anything to."
        }
    }
}

// The parts of an ISO 9660 image needed to find, replace and add files in its
// PSP_GAME folder.
private struct ISOImage {
    static let sectorSize = 2048
    // Sanity limits, so a corrupt length field can't cause a huge read.
    static let maxDirectorySize = 8 * 1024 * 1024
    static let maxFileSize = 64 * 1024 * 1024

    // A directory tree: the primary volume descriptor's, which the PSP reads,
    // or a supplementary (Joliet) one's, which names the same files again for
    // computers. Changes go into every tree so they stay in step.
    struct Tree {
        var descriptorOffset: UInt64
        var rootExtent: UInt32
        var rootSize: UInt32
        var isJoliet: Bool
    }

    struct Record {
        var offset: UInt64      // where the record sits in the image
        var raw: Data
        var name: String        // upper case, without the ";1" version suffix

        var extent: UInt32 { raw.readUInt32LE(at: 2) }
        var size: UInt32 { raw.readUInt32LE(at: 10) }
        var isDirectory: Bool { raw[25] & 0x02 != 0 }
        var isSpecial: Bool { name == "." || name == ".." }

        // The whole sectors the file or directory occupies.
        var sectors: Range<UInt64> {
            UInt64(extent)..<UInt64(extent) + (UInt64(size) + 2047) / 2048
        }

        // One plain extent: no extended attribute record, not continued in
        // another record, not interleaved. Only these can be patched by
        // rewriting the record's location and length.
        var hasSimpleLayout: Bool {
            raw[1] == 0 && raw[25] & 0x80 == 0 && raw[26] == 0 && raw[27] == 0
        }
    }

    let storage: any ImageStorage
    private(set) var trees: [Tree] = []
    // Every volume descriptor that records the volume's size.
    private var descriptorOffsets: [UInt64] = []
    // Sectors the volume says it has; new data has to go past them.
    private var volumeSectors: UInt64 = 0
    private var extentCache: [(recordOffset: UInt64, sectors: Range<UInt64>)]?

    init(storage: any ImageStorage) throws {
        self.storage = storage

        // Volume descriptors run from sector 16 up to a terminator (type 255).
        var primary: Tree?
        var supplementary: [Tree] = []
        for sector in 16..<48 {
            let offset = UInt64(sector * ISOImage.sectorSize)
            guard let descriptor = try? read(ISOImage.sectorSize, at: offset),
                  descriptor.subdata(in: 1..<6) == Data("CD001".utf8),
                  descriptor[0] != 255 else { break }
            let type = descriptor[0]
            guard type == 1 || type == 2 else { continue }
            guard descriptor.readUInt16LE(at: 128) == ISOImage.sectorSize else {
                throw PSPISOError.unsupportedLayout("This ISO")
            }
            // Joliet marks its descriptor with one of three escape sequences
            // and writes names as big-endian UCS-2.
            let escape = descriptor.subdata(in: 88..<91)
            let isJoliet = type == 2 && [0x40, 0x43, 0x45].contains { escape == Data([0x25, 0x2F, $0]) }
            let tree = Tree(
                descriptorOffset: offset,
                rootExtent: descriptor.readUInt32LE(at: 158),
                rootSize: descriptor.readUInt32LE(at: 166),
                isJoliet: isJoliet
            )
            descriptorOffsets.append(offset)
            volumeSectors = max(volumeSectors, UInt64(descriptor.readUInt32LE(at: 80)))
            if type == 1 && primary == nil {
                primary = tree
            } else {
                supplementary.append(tree)
            }
        }
        guard let primary else { throw PSPISOError.notAnISO }
        // An ISO 9660:1999 "enhanced" descriptor points at the very directories
        // the primary one does. Those are one tree, not two.
        trees = [primary]
        for tree in supplementary where !trees.contains(where: { $0.rootExtent == tree.rootExtent }) {
            trees.append(tree)
        }

        guard try record(named: "PARAM.SFO", in: primary) != nil else {
            throw PSPISOError.notAPSPGame
        }
    }

    // MARK: Reading

    // The contents of the file `name` in PSP_GAME, or nil if there isn't one.
    func contents(of name: String) throws -> Data? {
        guard let record = try record(named: name, in: trees[0]) else { return nil }
        guard record.hasSimpleLayout else { throw PSPISOError.unsupportedLayout(name) }
        guard record.size <= ISOImage.maxFileSize else { throw PSPISOError.damaged }
        return try read(Int(record.size), at: UInt64(record.extent) * UInt64(ISOImage.sectorSize))
    }

    private func record(named name: String, in tree: Tree) throws -> Record? {
        guard let directory = try gameDirectory(in: tree) else { return nil }
        return try records(inDirectoryAt: directory.extent, size: directory.size, joliet: tree.isJoliet)
            .first { $0.name == name && !$0.isDirectory }
    }

    private func gameDirectory(in tree: Tree) throws -> Record? {
        try records(inDirectoryAt: tree.rootExtent, size: tree.rootSize, joliet: tree.isJoliet)
            .first { $0.name == "PSP_GAME" && $0.isDirectory }
    }

    private func records(inDirectoryAt extent: UInt32, size: UInt32, joliet: Bool) throws -> [Record] {
        guard size <= ISOImage.maxDirectorySize else { throw PSPISOError.damaged }
        let start = UInt64(extent) * UInt64(ISOImage.sectorSize)
        let data = try read(Int(size), at: start)

        var found: [Record] = []
        var position = 0
        while position < data.count {
            let length = Int(data[position])
            if length == 0 {
                // Records never cross a sector boundary; the rest of this
                // sector is padding.
                position = (position / ISOImage.sectorSize + 1) * ISOImage.sectorSize
                continue
            }
            guard length >= 34, position + length <= data.count else { throw PSPISOError.damaged }
            let raw = data.subdata(in: position..<position + length)
            let nameLength = Int(raw[32])
            guard 33 + nameLength <= length else { throw PSPISOError.damaged }
            let name = ISOImage.name(from: raw.subdata(in: 33..<33 + nameLength), joliet: joliet)
            found.append(Record(offset: start + UInt64(position), raw: raw, name: name))
            position += length
        }
        return found
    }

    private static func name(from identifier: Data, joliet: Bool) -> String {
        // A single 0 or 1 byte names the directory itself or its parent.
        if identifier == Data([0]) { return "." }
        if identifier == Data([1]) { return ".." }
        var name = String(data: identifier, encoding: joliet ? .utf16BigEndian : .isoLatin1) ?? ""
        if let version = name.firstIndex(of: ";") { name = String(name[..<version]) }
        if name.hasSuffix(".") { name.removeLast() }
        return name.uppercased()
    }

    // MARK: Writing

    // Replaces the file `name` in PSP_GAME with `data`, or adds it.
    mutating func store(_ data: Data, as name: String) throws {
        guard data.count <= ISOImage.maxFileSize else { throw PSPISOError.tooLarge(name) }
        let existing = try trees.map { try record(named: name, in: $0) }
        if let record = existing[0] {
            guard record.hasSimpleLayout else { throw PSPISOError.unsupportedLayout(name) }
        } else {
            // A new file needs a directory record. Make sure there's room for
            // one before writing anything.
            guard try gameDirectory(of: trees[0], adding: name, extent: 0, size: 0) != nil else {
                throw PSPISOError.unsupportedLayout(name)
            }
        }

        // The contents go in before any record changes, so appended data isn't
        // pointed at by anything until all of it is written.
        let extent: UInt32
        if let record = existing[0],
           record.sectors.count * ISOImage.sectorSize >= data.count,
           isSoleOwner(of: record, twins: existing) {
            // Clear what's left of the old file's sectors along with it.
            let padding = Data(count: record.sectors.count * ISOImage.sectorSize - data.count)
            try write(data + padding, at: UInt64(record.extent) * UInt64(ISOImage.sectorSize))
            extent = record.extent
        } else {
            extent = try append(data)
        }

        let location = ISOImage.bothEndian(extent) + ISOImage.bothEndian(UInt32(data.count))
        for (index, tree) in trees.enumerated() {
            if let record = existing[index] {
                try write(location, at: record.offset + 2)
            } else if index == 0 {
                try addRecord(for: name, extent: extent, size: UInt32(data.count), to: tree)
            } else {
                // The PSP never reads the other trees, so a full directory
                // there isn't worth failing the save over.
                do {
                    try addRecord(for: name, extent: extent, size: UInt32(data.count), to: tree)
                } catch PSPISOError.directoryFull {
                    continue
                }
            }
        }
    }

    // Takes the file `name` out of PSP_GAME by dropping its record from every
    // tree. The sectors it used are left alone: an image has no way to hand
    // them back, and another file may share them.
    mutating func remove(_ name: String) throws {
        for tree in trees {
            guard let directory = try gameDirectory(in: tree) else { continue }
            var records = try records(inDirectoryAt: directory.extent, size: directory.size, joliet: tree.isJoliet)
            guard let index = records.firstIndex(where: { $0.name == name && !$0.isDirectory }) else { continue }
            // A file continued in further records would leave those behind.
            guard records[index].hasSimpleLayout else { throw PSPISOError.unsupportedLayout(name) }
            records.remove(at: index)
            guard let contents = ISOImage.pack(records, into: Int(directory.size)) else { throw PSPISOError.damaged }
            try write(contents, at: UInt64(directory.extent) * UInt64(ISOImage.sectorSize))
        }
        // Records in this directory have moved.
        extentCache = nil
    }

    // Whether `record` (with its twins in the other trees) is the only thing
    // using its sectors. Rips and deduplicated images can point several files
    // at the same data, and writing over it would change them all.
    private mutating func isSoleOwner(of record: Record, twins: [Record?]) -> Bool {
        guard let extents = try? allExtents() else { return false }
        let own = Set(twins.compactMap { $0?.offset })
        return !extents.contains { !own.contains($0.recordOffset) && $0.sectors.overlaps(record.sectors) }
    }

    // Every file and directory extent in the image, found by walking each tree.
    private mutating func allExtents() throws -> [(recordOffset: UInt64, sectors: Range<UInt64>)] {
        if let extentCache { return extentCache }
        var found: [(recordOffset: UInt64, sectors: Range<UInt64>)] = []
        var visited: Set<UInt32> = []
        for tree in trees {
            // The root's own record is the one inside the volume descriptor.
            let root = Record(offset: tree.descriptorOffset + 156, raw: try read(34, at: tree.descriptorOffset + 156), name: ".")
            found.append((root.offset, root.sectors))

            var pending = [(extent: tree.rootExtent, size: tree.rootSize)]
            while let directory = pending.popLast() {
                // Guards against directories that loop back on themselves.
                guard visited.insert(directory.extent).inserted else { continue }
                guard visited.count <= 100_000 else { throw PSPISOError.damaged }
                let records = try records(inDirectoryAt: directory.extent, size: directory.size, joliet: tree.isJoliet)
                for record in records where !record.isSpecial {
                    found.append((record.offset, record.sectors))
                    if record.isDirectory { pending.append((record.extent, record.size)) }
                }
            }
        }
        extentCache = found
        return found
    }

    // Adds `data` after everything else in the image, in whole sectors, and
    // returns the sector it starts at.
    private mutating func append(_ data: Data) throws -> UInt32 {
        let sectorSize = UInt64(ISOImage.sectorSize)
        // Start past both the image's actual end and the end the volume claims,
        // which differ in trimmed or padded dumps.
        let imageSectors = (try storage.length + sectorSize - 1) / sectorSize
        let start = max(imageSectors, volumeSectors)
        let count = (UInt64(data.count) + sectorSize - 1) / sectorSize
        guard start + count <= UInt64(UInt32.max) else { throw PSPISOError.imageFull }

        try write(data + Data(count: Int(count * sectorSize) - data.count), at: start * sectorSize)
        volumeSectors = start + count
        for offset in descriptorOffsets {
            try write(ISOImage.bothEndian(UInt32(volumeSectors)), at: offset + 80)
        }
        return UInt32(start)
    }

    private mutating func addRecord(for name: String, extent: UInt32, size: UInt32, to tree: Tree) throws {
        guard let directory = try gameDirectory(of: tree, adding: name, extent: extent, size: size) else { return }
        try write(directory.contents, at: directory.offset)
        // Records in this directory have moved.
        extentCache = nil
    }

    // The PSP_GAME directory of `tree` with a record for a new file added, or
    // nil if the tree has no such folder or already lists the file. Records
    // stay sorted by name and can't cross a sector boundary, so the directory
    // is repacked; it can't outgrow the sectors it already has.
    private func gameDirectory(
        of tree: Tree, adding name: String, extent: UInt32, size: UInt32
    ) throws -> (offset: UInt64, contents: Data)? {
        guard let directory = try gameDirectory(in: tree) else { return nil }
        var records = try records(inDirectoryAt: directory.extent, size: directory.size, joliet: tree.isJoliet)
        // Model the record on a file already in the folder, so it gets the
        // same date and naming style.
        guard !records.contains(where: { $0.name == name }),
              let model = records.first(where: { $0.name == "PARAM.SFO" && !$0.isDirectory })
                ?? records.first(where: { !$0.isDirectory }) else { return nil }
        let modelNameLength = Int(model.raw[32])
        let hasVersion = model.raw.subdata(in: 33..<33 + modelNameLength).contains(UInt8(ascii: ";"))
        let identifier = hasVersion ? name + ";1" : name
        let nameBytes = tree.isJoliet ? identifier.data(using: .utf16BigEndian) ?? Data() : Data(identifier.utf8)

        var raw = Data(count: 33)
        raw.replaceSubrange(2..<18, with: ISOImage.bothEndian(extent) + ISOImage.bothEndian(size))
        raw.replaceSubrange(18..<25, with: model.raw.subdata(in: 18..<25))   // recording date
        raw.replaceSubrange(28..<32, with: model.raw.subdata(in: 28..<32))   // volume sequence number
        raw[32] = UInt8(nameBytes.count)
        raw.append(nameBytes)
        if raw.count % 2 != 0 { raw.append(0) }
        // UMD images give every record a 14-byte CD-XA entry. Other system-use
        // data (Rock Ridge) describes the model file itself and isn't copied.
        let systemUse = model.raw.dropFirst(33 + modelNameLength + (modelNameLength % 2 == 0 ? 1 : 0))
        if systemUse.count == 14, Data(systemUse.dropFirst(6).prefix(2)) == Data("XA".utf8) {
            raw.append(contentsOf: systemUse)
        }
        raw[0] = UInt8(raw.count)

        let index = records.firstIndex { !$0.isSpecial && $0.name > name } ?? records.count
        records.insert(Record(offset: 0, raw: raw, name: name), at: index)

        guard let contents = ISOImage.pack(records, into: Int(directory.size)) else {
            throw PSPISOError.directoryFull(name)
        }
        return (UInt64(directory.extent) * UInt64(ISOImage.sectorSize), contents)
    }

    // `records` laid out as the contents of a directory `size` bytes long: one
    // after another, none crossing a sector boundary. Nil if they don't fit.
    private static func pack(_ records: [Record], into size: Int) -> Data? {
        var contents = Data(capacity: size)
        for record in records {
            let used = contents.count % sectorSize
            if used + record.raw.count > sectorSize {
                contents.append(Data(count: sectorSize - used))
            }
            contents.append(record.raw)
        }
        guard contents.count <= size else { return nil }
        contents.append(Data(count: size - contents.count))
        return contents
    }

    // MARK: Helpers

    private func read(_ count: Int, at offset: UInt64) throws -> Data {
        guard count > 0 else { return Data() }
        return try storage.read(count, at: offset)
    }

    private func write(_ data: Data, at offset: UInt64) throws {
        try storage.write(data, at: offset)
    }

    // ISO 9660 stores most numbers twice: little-endian, then big-endian.
    private static func bothEndian(_ value: UInt32) -> Data {
        var data = Data()
        data.appendUInt32LE(value)
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
        return data
    }
}
