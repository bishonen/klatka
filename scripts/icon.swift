// Draws the app icon: a single frame of film with its amber edge print.
import AppKit
let out = CommandLine.arguments[1]
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
for (n, s) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    let S = CGFloat(s), k = S / 1024
    let c = CGContext(data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let r = CGRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k)
    c.addPath(CGPath(roundedRect: r, cornerWidth: 185 * k, cornerHeight: 185 * k, transform: nil)); c.clip()
    c.setFillColor(CGColor(red: 0.10, green: 0.085, blue: 0.075, alpha: 1)); c.fill(r)
    c.setFillColor(CGColor(red: 1, green: 0.66, blue: 0.22, alpha: 1))
    for i in 0..<6 { for y in [142, 822] as [CGFloat] { c.addPath(CGPath(roundedRect: CGRect(x: (150 + CGFloat(i) * 126) * k, y: y * k, width: 66 * k, height: 60 * k), cornerWidth: 14 * k, cornerHeight: 14 * k, transform: nil)); c.fillPath() } }
    let f = CGRect(x: 100 * k, y: 262 * k, width: 824 * k, height: 500 * k)
    c.saveGState(); c.clip(to: f)
    let g = CGGradient(colorsSpace: nil, colors: [CGColor(red: 0.98, green: 0.52, blue: 0.24, alpha: 1), CGColor(red: 0.99, green: 0.78, blue: 0.48, alpha: 1), CGColor(red: 0.36, green: 0.55, blue: 0.68, alpha: 1)] as CFArray, locations: [0, 0.42, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: f.minY), end: CGPoint(x: 0, y: f.maxY), options: [])
    c.setFillColor(CGColor(red: 1, green: 0.95, blue: 0.84, alpha: 1)); c.fillEllipse(in: CGRect(x: 560 * k, y: 400 * k, width: 190 * k, height: 190 * k))
    c.setFillColor(CGColor(red: 0.16, green: 0.17, blue: 0.2, alpha: 1))
    c.move(to: CGPoint(x: 100 * k, y: 262 * k)); c.addLine(to: CGPoint(x: 100 * k, y: 420 * k)); c.addCurve(to: CGPoint(x: 924 * k, y: 380 * k), control1: CGPoint(x: 380 * k, y: 560 * k), control2: CGPoint(x: 620 * k, y: 300 * k)); c.addLine(to: CGPoint(x: 924 * k, y: 262 * k)); c.fillPath()
    c.restoreGState()
    try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(n).png"))
}
