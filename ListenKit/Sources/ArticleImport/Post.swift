import Foundation
import struct ListenKit.Article
import SwiftSoup

/// A post on X. A post that mostly shares a link brings in the linked article instead.
enum Post {
    private struct Reply: Decodable {
        struct User: Decodable { let name: String; let profile_image_url_https: String? }
        struct Link: Decodable { let url: String; let expanded_url: String }
        struct Entities: Decodable { let urls: [Link]? }
        struct Photo: Decodable { let media_url_https: URL? }
        struct LongArticle: Decodable {
            struct Cover: Decodable { struct Info: Decodable { let original_img_url: URL? }; let media_info: Info? }
            let title: String?
            let preview_text: String?
            let cover_media: Cover?
        }
        struct Quoted: Decodable { let text: String; let user: User; let entities: Entities? }
        let text: String?
        let user: User?
        let created_at: String?
        let entities: Entities?
        let mediaDetails: [Photo]?
        let article: LongArticle?
        let quoted_tweet: Quoted?
        /// Present when the text has been cut short.
        struct Note: Decodable { let id: String? }
        let note_tweet: Note?
    }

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
        // The feed behind X's own embedded posts. It needs no account but isn't documented.
        let source = URL(string: "https://cdn.syndication.twimg.com/tweet-result?id=\(url.lastPathComponent)&token=a")!
        guard let data = await ArticleImporter.data(source), let post = try? JSONDecoder().decode(Reply.self, from: data),
              let text = post.text, let user = post.user else { throw ImportError.missingPost }

        let links = (post.entities?.urls ?? []).compactMap { URL(string: $0.expanded_url) }
        let said = plain(text, post.entities)
        let outside = links.first { !["x.com", "twitter.com"].contains(ArticleImporter.host(of: $0)) }
        if let outside, said.split(separator: " ").count < 60, let linked = try? await ArticleImporter.load(outside) { return linked }

        var blocks: [Article.Block] = []
        // The feed shortens long posts and articles, but the public page has them in full.
        if let long = post.article {
            blocks = await page(url, "[data-article-part=body]") { ArticleImporter.blocks(in: $0) } ?? paragraphs(long.preview_text ?? said)
        } else if post.note_tweet != nil {
            blocks = await page(url, "article [lang].whitespace-pre-wrap") { paragraphs((try? $0.text(trimAndNormaliseWhitespace: false)) ?? "") } ?? paragraphs(said)
        } else {
            blocks = paragraphs(said)
        }
        if let quoted = post.quoted_tweet {
            blocks.append(.init(type: .para, text: "Quoting \(quoted.user.name):"))
            blocks += paragraphs(plain(quoted.text, quoted.entities))
        }
        guard !blocks.isEmpty else { throw ImportError.noText }
        return ImportedArticle(
            url: url, article: Article(title: post.article?.title ?? "\(user.name) on X", blocks: blocks),
            author: user.name, site: "X", excerpt: blocks.first?.text, publishedAt: post.created_at.flatMap(ArticleImporter.date),
            imageURL: post.article?.cover_media?.media_info?.original_img_url ?? post.mediaDetails?.first?.media_url_https
                ?? user.profile_image_url_https.flatMap { URL(string: $0.replacing("_normal.", with: "_400x400.")) })
    }

    private static func page(_ url: URL, _ selector: String, read: (Element) -> [Article.Block]) async -> [Article.Block]? {
        guard let html = try? await ArticleImporter.fetch(url).0, let element = try? SwiftSoup.parse(html).select(selector).first() else { return nil }
        let blocks = read(element)
        return blocks.isEmpty ? nil : blocks
    }

    private static func plain(_ text: String, _ entities: Reply.Entities?) -> String {
        text.replacing(/https:\/\/t\.co\/\w+/, with: "")
            .replacing("&amp;", with: "&").replacing("&lt;", with: "<").replacing("&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func paragraphs(_ text: String) -> [Article.Block] {
        text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { .init(type: .para, text: $0) }
    }
}
