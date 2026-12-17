import CoreGraphics
import Foundation
import PDFKit
import Vision
import struct ListenKit.Article

#if canImport(UIKit)
import UIKit
private typealias PlatformFont = UIFont
#else
import AppKit
private typealias PlatformFont = NSFont
#endif

/// Reads a PDF into an article: its text where it has some, and text recognized on the device where a page is a scan.
public enum PDFImport {
    /// Recognizing text takes about a second a page, so a long scanned book stops here.
    static let mostScannedPages = 120
    /// A page with fewer letters than this is probably a scan, or a picture with a caption.
    private static let scanLetters = 40

    /// A PDF from AirDrop, Files or another app.
    public static func load(file: URL, name: String? = nil) async throws -> ImportedArticle {
        guard let document = PDFDocument(url: file) else { throw ImportError.notAPDF }
        return try await load(document, url: file, name: name ?? file.lastPathComponent)
    }

    /// A PDF downloaded from the web.
    public static func load(_ data: Data, url: URL) async throws -> ImportedArticle {
        guard let document = PDFDocument(data: data) else { throw ImportError.notAPDF }
        let name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        return try await load(document, url: url, name: name.lowercased().hasSuffix(".pdf") ? name : nil)
    }

    private static func load(_ document: PDFDocument, url: URL, name: String?) async throws -> ImportedArticle {
        if document.isLocked, !document.unlock(withPassword: "") { throw ImportError.lockedPDF }
        var pages: [[PDFText.Line]] = []
        var scanned = 0
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { continue }
            var lines = lines(in: page)
            if letters(in: lines) < scanLetters, scanned < mostScannedPages, let (image, scale) = render(page) {
                scanned += 1
                let read = (try? await recognize(image, scale: scale)) ?? []
                if letters(in: read) > letters(in: lines) { lines = read }
            }
            pages.append(lines)
        }
        var blocks = PDFText.blocks(pages)
        guard blocks.contains(where: { $0.type == .para }) else { throw ImportError.noTextInPDF }

        let info = document.documentAttributes ?? [:]
        let title = PDFText.title(metadata: info[PDFDocumentAttribute.titleAttribute] as? String, blocks: blocks, fileName: name)
        // The title is read first anyway.
        if let first = blocks.prefix(3).firstIndex(where: { same($0.text, title) }) { blocks.remove(at: first) }
        let author = (info[PDFDocumentAttribute.authorAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty.flatMap { $0.count <= 80 ? $0 : nil }
        let excerpt = blocks.first { $0.type == .para }.map { String($0.text.prefix(300)) }
        return ImportedArticle(url: url, article: Article(title: title, blocks: blocks), author: author,
                               site: url.isFileURL ? "PDF" : ArticleImporter.host(of: url), excerpt: excerpt)
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        let key = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        return key(a) == key(b)
    }

    private static func letters(in lines: [PDFText.Line]) -> Int {
        lines.reduce(0) { $0 + $1.text.filter(\.isLetter).count }
    }

    // MARK: - Text in the file

    /// Each line with the font size most of it is set in.
    static func lines(in page: PDFPage) -> [PDFText.Line] {
        guard let text = page.attributedString, text.length > 0 else {
            return (page.string ?? "").split(whereSeparator: \.isNewline).map { PDFText.Line(String($0)) }
        }
        let whole = text.string as NSString
        var out: [PDFText.Line] = []
        var location = 0
        while location < whole.length {
            var end = 0
            var contentsEnd = 0
            whole.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let range = NSRange(location: location, length: contentsEnd - location)
            var sizes: [Double: Int] = [:]
            var i = range.location
            while i < NSMaxRange(range) {
                var run = NSRange()
                let font = text.attribute(.font, at: i, longestEffectiveRange: &run, in: range) as? PlatformFont
                guard run.length > 0 else { break }
                if let font { sizes[Double(font.pointSize), default: 0] += run.length }
                i = NSMaxRange(run)
            }
            out.append(PDFText.Line(whole.substring(with: range), size: sizes.max { $0.value < $1.value }?.key ?? 0))
            guard end > location else { break }
            location = end
        }
        return out
    }

    // MARK: - Scanned pages

    /// The page as a grayscale picture about 2,000 pixels tall, and how many pixels make a point.
    private static func render(_ page: PDFPage) -> (CGImage, Double)? {
        let bounds = page.bounds(for: .cropBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = min(4, 2200 / max(bounds.width, bounds.height))
        let width = Int(bounds.width * scale), height = Int(bounds.height * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        return context.makeImage().map { ($0, Double(scale)) }
    }

    private static func recognize(_ image: CGImage, scale: Double) async throws -> [PDFText.Line] {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let found = try await request.perform(on: image)
        return found.compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            // A line's box is a little taller than its font size, which is close enough to spot headings.
            return PDFText.Line(text, size: Double(observation.boundingBox.height) * Double(image.height) / scale)
        }
    }
}
