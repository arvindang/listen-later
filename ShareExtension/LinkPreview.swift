import ImageIO
import LinkPresentation
import UIKit
import UniformTypeIdentifiers

/// Looks only: a small picture, and a better title when the other app gave us none.
enum LinkPreview {
    private static let pixels = 240
    private static let maxBytes = 12_000_000

    @concurrent static func image(at url: URL) async -> UIImage? {
        var secure = URLComponents(url: url, resolvingAgainstBaseURL: true)
        secure?.scheme = "https"
        guard let url = secure?.url else { return nil }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (file, response) = try? await session.download(for: URLRequest(url: url, timeoutInterval: 8)) else { return nil }
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return thumbnail(file)
    }

    @MainActor static func details(for url: URL) -> AsyncStream<(title: String?, image: UIImage?)> {
        let (stream, answer) = AsyncStream.makeStream(of: (title: String?, image: UIImage?).self)
        let provider = LPMetadataProvider()
        provider.timeout = 8
        provider.startFetchingMetadata(for: url) { @Sendable metadata, _ in
            guard let metadata else { return answer.finish() }
            answer.yield((metadata.title, nil))
            guard let image = metadata.imageProvider else { return answer.finish() }
            image.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { @Sendable file, _ in
                if let picture = file.flatMap(thumbnail) { answer.yield((nil, picture)) }
                answer.finish()
            }
        }
        return stream
    }

    /// Reads the picture at a small size; opening a big one in full could get the extension killed.
    private static func thumbnail(_ file: URL) -> UIImage? {
        guard let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= maxBytes,
              let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width * height <= 16_000_000 else { return nil }
        // The limit is on the longer side, and the card crops to a square.
        let longest = min(pixels * max(width, height) / max(1, min(width, height)), pixels * 3)
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longest,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options).map { UIImage(cgImage: $0) }
    }
}
