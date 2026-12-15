import CoreGraphics
import Foundation
import ImageIO

/// A local, low-resolution comparison of two snapshots from the same display.
struct ScreenFingerprint {
    private let size: CGSize
    private let columns: Int
    private let pixels: [UInt8]

    init(_ jpeg: Data) {
        guard jpeg.count > 16,
              let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: min(192, max(1, max(width, height) / 8))
              ] as CFDictionary),
              let context = CGContext(data: nil, width: image.width, height: image.height,
                  bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else {
            // Undecodable frames can only match byte for byte.
            size = .zero
            columns = 0
            pixels = Array(jpeg)
            return
        }
        size = CGSize(width: width, height: height)
        columns = image.width
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        pixels = Array(UnsafeRawBufferPointer(start: data, count: image.height * context.bytesPerRow))
    }

    func resembles(_ other: ScreenFingerprint) -> Bool {
        guard size == other.size, columns == other.columns, pixels.count == other.pixels.count else { return false }
        guard columns > 0 else { return pixels == other.pixels }
        let count = pixels.count / 4
        // Each RGB sample covers about 8×8 source pixels. Discard minor JPEG
        // variation and cap each contribution so a high-contrast cursor can move.
        let noiseFloor = 8, maxChange = 60
        let localLimit = maxChange * min(14, max(1, count / 32))
        let windowColumns = (columns + 7) / 8 + 1
        let windowRows = (count / columns + 7) / 8 + 1
        var windows = [Int](repeating: 0, count: windowColumns * windowRows)
        var total = 0
        for index in 0..<count {
            let offset = index * 4
            let red = abs(Int(pixels[offset]) - Int(other.pixels[offset]))
            let green = abs(Int(pixels[offset + 1]) - Int(other.pixels[offset + 1]))
            let blue = abs(Int(pixels[offset + 2]) - Int(other.pixels[offset + 2]))
            let change = min(maxChange, (red + green + blue) / 3 - noiseFloor)
            guard change > 0 else { continue }
            total += change
            if total >= 2 * localLimit { return false }
            // Overlapping 16×16 windows catch a small changed control even
            // when it straddles a tile boundary.
            let tile = (index / columns / 8) * windowColumns + (index % columns / 8)
            for i in [tile, tile + 1, tile + windowColumns, tile + windowColumns + 1] {
                windows[i] += change
                if windows[i] >= localLimit { return false }
            }
        }
        return true
    }
}
