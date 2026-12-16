import ArticleImport
import Foundation
import SwiftData

/// Relate entries by feed URL so subscriptions independently added on two devices converge.
@Model
final class FeedSubscription {
    var id = UUID()
    var url = ""
    var title = ""
    /// The user's name for the feed. Refreshing overwrites `title`, never this.
    var customTitle: String?
    var nameUpdatedAt: Date?
    var siteURL: String?
    var autoQueue = false
    var isPaused = false
    var subscribedAt = Date.now
    var settingsUpdatedAt = Date.now
    var lastFetchedAt: Date?
    var etag: String?
    var lastModified: String?

    init(url: String, autoQueue: Bool) {
        self.url = url
        self.autoQueue = autoQueue
    }

    var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        if !title.isEmpty { return title }
        return URL(string: url)?.host() ?? url
    }
}

/// A feed item stays outside the saved library until the user promotes it. Keep its identity
/// after dismissal, so refreshing an unchanged feed cannot resurrect an item or requeue it.
@Model
final class FeedStory {
    var id = UUID()
    var feedURL = ""
    var key = ""
    var link = ""
    var title = ""
    var excerpt: String?
    var publishedAt: Date?
    var receivedAt = Date.now
    var sortDate = Date.now
    var dismissedAt: Date?
    var pendingQueue = false
    @Attribute(.externalStorage) var fallbackHTML: Data?

    init(entry: FeedEntry, feedURL: String, link: String, receivedAt: Date, pendingQueue: Bool) {
        self.feedURL = feedURL
        self.key = entry.id
        self.link = link
        self.receivedAt = receivedAt
        self.pendingQueue = pendingQueue
        title = String(entry.title.prefix(500))
        excerpt = entry.excerpt.map { String($0.prefix(500)) }
        publishedAt = entry.publishedAt
        sortDate = entry.publishedAt ?? receivedAt
        // Never let an RSS description replace a full article. Keep bounded publisher-supplied
        // content for sites where the article page itself can't be extracted.
        if entry.hasContent, let html = entry.html, html.utf8.count <= 128_000 {
            fallbackHTML = Data(html.utf8)
        }
    }

    func dismiss(at date: Date = .now) {
        dismissedAt = date
        pendingQueue = false
        title = ""
        excerpt = nil
        fallbackHTML = nil
    }
}

extension FeedManager {
    /// CloudKit has no unique constraints. Every replica chooses the same surviving UUID,
    /// preserving the most recent settings independently of HTTP validation metadata.
    static func mergeDuplicates(in context: ModelContext) throws -> Bool {
        var changed = false
        let feeds = try context.fetch(FetchDescriptor<FeedSubscription>())
        for group in Dictionary(grouping: feeds, by: \.url).values where group.count > 1 {
            let sorted = group.sorted { $0.id.uuidString < $1.id.uuidString }
            let winner = sorted[0]
            for other in sorted.dropFirst() {
                if other.settingsUpdatedAt > winner.settingsUpdatedAt {
                    winner.autoQueue = other.autoQueue
                    winner.isPaused = other.isPaused
                    winner.settingsUpdatedAt = other.settingsUpdatedAt
                }
                if (other.nameUpdatedAt ?? .distantPast) > (winner.nameUpdatedAt ?? .distantPast) {
                    winner.customTitle = other.customTitle
                    winner.nameUpdatedAt = other.nameUpdatedAt
                }
                if (other.lastFetchedAt ?? .distantPast) > (winner.lastFetchedAt ?? .distantPast) {
                    winner.title = other.title
                    winner.siteURL = other.siteURL
                    winner.lastFetchedAt = other.lastFetchedAt
                    winner.etag = other.etag
                    winner.lastModified = other.lastModified
                }
                winner.subscribedAt = min(winner.subscribedAt, other.subscribedAt)
                context.delete(other)
                changed = true
            }
        }

        let stories = try context.fetch(FetchDescriptor<FeedStory>())
        for group in Dictionary(grouping: stories, by: \.feedURL).values {
            var keys = [String: FeedStory]()
            var links = [String: FeedStory]()
            for story in group.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
                if let winner = keys[story.key] ?? links[story.link] {
                    if let dismissed = story.dismissedAt, dismissed > (winner.dismissedAt ?? .distantPast) {
                        winner.dismiss(at: dismissed)
                    } else if winner.dismissedAt == nil, story.pendingQueue {
                        winner.pendingQueue = true
                    }
                    context.delete(story)
                    changed = true
                } else {
                    keys[story.key] = story
                    links[story.link] = story
                }
            }
        }
        return changed
    }
}
