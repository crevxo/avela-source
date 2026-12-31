import ImageIO
import AppKit

/// The last picture of the screen, to find out what a note would lie on.
struct Picture {
    private let jpeg: Data
    init(_ shot: Shot) { jpeg = shot.jpeg }

    // Most steps never put a note on this picture.
    private lazy var image: CGImage? = {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }()

    /// The color of a part, given in fractions from the top left, as #rrggbb.
    /// Nil where there is something to see.
    mutating func plain(_ part: CGRect) -> String? {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1), part = part.intersection(whole)
        guard part.width > 0.005, part.height > 0.005, let image else { return nil }
        let w = Double(image.width), h = Double(image.height)
        guard let cut = image.cropping(to: CGRect(x: part.minX * w, y: part.minY * h, width: part.width * w, height: part.height * h).integral) else { return nil }
        let n = 24
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(cut, in: CGRect(x: 0, y: 0, width: n, height: n))
            return true
        }
        guard drawn else { return nil }
        var color: [Int] = []
        for channel in 0..<3 {
            let values = stride(from: channel, to: pixels.count, by: 4).map { Double(pixels[$0]) }
            let mean = values.reduce(0, +) / Double(values.count)
            let spread = (values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)).squareRoot()
            guard spread < 9 else { return nil }
            color.append(Int(mean.rounded()))
        }
        return String(format: "#%02x%02x%02x", color[0], color[1], color[2])
    }
}

extension Picture {
    /// How large a picture file is shown so that all of it fits.
    static func size(_ file: URL, within room: CGSize) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              var w = (facts[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue, var h = (facts[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, w > 0, h > 0
        else { return nil }
        // Photos can lie on their side.
        if let way = (facts[kCGImagePropertyOrientation] as? NSNumber)?.intValue, way >= 5 { (w, h) = (h, w) }
        let part = min(1, room.width / w, room.height / h)
        return CGSize(width: max(60, (w * part).rounded()), height: max(40, (h * part).rounded()))
    }
    /// Small enough to be drawn at once, however large the file is.
    static func thumbnail(_ file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 900] as CFDictionary)
    }
}
