import Foundation
import SwiftSoup

public struct FeedDocument: Sendable {
    /// The final feed URL after discovery and HTTP redirects.
    public let url: URL
    public let title: String
    public let siteURL: URL?
    public let entries: [FeedEntry]
    public let etag: String?
    public let lastModified: String?
}

public struct FeedEntry: Sendable {
    /// Stable within this feed. Falls back to the article URL when there is no GUID or Atom ID.
    public let id: String
    public let url: URL
    public let title: String
    public let author: String?
    public let publishedAt: Date?
    public let excerpt: String?
    /// For extraction by ArticleImporter, never for loading in a web view.
    public let html: String?
    /// An explicit content element was supplied. Publishers can still truncate it.
    public let hasContent: Bool
    public let imageURL: URL?
}

public enum FeedError: LocalizedError, Equatable {
    case invalidURL, noFeed, invalidOPML, tooLarge, tooManyFeeds, http(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidURL: "Enter a web address for a feed or a website."
        case .noFeed: "No readable RSS or Atom feed was found. Try the direct feed address."
        case .invalidOPML: "Choose an OPML file containing feed addresses."
        case .tooLarge: "This file is too large to import."
        case .tooManyFeeds: "Import up to 500 feeds at a time."
        case .http(let status): "The feed server returned error \(status)."
        }
    }
}

public enum FeedClient {
    public static let maxOPMLBytes = 2_000_000
    static let maxBytes = 5_000_000

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.urlCache = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    public static func opml(_ data: Data) throws -> [URL] {
        guard data.count <= maxOPMLBytes else { throw FeedError.tooLarge }
        let result = try FeedXML.read(data, from: nil)
        guard !result.subscriptions.isEmpty else { throw FeedError.invalidOPML }
        return result.subscriptions
    }

    /// Parse feed bytes without contacting the publisher. Use the final URL to resolve relative links.
    public static func parse(_ data: Data, url: URL) throws -> FeedDocument {
        try parse(data, url: url, response: nil)
    }

    private static func parse(_ data: Data, url: URL, response: HTTPURLResponse?) throws -> FeedDocument {
        guard data.count <= maxBytes else { throw FeedError.tooLarge }
        guard let final = webURL(url.absoluteString) else { throw FeedError.invalidURL }
        let feed = try FeedXML.read(data, from: final)
        return FeedDocument(url: final, title: feed.title ?? ArticleImporter.host(of: final), siteURL: feed.site,
                            entries: feed.entries, etag: response?.value(forHTTPHeaderField: "ETag"),
                            lastModified: response?.value(forHTTPHeaderField: "Last-Modified"))
    }

    /// Returns nil when the server confirms a previously fetched document is unchanged.
    public static func load(_ url: URL, etag: String? = nil, lastModified: String? = nil) async throws -> FeedDocument? {
        try await load(url, etag: etag, lastModified: lastModified, fetch: download)
    }

    static func load(_ url: URL, etag: String? = nil, lastModified: String? = nil,
                     fetch: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)) async throws -> FeedDocument? {
        guard let start = webURL(url.absoluteString) else { throw FeedError.invalidURL }
        func read(_ url: URL, discover: Bool) async throws -> FeedDocument? {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.setValue("application/rss+xml, application/atom+xml, application/xml, text/xml, text/html;q=0.8", forHTTPHeaderField: "Accept")
            // Validators belong to the requested URL, never its discovered alternatives.
            if discover {
                request.setValue(etag, forHTTPHeaderField: "If-None-Match")
                request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
            }
            let (data, response) = try await fetch(request)
            try Task.checkCancellation()
            if response.statusCode == 304, discover, etag != nil || lastModified != nil { return nil }
            guard (200..<300).contains(response.statusCode) else { throw FeedError.http(response.statusCode) }
            guard let final = response.url else { throw FeedError.invalidURL }
            do {
                return try parse(data, url: final, response: response)
            } catch FeedError.noFeed where discover {
                // Follow advertised links only, one hop deep. Some sites list a defunct feed first.
                for link in alternatives(data, base: final).prefix(3) {
                    do { return try await read(link, discover: false) }
                    catch { try Task.checkCancellation() }
                }
                throw FeedError.noFeed
            }
        }
        return try await read(start, discover: true)
    }

    private static func download(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw FeedError.invalidURL }
        guard (200..<300).contains(http.statusCode) else { bytes.task.cancel(); return (Data(), http) }
        guard response.expectedContentLength <= maxBytes else { bytes.task.cancel(); throw FeedError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < maxBytes else { bytes.task.cancel(); throw FeedError.tooLarge }
            data.append(byte)
        }
        return (data, http)
    }

    private static func alternatives(_ data: Data, base: URL) -> [URL] {
        let html = String(decoding: data, as: UTF8.self)
        guard let page = try? SwiftSoup.parse(html, base.absoluteString),
              let links = try? page.select("link[rel][type][href]").array() else { return [] }
        var seen: Set = [base]
        return links.compactMap { link in
            guard let rel = try? link.attr("rel").lowercased(), rel.split(whereSeparator: \.isWhitespace).contains("alternate"),
                  let mime = try? link.attr("type").lowercased().components(separatedBy: ";")[0].trimmingCharacters(in: .whitespaces),
                  ["application/atom+xml", "application/rss+xml", "application/rdf+xml"].contains(mime),
                  let url = webURL(try? link.absUrl("href")), seen.insert(url).inserted else { return nil }
            return url
        }
    }

    static func webURL(_ text: String?, relativeTo base: URL? = nil) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.utf8.count <= 8192,
              let url = URL(string: text, relativeTo: base)?.absoluteURL, ["http", "https"].contains(url.scheme?.lowercased()),
              url.host()?.isEmpty == false, url.user() == nil, url.password() == nil else { return nil }
        return secure(url)
    }

    /// iOS blocks plain http, and most feeds that still list it answer on https.
    public static func secure(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "http", url.port == nil || url.port == 80,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        parts.scheme = "https"
        parts.port = nil
        return parts.url ?? url
    }
}
