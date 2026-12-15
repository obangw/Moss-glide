// Run swift Scripts/Icon.swift .build/AppIcon.iconset from the project root.
import AppKit
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
func rgb(_ n: Int) -> CGColor {
    CGColor(srgbRed: CGFloat((n>>16)&255)/255, green: CGFloat((n>>8)&255)/255,
            blue: CGFloat(n&255)/255, alpha: 1)
}
for base in [16,32,128,256,512] {
    for multiplier in 1...2 {
        let size = base * multiplier
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x: CGFloat(size)/1024, y: CGFloat(size)/1024)
        ctx.saveGState()
        let rect = CGRect(x: 90, y: 90, width: 844, height: 844)
        let squircle = CGPath(roundedRect: rect, cornerWidth: 196, cornerHeight: 196, transform: nil)
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: CGColor(gray: 0, alpha: 0.27))
        ctx.setFillColor(rgb(0x174944))
        ctx.addPath(squircle)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(squircle)
        ctx.clip()
        func fillGradient(_ colors: [Int], _ from: CGPoint, _ to: CGPoint) {
            let grad = CGGradient(colorsSpace: nil, colors: colors.map(rgb) as CFArray, locations: nil)!
            ctx.drawLinearGradient(grad, start: from, end: to, options: [.drawsBeforeStartLocation,.drawsAfterEndLocation])
        }
        fillGradient([0x248B84,0x073A3D,0x052B31], CGPoint(x: 380,y: 915), CGPoint(x: 610,y: 82))
        ctx.setFillColor(rgb(0xFF7430))
        ctx.fillEllipse(in: CGRect(x: 245,y: 284,width: 160,height: 160))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: 184, y: 483))
        ctx.addCurve(to: CGPoint(x: 840, y: 695), control1: CGPoint(x: 366, y: 507), control2: CGPoint(x: 686, y: 785))
        ctx.addCurve(to: CGPoint(x: 489, y: 240), control1: CGPoint(x: 677,y: 569), control2: CGPoint(x: 598,y: 394))
        ctx.addQuadCurve(to: CGPoint(x: 552,y: 509), control: CGPoint(x: 447,y: 364))
        ctx.addQuadCurve(to: CGPoint(x: 184,y: 483), control: CGPoint(x: 309,y: 385))
        ctx.closePath()
        ctx.clip()
        fillGradient([0xFFFFFF,0xFEFFE9,0x7DE0C6], CGPoint(x: 512,y: 708),CGPoint(x: 512,y: 226))
        let data = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
        let suffix = multiplier == 1 ? "" : "@2x"
        try data.write(to: dir.appendingPathComponent("icon_\(base)x\(base)\(suffix).png"))
    }
}

func box(_ type: String, _ payload: Data) -> Data {
    var result = Data(type.utf8)
    withUnsafeBytes(of: UInt32(payload.count+8).bigEndian) { result.append(contentsOf: $0) }
    result.append(payload)
    return result
}
var data = Data()
let parts = [("icp4","16x16"),("ic11","16x16@2x"),("icp5","32x32"),("ic12","32x32@2x"),
             ("ic07","128x128"),("ic13","128x128@2x"),("ic08","256x256"),("ic14","256x256@2x"),
             ("ic09","512x512"),("ic10","512x512@2x")]
for (type, name) in parts {
    data += box(type, try Data(contentsOf: dir.appendingPathComponent("icon_\(name).png")))
}
try box("icns",data).write(to: URL(fileURLWithPath:"Resources/AppIcon.icns"))
