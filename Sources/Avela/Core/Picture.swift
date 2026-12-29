import AppKit

/// The last picture of the screen, to find out what a note would lie on.
struct Picture {
    private let image: CGImage

    init?(_ shot: Shot) {
        guard let source = CGImageSourceCreateWithData(shot.jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        self.image = image
    }

    /// The color of a part, given in fractions from the top left, as #rrggbb.
    /// Nil where there is something to see.
    func plain(_ part: CGRect) -> String? {
        let whole = CGRect(x: 0, y: 0, width: 1, height: 1), part = part.intersection(whole)
        guard part.width > 0.005, part.height > 0.005 else { return nil }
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
