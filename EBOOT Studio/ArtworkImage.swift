//
//  ArtworkImage.swift
//  EBOOT Studio
//

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

nonisolated enum ArtworkImage {
    enum Failure: LocalizedError {
        case unreadable, invalidSize, cannotEncode

        var errorDescription: String? {
            switch self {
            case .unreadable: return "Choose a complete image that this Mac can read."
            case .invalidSize: return "The artwork in this game has invalid pixel dimensions."
            case .cannotEncode: return "The image couldn't be converted to a PNG."
            }
        }
    }

    static func png(from url: URL, width: Int, height: Int) throws -> Data {
        // Existing artwork dimensions come from the game, so bound them before
        // allocating a bitmap. PSP artwork normally fits within 480 × 272.
        guard (1...4096).contains(width), (1...4096).contains(height) else { throw Failure.invalidSize }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelsWide = properties[kCGImagePropertyPixelWidth] as? Int, pixelsWide > 0,
              let pixelsHigh = properties[kCGImagePropertyPixelHeight] as? Int, pixelsHigh > 0 else {
            throw Failure.unreadable
        }

        // Apply EXIF rotation before cropping. Downsample large camera images
        // at decode time, keeping enough detail for the shorter axis to fill.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let rotated = (5...8).contains(orientation)
        let w = Double(rotated ? pixelsHigh : pixelsWide)
        let h = Double(rotated ? pixelsWide : pixelsHigh)
        let scale = min(1, max(Double(width) / w, Double(height) / h))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(min(8192, ceil(max(w, h) * scale))),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Failure.unreadable }

        // A correctly sized PNG can keep its palette and original compression.
        if pixelsWide == width, pixelsHigh == height, orientation == 1,
           CGImageSourceGetType(source) as String? == UTType.png.identifier {
            return try Data(contentsOf: url)
        }

        guard let color = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: color,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Failure.cannotEncode
        }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.clear(bounds)
        context.interpolationQuality = .high
        let fill = max(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height))
        let size = CGSize(width: CGFloat(image.width) * fill, height: CGFloat(image.height) * fill)
        context.draw(image, in: CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                       width: size.width, height: size.height))

        let data = NSMutableData()
        guard let output = context.makeImage(),
              let encoder = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure.cannotEncode
        }
        CGImageDestinationAddImage(encoder, output, nil)
        guard CGImageDestinationFinalize(encoder) else { throw Failure.cannotEncode }
        return data as Data
    }
}
