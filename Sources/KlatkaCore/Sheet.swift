import CoreGraphics
import CoreText
import Foundation

public enum Sheet {
    public static func write(_ f: [(CGImage?, String)], columns: Int, to u: URL) throws {
        guard let a = f.compactMap(\.0).first else { throw KlatkaError("nothing to show") }
        let w = a.width, h = a.height, rows = (f.count + columns - 1) / columns, g = 6
        guard let c = CGContext(data: nil, width: columns * (w + g) + g, height: rows * (h + g) + g, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw KlatkaError("sheet") }
        for (i, (img, s)) in f.enumerated() {
            let x = g + (i % columns) * (w + g), y = c.height - (i / columns + 1) * (h + g)
            if let img { c.draw(img, in: CGRect(x: x, y: y, width: w, height: h)) }
            let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Menlo-Bold" as CFString, 15, nil), NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 0.3, alpha: 1)]))
            c.setShadow(offset: .zero, blur: 4, color: CGColor(gray: 0, alpha: 1))
            c.textPosition = CGPoint(x: x + 6, y: y + h - 20); CTLineDraw(l, c)
        }
        try ImageIOHelper.jpeg(c.makeImage()!, 0.82).write(to: u)
    }
}
