import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageIOHelper {
    /// Decodes upright at no more than `maxPixel`. `orientation` overrides the file's own tag (RAW previews carry none).
    public static func load(_ url: URL, maxPixel: Int, orientation: Int? = nil) -> CGImage? {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return load(s, maxPixel: maxPixel, orientation: orientation)
    }
    public static func load(_ s: CGImageSource, maxPixel: Int, orientation: Int?) -> CGImage? {
        let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                                  kCGImageSourceCreateThumbnailWithTransform: orientation == nil, kCGImageSourceShouldCacheImmediately: true]
        guard let img = CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary) else { return nil }
        guard let ori = orientation, ori > 1 else { return img }
        return rotate(img, ori)
    }
    static func rotate(_ img: CGImage, _ ori: Int) -> CGImage? {
        let w = img.width, h = img.height, swap = ori >= 5
        let W = swap ? h : w, H = swap ? w : h
        guard let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: img.colorSpace?.model == .rgb ? img.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let fw = CGFloat(W), fh = CGFloat(H)
        switch ori {
        case 3: c.translateBy(x: fw, y: fh); c.rotate(by: .pi)
        case 6: c.translateBy(x: 0, y: fh); c.rotate(by: -.pi / 2)
        case 8: c.translateBy(x: fw, y: 0); c.rotate(by: .pi / 2)
        default: break
        }
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()
    }
    static func shrink(_ d: Data, to px: Int, orientation: Int?) throws -> Data {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil), let i = load(s, maxPixel: px, orientation: orientation) else { throw KlatkaError("NAS: unreadable picture") }
        return try jpeg(i, 0.86)
    }
    public static func jpeg(_ i: CGImage, _ q: Double) throws -> Data {
        let out = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { throw KlatkaError("jpeg") }
        CGImageDestinationAddImage(d, i, [kCGImageDestinationLossyCompressionQuality: q] as CFDictionary)
        CGImageDestinationFinalize(d)
        return out as Data
    }
    /// Orientation to apply when showing `Fetch.mid` / `Fetch.big` output for this item.
    public static func previewOrientation(_ m: MediaItem) -> Int? { m.isRaw ? m.orientation : nil }
}
