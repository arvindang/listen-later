import Foundation
import SwiftSoup

/// Streaming RSS 2.0, RSS 1.0/RDF, Atom and OPML reader. Retains only the current item's fields.
final class FeedXML: NSObject, XMLParserDelegate {
    private(set) var subscriptions: [URL] = []
    private(set) var title: String?
    private(set) var site: URL?
    private(set) var entries: [FeedEntry] = []
    private var seenURLs = Set<URL>()
    private var seenIDs = Set<String>()
    private var channel = false
    private var error: FeedError?
    private var remaining = FeedClient.maxBytes
    private var frames: [Field] = []
    private var item: Item?
    private var itemDepth = 0
    private var document: URL?
    private var atom = false

    static func read(_ data: Data, from url: URL?) throws -> FeedXML {
        let reader = FeedXML()
        reader.document = url
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let success = parser.parse()
        if let error = reader.error { throw error }
        try Task.checkCancellation()
        guard success, parser.parserError == nil, reader.frames.isEmpty, url == nil || reader.channel else {
            throw url == nil ? FeedError.invalidOPML : FeedError.noFeed
        }
        return reader
    }

    private struct Field {
        let tag: String
        let attributes: [String: String]
        let base: URL?
        var text = ""

        var value: String? { text.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty }
        var link: URL? {
            let rel = attributes["rel"]?.lowercased() ?? "alternate"
            let type = attributes["type"]?.lowercased()
            guard rel == "alternate", type == nil || type == "text/html" || type == "application/xhtml+xml" else { return nil }
            return FeedClient.webURL(attributes["href"] ?? value, relativeTo: base)
        }
    }

    private func reject(_ parser: XMLParser, _ reason: FeedError) {
        error = reason
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        reject(parser, document == nil ? .invalidOPML : .noFeed)
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?,
                attributes attrs: [String: String] = [:]) {
        guard !Task.isCancelled else { parser.abortParsing(); return }
        guard frames.count < 64 else { return reject(parser, .tooLarge) }
        var tag = elementName.lowercased()
        if tag.hasPrefix("atom:") { tag.removeFirst(5) }
        let parent = frames.last?.tag
        let inherited = frames.last?.base ?? document
        let base = FeedClient.webURL(attrs["xml:base"], relativeTo: inherited) ?? inherited
        frames.append(Field(tag: tag, attributes: attrs, base: base))
        if document == nil {
            if parent == nil, tag != "opml" { return reject(parser, .invalidOPML) }
            if tag == "outline", let url = FeedClient.webURL(attrs["xmlUrl"] ?? attrs["xmlurl"] ?? attrs["xmlURL"]),
               seenURLs.insert(url).inserted {
                guard subscriptions.count < 500 else { return reject(parser, .tooManyFeeds) }
                subscriptions.append(url)
            }
            return
        }
        if parent == nil {
            guard ["rss", "rdf:rdf", "feed"].contains(tag) else { return reject(parser, .noFeed) }
            atom = tag == "feed"
            channel = atom
        } else if tag == "channel", frames.count == 2 {
            channel = true
        } else if item == nil, (atom && parent == "feed" && tag == "entry") ||
                    (!atom && (parent == "channel" || parent == "rdf:rdf") && tag == "item") {
            item = Item()
            itemDepth = frames.count
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        remaining -= string.utf8.count
        guard remaining >= 0 else { return reject(parser, .tooLarge) }
        guard document != nil, !frames.isEmpty else { return }
        frames[frames.count - 1].text += string
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        self.parser(parser, foundCharacters: String(decoding: data, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        guard let field = frames.popLast(), document != nil else { return }
        let parent = frames.last?.tag
        if item != nil {
            if frames.count < itemDepth {
                if entries.count < 200, let entry = item?.entry(), !seenIDs.contains(entry.id), !seenURLs.contains(entry.url) {
                    entries.append(entry)
                    seenIDs.insert(entry.id)
                    seenURLs.insert(entry.url)
                }
                item = nil
            } else if frames.count == itemDepth {
                item?.accept(field, atom: atom)
            } else if field.tag == "name", parent == "author" {
                if item?.author == nil { item?.author = field.value }
            } else if parent == "media:group" {
                item?.accept(field, atom: atom)
            } else {
                // Retain paragraph breaks in inline Atom XHTML without retaining arbitrary tag attributes.
                let block = ["p", "div", "li", "h2", "h3"].contains(field.tag)
                frames[frames.count - 1].text += block ? "<\(field.tag)>\(field.text)</\(field.tag)>" : field.text
            }
        } else if parent == "feed" || parent == "channel" {
            if field.tag == "title", title == nil { title = field.value.flatMap(Self.plain).map { String($0.prefix(500)) } }
            if field.tag == "link", site == nil { site = field.link }
        }
    }

    private struct Item {
        var identifier: String?
        var link: URL?
        var permalink: URL?
        var title: String?
        var author: String?
        var published: String?
        var updated: String?
        var summary: String?
        var content: String?
        var image: URL?

        mutating func accept(_ field: Field, atom: Bool) {
            let attrs = field.attributes
            let value = field.value
            switch field.tag {
            case "id", "guid":
                if let value, value.utf8.count <= 4096 { identifier = value }
                if attrs["isPermaLink"]?.lowercased() != "false" { permalink = FeedClient.webURL(value) }
            case "link": link = link ?? field.link
            case "title": title = value.flatMap(FeedXML.plain)
            case "author", "dc:creator": author = author ?? value
            case "published", "pubdate", "dc:date": published = value
            case "updated": updated = value
            case "description", "summary": summary = value
            case "content:encoded": content = value
            case "content" where atom:
                if ["text", "html", "xhtml", "text/html", "text/plain"].contains(attrs["type"] ?? "text") {
                    content = value
                }
            case "media:thumbnail", "media:content", "enclosure":
                if field.tag == "media:thumbnail" || attrs["medium"] == "image" || attrs["type"]?.hasPrefix("image/") == true {
                    image = image ?? FeedClient.webURL(attrs["url"], relativeTo: field.base)
                }
            default: break
            }
        }

        func entry() -> FeedEntry? {
            guard let url = link ?? permalink else { return nil }
            let title = String((title ?? ArticleImporter.host(of: url)).prefix(500))
            let html = (content ?? summary).map { body in
                let escapedTitle = title.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
                return "<html><head><title>\(escapedTitle)</title></head><body><article>\(body)</article></body></html>"
            }
            let excerpt = (summary ?? content).flatMap(FeedXML.plain).map { String($0.prefix(400)) }
            return FeedEntry(id: identifier ?? url.absoluteString, url: url, title: title, author: author,
                             publishedAt: (published ?? updated).flatMap(FeedXML.date), excerpt: excerpt,
                             html: html, hasContent: content != nil, imageURL: image)
        }
    }

    private static func plain(_ text: String) -> String? {
        if text.contains("<") || text.contains("&") {
            return try? SwiftSoup.parseBodyFragment(text).text().nonEmpty
        }
        return text
    }

    private static func date(_ value: String) -> Date? {
        if let date = ArticleImporter.date(value) { return date }
        // RFC 822 dates, with or without day of week and seconds.
        let raw = String(value.split(separator: ",").last ?? "").trimmingCharacters(in: .whitespaces)
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = raw.count(where: { $0 == ":" }) >= 2 ? "d MMM yyyy HH:mm:ss z" : "d MMM yyyy HH:mm z"
        return format.date(from: raw)
    }
}
