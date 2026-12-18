import CoreGraphics
import CoreText
import Foundation
import ListenKit
import Testing
@testable import ArticleImport

struct PDFTests {
    private typealias Line = PDFText.Line

    @Test func paragraphsHeadingsAndHyphens() {
        let page: [Line] = [
            Line("Why Rivers Bend", size: 20),
            Line("A river never runs straight for long. Water on the outside of a", size: 10),
            Line("bend flows faster and wears the bank away, while slower water on", size: 10),
            Line("the inside drops sand. Over years the bend grows into a wide inter-", size: 10),
            Line("national landmark.", size: 10),
            Line("The next paragraph starts here and also runs to a full line width", size: 10),
            Line("before it ends.", size: 10),
            Line("How fast it happens", size: 14),
            Line("• Slowly, over decades.", size: 10),
            Line("• Faster after a flood.", size: 10),
        ]
        let blocks = PDFText.blocks([page])
        #expect(blocks.map(\.type) == [.heading, .para, .para, .heading, .para, .para])
        #expect(blocks[1].text.hasSuffix("grows into a wide international landmark."))
        #expect(blocks[1].text.contains("of a bend flows"))
        #expect(blocks[4].text == "Slowly, over decades.")
    }

    @Test func runningHeadersFootersAndPageNumbersGo() {
        let words = ["one", "two", "three", "four"]
        let pages: [[Line]] = (1...4).map { n in
            let word = words[n - 1]
            return [
                Line("THE QUARTERLY REVIEW"),
                Line("Chapter One"),
                Line("Text on page \(word) runs on and on, long enough to count as a full line of"),
                Line("body text that keeps going for page \(word) and has more words to say"),
                Line("about it, line after line, until the paragraph on page \(word) reaches"),
                Line("its end on page \(word)."),
                Line("Page \(n) of 4"),
            ]
        }
        let blocks = PDFText.blocks(pages)
        let all = blocks.map(\.text).joined(separator: "\n")
        #expect(!all.contains("QUARTERLY"))
        #expect(!all.contains("Chapter One"))
        #expect(!all.contains("of 4"))
        #expect(blocks.count == 4)
    }

    @Test func pageNumbers() {
        for text in ["12", "- 3 -", "Page 7", "page 2 of 10", "iv", "4 / 20", "p. 9"] { #expect(PDFText.isPageNumber(text), "\(text)") }
        for text in ["12 apples", "In 1999 we", "Introduction"] { #expect(!PDFText.isPageNumber(text), "\(text)") }
    }

    @Test func titles() {
        let blocks: [Article.Block] = [.init(type: .heading, text: "Field Notes"), .init(type: .para, text: "Text.")]
        #expect(PDFText.title(metadata: "Microsoft Word - draft3.docx", blocks: blocks, fileName: "x.pdf") == "Field Notes")
        #expect(PDFText.title(metadata: "Annual Report 2026", blocks: blocks, fileName: nil) == "Annual Report 2026")
        #expect(PDFText.title(metadata: nil, blocks: [.init(type: .para, text: "Text.")], fileName: "trip_plan.pdf") == "trip plan")
    }

    @Test func stopsAtReferences() {
        var page = [Line("Results", size: 14)]
        for n in 1...6 { page += [Line("Finding number \(n) is described in this paragraph, which ends with a full stop.", size: 10), Line("")] }
        page += [Line("References", size: 14), Line("Smith, J. (2020). A paper about rivers. Journal 4, 1–9.", size: 10)]
        let blocks = PDFText.blocks([page])
        #expect(!blocks.contains { $0.text.contains("Smith") })
        #expect(blocks.last?.type == .para)
    }

    @Test func readsAPDFFile() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "readio-\(UUID()).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        let times = ["dawn", "dusk", "noon"]
        try makePDF(at: file, pages: (1...3).map { n in [
            ("Field Guide", 9.0),
            (n == 1 ? "Listening to Birds" : "", 22),
            ("Birdsong carries further at \(times[n - 1]), when the air is cool and still and nothing", 11),
            ("else is making much noise. This is page \(times[n - 1]).", 11),
            ("\(n)", 9),
        ] })
        let found = try await PDFImport.load(file: file, name: "birds.pdf")
        #expect(found.article.title == "Listening to Birds")
        #expect(found.site == "PDF")
        #expect(found.article.blocks.count == 3)
        #expect(found.article.blocks.allSatisfy { $0.type == .para && !$0.text.contains("Field Guide") })
        #expect(found.article.blocks[2].text.hasSuffix("This is page noon."))
    }

    @Test func notAPDF() async {
        let file = FileManager.default.temporaryDirectory.appending(path: "readio-\(UUID()).pdf")
        try? Data("hello".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        await #expect(throws: ImportError.notAPDF) { try await PDFImport.load(file: file) }
    }

    /// Each page is lines of text and font size, top to bottom. Empty text leaves a gap.
    private func makePDF(at url: URL, pages: [[(String, Double)]]) throws {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for page in pages {
            context.beginPDFPage(nil)
            var y = 740.0
            for (text, size) in page {
                y -= size * 1.5
                guard !text.isEmpty else { continue }
                let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.init(kCTFontAttributeName as String): font]))
                context.textPosition = CGPoint(x: 54, y: y)
                CTLineDraw(line, context)
            }
            context.endPDFPage()
        }
        context.closePDF()
    }
}
