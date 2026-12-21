import Foundation
import struct ListenKit.Article
import SwiftSoup

/// A post on X. A post that mostly shares a link brings in the linked article instead.
enum Post {
    /// FxTwitter's answer. X's own embed feed (cdn.syndication.twimg.com) started refusing every request in December 2026.
    private struct Reply: Decodable {
        let tweet: Tweet?
    }

    private struct Tweet: Decodable {
        struct Author: Decodable { let name: String; let avatar_url: String? }
        struct Facet: Decodable { let type: String; let replacement: String? }
        struct RawText: Decodable { let facets: [Facet]? }
        struct Media: Decodable {
            struct Photo: Decodable { let url: URL? }
            struct Video: Decodable { let thumbnail_url: URL? }
            let photos: [Photo]?
            let videos: [Video]?
        }
        struct LongArticle: Decodable {
            struct Cover: Decodable { struct Info: Decodable { let original_img_url: URL? }; let media_info: Info? }
            struct Content: Decodable { struct Block: Decodable { let type: String; let text: String }; let blocks: [Block] }
            let title: String?
            let preview_text: String?
            let cover_media: Cover?
            let content: Content?
        }
        struct Quoted: Decodable { let text: String; let author: Author; let raw_text: RawText? }
        let text: String
        let author: Author
        let raw_text: RawText?
        let created_timestamp: TimeInterval?
        let media: Media?
        let article: LongArticle?
        let quote: Quoted?
    }

    /// X's oEmbed, for when FxTwitter is down. It has the post's text and author, nothing more.
    private struct Embed: Decodable { let author_name: String; let html: String }

    /// The post's own address. Long articles can also be shared as x.com/name/article/id, with the same id.
    static func link(in url: URL) -> URL? {
        let host = ArticleImporter.host(of: url).lowercased()
        guard ["x.com", "twitter.com", "mobile.twitter.com", "mobile.x.com"].contains(host) else { return nil }
        let parts = url.path().split(separator: "/")
        guard parts.count >= 3, let i = parts.firstIndex(where: { ["status", "statuses", "article"].contains($0) }), i + 1 < parts.count,
              parts[i] != "article" || parts[0] != "i", parts[i + 1].allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://x.com/\(parts[0])/status/\(parts[i + 1])")
    }

    static func load(_ url: URL) async throws -> ImportedArticle {
        let (data, reached) = await answer(URL(string: "https://api.fxtwitter.com/status/\(url.lastPathComponent)")!)
        if let data, let post = (try? JSONDecoder().decode(Reply.self, from: data))?.tweet {
            return try await read(post, url: url)
        }
        if let embedded = await embed(url) { return embedded }
        // FxTwitter answers a post that is gone with a page instead of JSON.
        throw reached ? ImportError.missingPost : ImportError.postsUnavailable
    }

    private static func read(_ post: Tweet, url: URL) async throws -> ImportedArticle {
        let shared = links(post.raw_text)
        let said = plain(post.text, shared)
        let outside = shared.first { !["x.com", "twitter.com"].contains(ArticleImporter.host(of: $0)) }
        if let outside, post.article == nil, said.split(separator: " ").count < 60, let linked = try? await ArticleImporter.load(outside) { return linked }

        var blocks: [Article.Block]
        if let long = post.article {
            blocks = (long.content?.blocks ?? []).compactMap { block in
                let text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard block.type != "atomic", !text.isEmpty else { return nil }
                return .init(type: block.type.hasPrefix("header") ? .heading : .para, text: text)
            }
            if blocks.isEmpty { blocks = paragraphs(long.preview_text ?? said) }
        } else {
            blocks = paragraphs(said)
        }
        if let quoted = post.quote {
            blocks.append(.init(type: .para, text: "Quoting \(quoted.author.name):"))
            blocks += paragraphs(plain(quoted.text, links(quoted.raw_text)))
        }
        guard !blocks.isEmpty else { throw ImportError.noText }
        let image = post.article?.cover_media?.media_info?.original_img_url ?? post.media?.photos?.first?.url
            ?? post.media?.videos?.first?.thumbnail_url
            ?? post.author.avatar_url.flatMap { URL(string: $0.replacing("_200x200.", with: "_400x400.")) }
        return ImportedArticle(
            url: url, article: Article(title: post.article?.title?.trimmingCharacters(in: .whitespaces).nonEmpty ?? "\(post.author.name) on X", blocks: blocks),
            author: post.author.name, site: "X", excerpt: blocks.first?.text,
            publishedAt: post.created_timestamp.map { Date(timeIntervalSince1970: $0) }, imageURL: image)
    }

    private static func embed(_ url: URL) async -> ImportedArticle? {
        var c = URLComponents(string: "https://publish.twitter.com/oembed")!
        c.queryItems = [.init(name: "url", value: url.absoluteString), .init(name: "omit_script", value: "true")]
        guard let data = await answer(c.url!).data, let embed = try? JSONDecoder().decode(Embed.self, from: data),
              let text = try? SwiftSoup.parse(embed.html).select("blockquote p").first()?.text() else { return nil }
        let blocks = paragraphs(plain(text, []))
        guard !blocks.isEmpty else { return nil }
        return ImportedArticle(
            url: url, article: Article(title: "\(embed.author_name) on X", blocks: blocks),
            author: embed.author_name, site: "X", excerpt: blocks.first?.text, publishedAt: nil, imageURL: nil)
    }

    /// The body of a successful answer, and whether the server answered for the post at all.
    private static func answer(_ url: URL) async -> (data: Data?, reached: Bool) {
        guard let (data, response) = try? await ArticleImporter.session.data(for: ArticleImporter.request(url)),
              let status = (response as? HTTPURLResponse)?.statusCode else { return (nil, false) }
        return (200..<300).contains(status) ? (data, true) : (nil, status == 404)
    }

    private static func links(_ raw: Tweet.RawText?) -> [URL] {
        (raw?.facets ?? []).filter { $0.type == "url" }.compactMap { $0.replacement.flatMap(URL.init(string:)) }
    }

    /// The text without its links, which FxTwitter has already expanded.
    private static func plain(_ text: String, _ links: [URL]) -> String {
        links.reduce(text) { $0.replacing($1.absoluteString, with: "") }
            .replacing(/https:\/\/t\.co\/\w+/, with: "")
            .replacing("&amp;", with: "&").replacing("&lt;", with: "<").replacing("&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func paragraphs(_ text: String) -> [Article.Block] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { .init(type: .para, text: $0) }
    }
}
