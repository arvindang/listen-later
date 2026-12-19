import Foundation
import struct ListenKit.Article
import SwiftReadability
import SwiftSoup

public struct ImportedArticle: Sendable {
    /// Where the text came from. Differs from the saved link when a post pointed at an article.
    public var url: URL
    public var article: Article
    public var author: String?
    public var site: String
    public var excerpt: String?
    public var publishedAt: Date?
    public var imageURL: URL?
    public var wordCount: Int { article.blocks.reduce(0) { $0 + $1.text.split(separator: " ").count } }
}

public enum ImportError: LocalizedError, Equatable {
    case notAPage, unreachable(Int?), noText, missingPost, postsUnavailable, notAPDF, lockedPDF, noTextInPDF

    public var errorDescription: String? {
        switch self {
        case .notAPage: "This link isn’t a web page."
        case .unreachable(let code?): "The site refused to open the page (error \(code))."
        case .unreachable(nil): "The page couldn’t be reached."
        case .noText: "No article text was found on this page."
        case .missingPost: "This post is private, deleted or hidden from people who aren’t signed in."
        case .postsUnavailable: "X posts can’t be loaded right now. Try again later."
        case .notAPDF: "This file isn’t a PDF Readio can open."
        case .lockedPDF: "This PDF is protected with a password."
        case .noTextInPDF: "No text was found in this PDF."
        }
    }
}

public enum ArticleImporter {
    private static let enoughWords = 150
    private static let largestPage = 8_000_000
    private static let largestPDF = 80_000_000
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.timeoutIntervalForResource = 30
        return URLSession(configuration: c)
    }()
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 26_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"

    /// Tries the page Safari handed over, then a plain fetch, then a hidden web page that runs the site's scripts.
    public static func load(_ url: URL, html: String? = nil) async throws -> ImportedArticle {
        if let post = Post.link(in: url) { return try await Post.load(post) }

        var best: ImportedArticle?
        func keep(_ html: String, from url: URL) -> Bool {
            guard let found = parse(html, url: url) else { return false }
            if found.wordCount > best?.wordCount ?? 0 { best = found }
            return found.wordCount >= enoughWords
        }
        if let html, keep(html, from: url) { return best! }

        var failure = ImportError.noText
        do {
            switch try await download(url) {
            case .html(let text, let final):
                if keep(text, from: final) { return best! }
            case .pdf(let data, let final):
                return try await PDFImport.load(data, url: final)
            }
        } catch let error as ImportError where [.notAPage, .notAPDF, .lockedPDF, .noTextInPDF].contains(error) {
            throw error
        } catch {
            try Task.checkCancellation()
            failure = error as? ImportError ?? .unreachable(nil)
        }
        if let (text, final) = try? await RenderedPage.html(url), keep(text, from: final) { return best! }
        try Task.checkCancellation()
        guard let best, best.wordCount >= 40 else { throw failure }
        return best
    }

    public static func data(_ url: URL) async -> Data? {
        guard let (data, response) = try? await session.data(for: request(url)), (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return r
    }

    static func fetch(_ url: URL) async throws -> (String, URL) {
        guard case .html(let text, let final) = try await download(url) else { throw ImportError.notAPage }
        return (text, final)
    }

    enum Download { case html(String, URL), pdf(Data, URL) }

    static func download(_ url: URL) async throws -> Download {
        let (data, response) = try await session.data(for: request(url))
        guard let http = response as? HTTPURLResponse else { throw ImportError.unreachable(nil) }
        guard (200..<300).contains(http.statusCode) else { throw ImportError.unreachable(http.statusCode) }
        // Some servers send PDFs as plain downloads, but every PDF starts the same way.
        if http.mimeType == "application/pdf" || data.starts(with: Data("%PDF-".utf8)) {
            guard data.count < largestPDF else { throw ImportError.notAPage }
            return .pdf(data, http.url ?? url)
        }
        guard http.mimeType?.contains("html") ?? true, data.count < largestPage else { throw ImportError.notAPage }
        let named = http.textEncodingName.map { CFStringConvertIANACharSetNameToEncoding($0 as CFString) }
        let encoding = named.flatMap { $0 == kCFStringEncodingInvalidId ? nil : String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding($0)) }
        guard let text = encoding.flatMap({ String(data: data, encoding: $0) }) ?? String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .windowsCP1252) else { throw ImportError.notAPage }
        return .html(text, http.url ?? url)
    }

    // MARK: - Parsing

    static func parse(_ html: String, url: URL) -> ImportedArticle? {
        guard let page = try? SwiftSoup.parse(html, url.absoluteString) else { return nil }
        let meta = Meta(page)
        guard let found = try? Readability(html: html, url: url).parse(serializer: { blocks(in: $0) }) else { return nil }
        let site = meta["og:site_name"] ?? found.siteName.flatMap(\.nonEmpty) ?? host(of: url)
        let title = tidy(meta["og:title"] ?? found.title?.nonEmpty ?? meta.title ?? site, site: site)
        let author = author(meta["author"] ?? found.byline)
        let blocks = readable(found.content, title: title, author: author)
        guard !blocks.isEmpty else { return nil }
        return ImportedArticle(
            url: meta.canonical(for: url) ?? url, article: Article(title: title, blocks: blocks), author: author,
            site: site, excerpt: (meta["og:description"] ?? meta["description"] ?? found.excerpt)?.nonEmpty,
            publishedAt: (meta["article:published_time"] ?? found.publishedTime).flatMap(date), imageURL: meta.image(for: url))
    }

    private static let headings: Set = ["h1", "h2", "h3", "h4", "h5", "h6"]
    private static let silent: Set = [
        "pre", "table", "figure", "figcaption", "script", "style", "noscript", "button", "form", "svg", "iframe", "video", "audio", "nav", "aside", "sup",
    ]
    private static let containers: Set = [
        "div", "section", "article", "main", "ul", "ol", "li", "blockquote", "p", "dl", "dd", "dt", "header", "footer", "center",
        "h1", "h2", "h3", "h4", "h5", "h6", "pre", "table", "figure", "aside",
    ]

    static func blocks(in root: Element) -> [Article.Block] {
        var out: [Article.Block] = []
        var line = ""
        func flush(_ kind: Article.Block.Kind = .para) {
            let text = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            line = ""
            guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return }
            out.append(.init(type: kind, text: text))
        }
        func walk(_ node: Node) {
            if let text = node as? TextNode { line += text.getWholeText(); return }
            guard let element = node as? Element else { return }
            let tag = element.tagName().lowercased()
            if tag == "br" { line += " "; return }
            if element.id().hasPrefix("cite_note") { return }
            if silent.contains(tag) {
                // Footnote marks go, but "10<sup>th</sup>" stays.
                if tag == "sup", let text = try? element.text(), text.allSatisfy(\.isLetter) { line += text }
                return
            }
            guard containers.contains(tag) else { element.getChildNodes().forEach(walk); return }
            flush()
            element.getChildNodes().forEach(walk)
            flush(headings.contains(tag) ? .heading : .para)
        }
        walk(root)
        flush()
        return out
    }

    private static let endings: Set = ["references", "notes", "footnotes", "see also", "external links", "further reading", "bibliography", "citations", "sources"]

    /// Takes out what nobody wants read aloud: photo credits, reading times, sign-up lines, footnote marks and reference lists.
    private static func readable(_ blocks: [Article.Block], title: String, author: String?) -> [Article.Block] {
        var out: [Article.Block] = []
        var seen = Set<String>()
        for (i, block) in blocks.enumerated() {
            if block.type == .heading, i > blocks.count / 3, endings.contains(block.text.lowercased()) { break }
            let text = block.text.replacing(#/\[(?:\d+|[a-z]|edit|citation needed)\]/#, with: "")
                .replacing(/\s?\(opens in (?:a )?new (?:window|tab)\)/.ignoresCase(), with: "")
                .trimmingCharacters(in: .whitespaces)
            guard text.contains(where: \.isLetter), !text.hasPrefix("↑"), !isClutter(text) else { continue }
            if out.count < 3, similar(text, title) || author.map({ similar(text, $0) || similar(text, "by " + $0) }) == true { continue }
            if i > blocks.count / 2, let author, text.hasPrefix(author + " is a") { continue }
            guard text.count < 25 || seen.insert(text).inserted else { continue }
            out.append(.init(type: block.type, text: text))
        }
        while out.last?.type == .heading { out.removeLast() }
        return out
    }

    private static func isClutter(_ text: String) -> Bool {
        guard text.count < 220 else { return false }
        return text.contains(/^(?:photograph|photo|image|illustration|credit|video)(?: by| credit)?s?\s?:/.ignoresCase())
            || text.contains(/^(?:advertisement|share|save|listen|comments?|subscribe|sign up|already subscribed\?|read more|related:?|follow)$/.ignoresCase())
            || text.contains(/^\d+ min(?:ute)?s? read$/.ignoresCase())
            || text.contains(/^follow topics and authors|^is an? .{0,80}(?:writer|reporter|editor)|^subscribe to .{0,60}(?:access|newsletter)|^sign up (?:for|to)\s/.ignoresCase())
            || text.contains(/^(?:updated |published )?[A-Z][a-z]{2,8}\.? \d{1,2}, \d{4}(?:,? (?:at )?\d{1,2}:\d\d.{0,12})?$/.ignoresCase())
    }

    /// Drops " | Site Name" from the end of a title.
    private static func tidy(_ title: String, site: String) -> String {
        for separator in [" | ", " - ", " – ", " — ", " · "] {
            guard let r = title.range(of: separator, options: .backwards) else { continue }
            let tail = title[r.upperBound...]
            if similar(String(tail), site) || (separator == " | " && tail.split(separator: " ").count <= 4) {
                return title[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
            }
        }
        return title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func similar(_ a: String, _ b: String) -> Bool {
        let key = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
        return key(a) == key(b)
    }

    private static func author(_ byline: String?) -> String? {
        guard var name = byline?.split(whereSeparator: \.isWhitespace).joined(separator: " "), !name.hasPrefix("http") else { return nil }
        if name.lowercased().hasPrefix("by ") { name = String(name.dropFirst(3)) }
        name = name.replacing(/[\s,·|]*(?:(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.? \d{1,2},? \d{4}|\d{1,2} [A-Z][a-z]+ \d{4}).*$/, with: "")
        return name.count <= 80 ? name.nonEmpty : nil
    }

    static func host(of url: URL) -> String {
        let host = url.host() ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func date(_ text: String) -> Date? {
        (try? Date(text, strategy: .iso8601)) ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(String(text.prefix(10)), strategy: Date.ISO8601FormatStyle().year().month().day()))
    }
}

private struct Meta {
    let values: [String: String]
    let title: String?
    private let link: String?

    init(_ page: Document) {
        var all: [String: String] = [:]
        for tag in (try? page.select("meta[content]").array()) ?? [] {
            let name = ((try? tag.attr("property")) ?? "").nonEmpty ?? (try? tag.attr("name")) ?? ""
            let key = name.lowercased()
            if all[key] == nil, let content = try? tag.attr("content").trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty { all[key] = content }
        }
        values = all
        title = try? page.title().nonEmpty
        link = try? page.select("link[rel=canonical]").first()?.attr("href").nonEmpty
    }

    subscript(_ key: String) -> String? { values[key] }

    /// Some sites point every page at their home page, so only accept one on the same site with a path.
    func canonical(for url: URL) -> URL? {
        guard let link, let found = URL(string: link, relativeTo: url)?.absoluteURL, found.scheme?.hasPrefix("http") == true,
              ArticleImporter.host(of: found) == ArticleImporter.host(of: url), found.path().count > 1 else { return nil }
        return found
    }

    func image(for url: URL) -> URL? {
        (self["og:image"] ?? self["og:image:url"] ?? self["twitter:image"]).flatMap { URL(string: $0, relativeTo: url)?.absoluteURL }
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
