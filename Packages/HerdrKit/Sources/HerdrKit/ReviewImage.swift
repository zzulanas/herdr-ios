import CoreGraphics
import Foundation
import ImageIO

/// The pictures of review cards. They come from another machine, so nothing about them is taken on trust.
public enum ReviewImage {
    /// More than this isn't decoded at all: a small file can hold a picture that fills the memory.
    static let mostPixels = 50_000_000
    /// Longer sides than this can't be drawn.
    static let longestSide = 12_000

    /// Decodes at about `pixels` in total or fewer, never at full size first. Slow: not on the main thread.
    public static func decode(_ data: Data, pixels: Int) throws -> CGImage {
        guard isWhole(data) else { throw ReviewLoadError.cut }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { throw ReviewLoadError.cut }
        guard w <= mostPixels, h <= mostPixels / w else { throw ReviewLoadError.tooBig }
        let scale = min(1, (Double(pixels) / Double(w * h)).squareRoot())
        let side = min(max(1, Int((Double(max(w, h)) * scale).rounded())), longestSide)
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary) else { throw ReviewLoadError.cut }
        return image
    }

    /// Whether the file goes on to its own end. ImageIO doesn't say: it calls half a PNG
    /// complete and draws the rest empty.
    public static func isWhole(_ data: Data) -> Bool {
        let b = [UInt8](data)
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return png(b) }
        if b.starts(with: [0xFF, 0xD8]) { return jpeg(b) }
        if b.starts(with: Array("GIF8".utf8)) { return gif(b) }
        guard b.count >= 12 else { return false }
        if b.starts(with: Array("RIFF".utf8)), b[8..<12].elementsEqual("WEBP".utf8) {
            return Int(b[4]) | Int(b[5]) << 8 | Int(b[6]) << 16 | Int(b[7]) << 24 <= b.count - 8
        }
        if b[4..<8].elementsEqual("ftyp".utf8) { return heic(b) }
        return false
    }

    private static func big(_ b: [UInt8], _ at: Int, _ bytes: Int) -> Int? {
        guard at >= 0, at + bytes <= b.count else { return nil }
        return b[at..<(at + bytes)].reduce(0) { $0 << 8 | Int($1) }
    }

    /// Chunks (length, type, data, checksum) up to IEND.
    private static func png(_ b: [UInt8]) -> Bool {
        var at = 8
        while let length = big(b, at, 4), at + 12 + length <= b.count {
            if b[(at + 4)..<(at + 8)].elementsEqual("IEND".utf8) { return true }
            at += 12 + length
        }
        return false
    }

    /// Segments, then coded data after each start of scan, up to the end marker. A
    /// thumbnail inside a segment has an end marker too, so they can't just be searched.
    private static func jpeg(_ b: [UInt8]) -> Bool {
        var at = 2
        while at + 1 < b.count {
            guard b[at] == 0xFF else { return false }
            let marker = b[at + 1]
            switch marker {
            case 0xFF: at += 1                              // padding
            case 0xD9: return true
            case 0x01, 0xD0...0xD8: at += 2                 // no length
            default:
                guard let length = big(b, at + 2, 2), length >= 2 else { return false }
                at += 2 + length
                guard marker == 0xDA else { continue }
                // Coded data: FF 00 is a plain FF, FF D0–D7 are restarts.
                while at + 1 < b.count, b[at] != 0xFF || b[at + 1] == 0 || (0xD0...0xD7).contains(b[at + 1]) { at += 1 }
            }
        }
        return false
    }

    /// Blocks up to the trailer.
    private static func gif(_ b: [UInt8]) -> Bool {
        func colors(_ flags: UInt8) -> Int { flags & 0x80 == 0 ? 0 : 3 << (Int(flags & 7) + 1) }
        guard b.count > 13 else { return false }
        var at = 13 + colors(b[10])
        while at < b.count {
            switch b[at] {
            case 0x3B: return true
            case 0x21: at += 2
            case 0x2C:
                guard at + 9 < b.count else { return false }
                at += 11 + colors(b[at + 9])
            default: return false
            }
            while at < b.count, b[at] != 0 { at += 1 + Int(b[at]) }
            at += 1
        }
        return false
    }

    /// Boxes (length, type, data) that fill the file.
    private static func heic(_ b: [UInt8]) -> Bool {
        var at = 0
        while at < b.count {
            guard var length = big(b, at, 4) else { return false }
            if length == 0 { return true }                  // goes on to the end, wherever that is
            if length == 1 {
                guard let high = big(b, at + 8, 4), high == 0, let low = big(b, at + 12, 4) else { return false }
                length = low
            }
            guard length >= 8 else { return false }
            at += length
        }
        return at == b.count
    }
}
