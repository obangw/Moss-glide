import CoreGraphics
import Foundation
import ImageIO

/// In-memory drawings only. No display, window, or screen access required.
func testScreenFingerprint() throws {
    func page(quality: Double = 0.84, scroll: Int = 0, alternate: Bool = false,
              dialog: Bool = false, selected: Bool = false) throws -> ScreenFingerprint {
        let width = 1536, height = 864
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw CocoaError(.coderInvalidValue) }
        func rectangle(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ gray: CGFloat) {
            canvas.setFillColor(gray: gray, alpha: 1)
            canvas.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        rectangle(0, 0, width, height, 0.98)
        for i in 0..<20 {
            let y = i * 38 + 40 + scroll
            rectangle(40, y, 288 + (i * 113) % 700, 10, 0.28)
            rectangle(40, y + 16, 170 + (i * 47) % 380, 6, 0.65)
        }
        // A cursor changes location and the clock ticks in the menu bar.
        rectangle(0, height - 25, width, 25, 0.75)
        rectangle(width - 30, height - 19, alternate ? 3 : 9, 12, 0.1)
        let pointer = alternate ? CGPoint(x: 1160, y: 150) : CGPoint(x: 80, y: 290)
        canvas.setFillColor(gray: 0, alpha: 1)
        canvas.move(to: pointer)
        canvas.addLine(to: CGPoint(x: pointer.x + 17, y: pointer.y - 17))
        canvas.addLine(to: CGPoint(x: pointer.x, y: pointer.y - 23))
        canvas.fillPath()
        // Two similar-luminance button colors, covering <0.1% of the frame.
        canvas.setFillColor(red: selected ? 1 : 0, green: selected ? 0 : 0.5, blue: 0, alpha: 1)
        canvas.fill(CGRect(x: 1256, y: 308, width: 48, height: 24))
        if dialog {
            rectangle(604, 330, 328, 204, 0.5)
            rectangle(606, 332, 324, 200, 1)
        }
        let bytes = NSMutableData()
        guard let image = canvas.makeImage(),
              let dest = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil)
        else { throw CocoaError(.coderInvalidValue) }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.coderInvalidValue) }
        return ScreenFingerprint(bytes as Data)
    }

    let original = try page()
    let idle = try page(quality: 0.72, alternate: true)
    precondition(original.resembles(original))
    precondition(original.resembles(idle) && idle.resembles(original))
    for changed in try [page(scroll: 14), page(dialog: true), page(selected: true)] {
        precondition(!original.resembles(changed) && !changed.resembles(original))
    }
    let mock = ScreenFingerprint(Data([255, 216, 1]))
    precondition(mock.resembles(ScreenFingerprint(Data([255, 216, 1]))))
    precondition(!mock.resembles(ScreenFingerprint(Data([255, 216, 2]))))
    precondition(!original.resembles(mock))
}
