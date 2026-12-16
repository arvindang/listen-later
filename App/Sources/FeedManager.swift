import ArticleImport
import Foundation
import Observation
import SwiftData

@MainActor @Observable
final class FeedManager {
    let library: Library
    private let context: ModelContext
    private(set) var refreshing = Set<String>()
    private(set) var failures = [String: String]()
    private(set) var importing = Set<String>()
    private var draining = false
    var notice: String?

    init(context: ModelContext, library: Library) {
        self.context = context
        self.library = library
    }

    var hasSubscriptions: Bool {
        ((try? context.fetchCount(FetchDescriptor<FeedSubscription>())) ?? 0) > 0
    }

    static func address(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace),
              let url = URL(string: text.contains("://") ? text : "https://" + text),
              ["https", "http"].contains(url.scheme?.lowercased()),
              let host = url.host(), !host.isEmpty, url.user() == nil, url.password() == nil else { return nil }
        return FeedClient.secure(url)
    }

    enum Issue: LocalizedError {
        case duplicate, missing, largeFile, unavailable
        var errorDescription: String? {
            switch self {
            case .duplicate: "You already follow this feed."
            case .missing: "The feed didn’t return any data. Try again later."
            case .largeFile: "Choose an OPML file smaller than 2 MB."
            case .unavailable: "This story is no longer available."
            }
        }
    }

    @concurrent static func readOPML(_ file: URL) async throws -> [URL] {
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: FeedClient.maxOPMLBytes + 1) ?? Data()
        guard data.count <= FeedClient.maxOPMLBytes else { throw Issue.largeFile }
        return try FeedClient.opml(data)
    }

    func follow(_ url: URL, autoQueue: Bool) async throws {
        guard let document = try await FeedClient.load(url) else { throw Issue.missing }
        try Task.checkCancellation()
        let address = document.url.absoluteString
        let descriptor = FetchDescriptor<FeedSubscription>(predicate: #Predicate { $0.url == address })
        guard try context.fetchCount(descriptor) == 0 else { throw Issue.duplicate }
        let feed = FeedSubscription(url: address, autoQueue: autoQueue)
        try Self.apply(document, to: feed, initial: true, in: context)
    }

    func setAutoQueue(_ enabled: Bool, for feed: FeedSubscription) {
        do {
            if !enabled {
                for story in try stories(for: feed.url) where story.pendingQueue { story.pendingQueue = false }
            }
            feed.autoQueue = enabled
            feed.settingsUpdatedAt = .now
            try context.save()
        } catch { notice = error.localizedDescription }
    }

    /// An empty name, or the feed's own title, restores the title the feed provides.
    func rename(_ feed: FeedSubscription, to name: String) {
        guard feed.modelContext != nil, !feed.isDeleted else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let custom = trimmed.isEmpty || trimmed == feed.title ? nil : trimmed
        guard custom != feed.customTitle else { return }
        do {
            feed.customTitle = custom
            // Not settingsUpdatedAt: that also gates automatic queueing, and a rename must not drop pending stories.
            feed.nameUpdatedAt = .now
            try context.save()
        } catch { notice = error.localizedDescription }
    }

    func setPaused(_ paused: Bool, for feed: FeedSubscription) {
        do {
            if paused {
                for story in try stories(for: feed.url) where story.pendingQueue { story.pendingQueue = false }
            }
            feed.isPaused = paused
            feed.settingsUpdatedAt = .now
            try context.save()
        } catch { notice = error.localizedDescription }
    }

    func unsubscribe(_ feed: FeedSubscription) {
        do {
            for story in try stories(for: feed.url) { context.delete(story) }
            failures[feed.url] = nil
            context.delete(feed)
            try context.save()
        } catch { notice = error.localizedDescription }
    }

    func dismiss(_ story: FeedStory) {
        do {
            try dismissCopies(of: story.link)
            try context.save()
        } catch { notice = error.localizedDescription }
    }

    private func dismissCopies(of link: String) throws {
        let copies = FetchDescriptor<FeedStory>(predicate: #Predicate { $0.link == link && $0.dismissedAt == nil })
        for copy in try context.fetch(copies) { copy.dismiss() }
    }

    private func stories(for url: String) throws -> [FeedStory] {
        try context.fetch(FetchDescriptor<FeedStory>(predicate: #Predicate { $0.feedURL == url }))
    }

    // MARK: - Refresh

    func refreshIfNeeded() async { await refresh(onlyStale: true) }

    func refresh(_ selected: FeedSubscription? = nil, onlyStale: Bool = false) async {
        do {
            let subscriptions = try context.fetch(FetchDescriptor<FeedSubscription>(sortBy: [SortDescriptor(\.lastFetchedAt)]))
            let due = Self.due(subscriptions, selected: selected, onlyStale: onlyStale, excluding: refreshing).map(\.id)
            // Limit simultaneous connections, especially after a large OPML import.
            await withTaskGroup(of: Void.self) { group in
                for (index, id) in due.enumerated() {
                    if index >= 4 { await group.next() }
                    guard !Task.isCancelled else { break }
                    group.addTask { await self.refreshOne(id) }
                }
            }
            try Task.checkCancellation()
            try await drainPending()
        } catch where !Task.isCancelled {
            notice = error.localizedDescription
        } catch {}
    }

    /// Paused feeds refresh only when the user asks for that feed specifically.
    static func due(_ feeds: [FeedSubscription], selected: FeedSubscription? = nil, onlyStale: Bool,
                    excluding busy: Set<String> = [], now: Date = .now) -> [FeedSubscription] {
        let cutoff = now.addingTimeInterval(-30 * 60)
        return feeds.filter { feed in
            (selected.map { $0 === feed } ?? !feed.isPaused) && !busy.contains(feed.url)
                && (!onlyStale || (feed.lastFetchedAt ?? .distantPast) < cutoff)
        }
    }

    private func refreshOne(_ id: UUID) async {
        do {
            let descriptor = FetchDescriptor<FeedSubscription>(predicate: #Predicate { $0.id == id })
            guard let feed = try context.fetch(descriptor).first,
                  let url = Self.address(feed.url), refreshing.insert(feed.url).inserted else { return }
            let address = feed.url
            defer { refreshing.remove(address) }
            do {
                let document = try await FeedClient.load(url, etag: feed.etag, lastModified: feed.lastModified)
                try Task.checkCancellation()
                guard feed.modelContext != nil, !feed.isDeleted else { return }
                if let document {
                    try Self.apply(document, to: feed, initial: false, in: context)
                } else {
                    feed.lastFetchedAt = .now
                    try context.save()
                }
                failures[address] = nil
            } catch where !Task.isCancelled && feed.modelContext != nil && !feed.isDeleted {
                failures[address] = error.localizedDescription
            } catch {}
        } catch { notice = error.localizedDescription }
    }

    static func apply(_ document: FeedDocument, to feed: FeedSubscription, initial: Bool, in context: ModelContext) throws {
        let address = feed.url
        let now = Date.now
        let newest = document.entries.enumerated().sorted {
            let a = $0.element.publishedAt ?? now
            let b = $1.element.publishedAt ?? now
            return a == b ? $0.offset < $1.offset : a > b
        }
        let incoming = newest.prefix(50).map { $0.element }
        let addresses = incoming.map { Library.clean($0.url) }
        let ids = incoming.map(\.id)
        // A story dismissed elsewhere can appear in a second feed later. Check all dismissed
        // links, but scope GUIDs to the publisher that assigned them.
        let query = FetchDescriptor<FeedStory>(predicate: #Predicate {
            ($0.feedURL == address && ids.contains($0.key)) ||
            (($0.feedURL == address || $0.dismissedAt != nil) && addresses.contains($0.link))
        })
        let existing = try context.fetch(query)
        var keys = Set(existing.filter { $0.feedURL == address }.map(\.key))
        var links = Set(existing.map(\.link))
        if initial { context.insert(feed) }
        for (index, entry) in incoming.enumerated() {
            let link = addresses[index]
            guard !keys.contains(entry.id), !links.contains(link) else { continue }
            keys.insert(entry.id)
            links.insert(link)
            // Subscribing or enabling automatic queueing must never queue the existing archive.
            let recent = entry.publishedAt.map { $0 >= feed.settingsUpdatedAt } ?? true
            let pending = !initial && feed.autoQueue && !feed.isPaused && recent
            context.insert(FeedStory(entry: entry, feedURL: feed.url, link: link,
                                     receivedAt: now.addingTimeInterval(-Double(index) / 1_000), pendingQueue: pending))
        }
        feed.title = document.title
        feed.siteURL = document.siteURL?.absoluteString
        feed.etag = document.etag
        feed.lastModified = document.lastModified
        feed.lastFetchedAt = now
        try context.save()
    }

    // MARK: - Library

    /// Pace new arrivals across refreshes and preserve pending work if a background task expires.
    private func drainPending() async throws {
        guard !draining else { return }
        draining = true
        defer { draining = false }
        let active = try context.fetch(FetchDescriptor<FeedSubscription>()).map(\.url)
        guard !active.isEmpty else { return }
        var descriptor = FetchDescriptor<FeedStory>(predicate: #Predicate {
            $0.pendingQueue && $0.dismissedAt == nil && active.contains($0.feedURL)
        }, sortBy: [SortDescriptor(\.sortDate)])
        descriptor.fetchLimit = 5
        for story in try context.fetch(descriptor) {
            try Task.checkCancellation()
            guard story.modelContext != nil, !story.isDeleted, story.pendingQueue else { continue }
            let address = story.feedURL
            let feeds = FetchDescriptor<FeedSubscription>(predicate: #Predicate { $0.url == address })
            guard let feed = try context.fetch(feeds).first else { continue }
            guard feed.autoQueue, story.receivedAt >= feed.settingsUpdatedAt else {
                story.pendingQueue = false
                try context.save()
                continue
            }
            _ = try await save(story, queue: true, automatic: true)
        }
    }

    func save(_ story: FeedStory, queue: Bool = false, automatic: Bool = false) async throws -> SavedArticle? {
        guard story.modelContext != nil, !story.isDeleted, story.dismissedAt == nil,
              let url = Self.address(story.link) else { throw Issue.unavailable }
        let link = story.link
        guard importing.insert(link).inserted else { return nil }
        defer { importing.remove(link) }
        let html = story.fallbackHTML.flatMap { String(data: $0, encoding: .utf8) }
        let descriptor = FetchDescriptor<SavedArticle>(predicate: #Predicate { $0.link == link || $0.source == link })
        let existing = try context.fetch(descriptor).first
        // A previously saved, played or manually unqueued article should never be revived automatically.
        if automatic, existing != nil {
            try dismissCopies(of: link)
            try context.save()
            return existing
        }
        let article = existing ?? library.save(url, title: story.title, fetch: false)
        if queue, article !== library.nowPlaying, article.queueOrder == nil {
            // Automatic queueing is as old as the story, so playing or removing it on another device wins.
            library.playLast(article, at: automatic ? min(story.sortDate, .now) : .now)
        }
        try context.save()
        var saved: SavedArticle? = article
        if !article.isReady {
            saved = await library.load(article)
            if !Task.isCancelled, let loaded = saved, loaded.modelContext != nil, !loaded.isDeleted,
               !loaded.isReady, let html {
                saved = await library.load(loaded, html: html)
            }
        }
        try dismissCopies(of: link)
        try context.save()
        guard !Task.isCancelled, let saved, saved.modelContext != nil, !saved.isDeleted else { return nil }
        return saved
    }
}
