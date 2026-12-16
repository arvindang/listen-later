import CoreGraphics
import Foundation
import ImageIO
import UIKit

/// A lead image, shrunk for storage, with its main colour.
struct Picture: Sendable {
    let data: Data
    let hue: Double?

    @concurrent
    static func make(from data: Data) async -> Picture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = shrink(source, to: 900), image.width >= 120, image.height >= 120,
              let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.8) else { return nil }
        return Picture(data: jpeg, hue: shrink(source, to: 32).flatMap(hue))
    }

    private static func shrink(_ source: CGImageSource, to size: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: size,
        ] as CFDictionary)
    }

    /// The most common hue, counting vivid pixels more. Nil for a grey image.
    private static func hue(_ image: CGImage) -> Double? {
        let w = image.width, h = image.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        guard let context = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var bins = [Double](repeating: 0, count: 24)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let (r, g, b) = (Double(pixels[i]) / 255, Double(pixels[i + 1]) / 255, Double(pixels[i + 2]) / 255)
            let top = max(r, g, b), range = top - min(r, g, b)
            guard range > 0.12 else { continue }
            let sector = top == r ? (g - b) / range : top == g ? 2 + (b - r) / range : 4 + (r - g) / range
            bins[Int((sector / 6 + 1).truncatingRemainder(dividingBy: 1) * 24) % 24] += range
        }
        guard let best = bins.indices.max(by: { bins[$0] < bins[$1] }), bins[best] > Double(w * h) * 0.01 else { return nil }
        return (Double(best) + 0.5) / 24
    }
}
