//
//  PMFReader.swift
//  EBOOT Studio
//

import Foundation

nonisolated enum PMFReader {
    // Extract only the selected H.264 stream. The index, padding and other
    // streams have their own packets and must never reach the video decoder.
    static func video(in data: Data) throws -> Data {
        let start = data.startIndex + Int(data.readUInt32BE(at: 8))
        let end = start + Int(data.readUInt32BE(at: 12))
        var video = Data()
        var streamID: UInt8?
        for pack in stride(from: start, to: end, by: 2048) {
            try Task.checkCancellation()
            let limit = min(end, pack + 2048)
            guard pack + 14 <= limit, data.readUInt32BE(at: pack - data.startIndex) == 0x000001BA else {
                throw PMFError.unexpectedStream
            }
            var p = pack + 14 + Int(data[pack + 13] & 7)
            while p + 6 <= limit, data[p] == 0, data[p + 1] == 0, data[p + 2] == 1 {
                let id = data[p + 3]
                if id == 0xb9 { break } // program end
                let packetEnd = p + 6 + Int(data[p + 4]) * 256 + Int(data[p + 5])
                guard packetEnd <= limit else { throw PMFError.unexpectedStream }
                if id & 0xf0 == 0xe0, streamID == nil || streamID == id {
                    streamID = id
                    guard p + 9 <= packetEnd else { throw PMFError.unexpectedStream }
                    let body = p + 9 + Int(data[p + 8])
                    guard body <= packetEnd else { throw PMFError.unexpectedStream }
                    video.append(data[body..<packetEnd])
                }
                p = packetEnd
            }
        }
        return video
    }

    // How many pictures the stream holds. A delimiter opens each one, and
    // where an icon omits them, a slice for its first block does.
    static func pictureCount(in stream: Data) -> Int {
        var count = 0
        var isInPicture = false
        for unit in NAL.units(in: stream) where unit.count > 1 {
            switch unit[unit.startIndex] & 0x1f {
            case 9: isInPicture = false
            case 1, 5:
                if !isInPicture || unit[unit.startIndex + 1] & 0x80 != 0 { count += 1 }
                isInPicture = true
            default: break
            }
        }
        return count
    }
}
