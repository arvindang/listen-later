import ArticleImport
import Foundation
import SwiftData
import Testing
@testable import Readio

@MainActor
struct FeedTests {
    private let address = "https://example.org/feed"

    private func store() throws -> ModelContainer {
        try ModelContainer(for: FeedSubscription.self, FeedStory.self, configurations:
            ModelConfiguration(isStoredInMemoryOnly: true, groupContainer: .none, cloudKitDatabase: .none))
    }

    private func document(_ items: String) throws -> FeedDocument {
        let xml = "<rss version='2.0'><channel><title>Example</title>\(items)</channel></rss>"
        return try FeedClient.parse(Data(xml.utf8), url: #require(URL(string: address)))
    }

    private func item(_ id: Int) -> String {
        "<item><guid>\(id)</guid><title>Story \(id)</title><link>https://example.org/\(id)</link><description>Teaser</description></item>"
    }

    @Test func existingStoriesStayOutOfQueueAndNeverReturnAfterDismissal() throws {
        let container = try store()
        let context = container.mainContext
        let feed = FeedSubscription(url: address, autoQueue: true)
        try FeedManager.apply(document(item(1)), to: feed, initial: true, in: context)
        let first = try #require(context.fetch(FetchDescriptor<FeedStory>()).first)
        #expect(!first.pendingQueue)
        #expect(first.fallbackHTML == nil)
        first.dismiss()
        try context.save()

        let update = try document(item(2) + item(1))
        try FeedManager.apply(update, to: feed, initial: false, in: context)
        try FeedManager.apply(update, to: feed, initial: false, in: context)
        let fresh = ModelContext(container)
        let stories = try fresh.fetch(FetchDescriptor<FeedStory>())
        #expect(stories.count == 2)
        #expect(stories.filter { $0.pendingQueue }.map(\.key) == ["2"])
        #expect(stories.filter { $0.dismissedAt != nil }.map(\.key) == ["1"])
    }

    @Test func dismissedLinkStaysDismissedAcrossFeedsButGUIDsAreLocal() throws {
        let container = try store()
        let context = container.mainContext
        let feed = FeedSubscription(url: address, autoQueue: false)
        try FeedManager.apply(document(item(1)), to: feed, initial: true, in: context)
        let first = try #require(context.fetch(FetchDescriptor<FeedStory>()).first)
        first.dismiss()
        try context.save()
        let other = FeedSubscription(url: "https://example.org/other", autoQueue: false)
        let sameLink = item(1).replacing("<guid>1</guid>", with: "<guid>reissued</guid>")
        let sameID = item(2).replacing("<guid>2</guid>", with: "<guid>1</guid>")
        try FeedManager.apply(document(sameLink + sameID), to: other, initial: true, in: context)
        let active = try context.fetch(FetchDescriptor<FeedStory>()).filter { $0.dismissedAt == nil }
        #expect(active.map(\.link) == ["https://example.org/2"])
    }

    @Test func catchesReissuedGuidsAndLimitsInitialImport() throws {
        let container = try store()
        let context = container.mainContext
        let feed = FeedSubscription(url: address, autoQueue: false)
        try FeedManager.apply(document((1...60).map(item).joined()), to: feed, initial: true, in: context)
        #expect(try context.fetchCount(FetchDescriptor<FeedStory>()) == 50)
        let itemWithNewID = item(1).replacing("<guid>1</guid>", with: "<guid>reissued</guid>")
        try FeedManager.apply(document(itemWithNewID + item(61)), to: feed, initial: false, in: context)
        let stories = try context.fetch(FetchDescriptor<FeedStory>())
        #expect(stories.count == 51)
        #expect(!stories.contains { $0.pendingQueue })
    }

    @Test func mergeRetainsLatestPreferenceAndDismissal() throws {
        let container = try store()
        let context = container.mainContext
        let original = FeedSubscription(url: address, autoQueue: false)
        let copy = FeedSubscription(url: address, autoQueue: true)
        copy.settingsUpdatedAt = original.settingsUpdatedAt.addingTimeInterval(10)
        context.insert(original)
        context.insert(copy)
        let entry = try #require(document(item(1)).entries.first)
        for dismissed in [true, false] {
            let story = FeedStory(entry: entry, feedURL: address, link: entry.url.absoluteString, receivedAt: .now, pendingQueue: true)
            if dismissed { story.dismiss() }
            context.insert(story)
        }
        try context.save()
        #expect(try FeedManager.mergeDuplicates(in: context))
        try context.save()
        let fresh = ModelContext(container)
        let remaining = try fresh.fetch(FetchDescriptor<FeedSubscription>())
        #expect(remaining.map(\.autoQueue) == [true])
        let stories = try fresh.fetch(FetchDescriptor<FeedStory>())
        #expect(stories.count == 1)
        let kept = try #require(stories.first)
        #expect(kept.dismissedAt != nil && !kept.pendingQueue)
        #expect(try !FeedManager.mergeDuplicates(in: fresh))
        #expect(!fresh.hasChanges)
    }

    @Test func renameSurvivesRefreshAndClearsWhenEmptyOrOriginal() throws {
        let store = try CloudLibrary.open(inMemory: true)
        let context = store.container.mainContext
        let manager = FeedManager(context: context, library: Library(context: context, lab: Lab()))
        let feed = FeedSubscription(url: address, autoQueue: false)
        try FeedManager.apply(document(item(1)), to: feed, initial: true, in: context)
        #expect(feed.displayTitle == "Example")
        let before = feed.settingsUpdatedAt
        manager.rename(feed, to: "  Morning Reads \n")
        #expect(feed.customTitle == "Morning Reads")
        #expect(feed.nameUpdatedAt != nil)
        // Renaming must not move the auto-queue cutoff.
        #expect(feed.settingsUpdatedAt == before)
        try FeedManager.apply(document(item(2)), to: feed, initial: false, in: context)
        #expect(feed.title == "Example")
        #expect(feed.displayTitle == "Morning Reads")
        manager.rename(feed, to: "Example")
        #expect(feed.customTitle == nil)
        manager.rename(feed, to: "Other")
        manager.rename(feed, to: " ")
        #expect(feed.customTitle == nil)
        #expect(feed.displayTitle == "Example")
        feed.title = ""
        #expect(feed.displayTitle == "example.org")
        #expect(manager.notice == nil)
    }

    @Test func pausedFeedsRefreshOnlyWhenSelected() throws {
        let stale = FeedSubscription(url: address, autoQueue: false)
        let paused = FeedSubscription(url: "https://example.org/paused", autoQueue: false)
        paused.isPaused = true
        let fresh = FeedSubscription(url: "https://example.org/fresh", autoQueue: false)
        fresh.lastFetchedAt = .now
        let feeds = [stale, paused, fresh]
        #expect(FeedManager.due(feeds, onlyStale: true).map(\.url) == [address])
        #expect(FeedManager.due(feeds, onlyStale: false).map(\.url) == [address, fresh.url])
        #expect(FeedManager.due(feeds, selected: paused, onlyStale: true).map(\.url) == [paused.url])
        #expect(FeedManager.due(feeds, onlyStale: false, excluding: [address]).map(\.url) == [fresh.url])
    }

    @Test func pausingClearsPendingStories() throws {
        let store = try CloudLibrary.open(inMemory: true)
        let context = store.container.mainContext
        let manager = FeedManager(context: context, library: Library(context: context, lab: Lab()))
        let feed = FeedSubscription(url: address, autoQueue: true)
        try FeedManager.apply(document(item(1)), to: feed, initial: true, in: context)
        try FeedManager.apply(document(item(2) + item(1)), to: feed, initial: false, in: context)
        #expect(try context.fetch(FetchDescriptor<FeedStory>()).contains { $0.pendingQueue })
        manager.setPaused(true, for: feed)
        #expect(feed.isPaused)
        #expect(try !context.fetch(FetchDescriptor<FeedStory>()).contains { $0.pendingQueue })
        try FeedManager.apply(document(item(3)), to: feed, initial: false, in: context)
        #expect(try !context.fetch(FetchDescriptor<FeedStory>()).contains { $0.pendingQueue })
    }

    @Test func mergeRetainsLatestNameAndPause() throws {
        let container = try store()
        let context = container.mainContext
        let original = FeedSubscription(url: address, autoQueue: false)
        original.customTitle = "Old Name"
        original.nameUpdatedAt = .now
        let copy = FeedSubscription(url: address, autoQueue: false)
        copy.customTitle = "New Name"
        copy.nameUpdatedAt = original.nameUpdatedAt?.addingTimeInterval(10)
        copy.isPaused = true
        copy.settingsUpdatedAt = original.settingsUpdatedAt.addingTimeInterval(10)
        let stale = FeedSubscription(url: address, autoQueue: false)
        stale.customTitle = "Oldest Name"
        stale.nameUpdatedAt = original.nameUpdatedAt?.addingTimeInterval(-10)
        stale.settingsUpdatedAt = original.settingsUpdatedAt.addingTimeInterval(-10)
        for feed in [original, copy, stale] { context.insert(feed) }
        try context.save()
        #expect(try FeedManager.mergeDuplicates(in: context))
        try context.save()
        let remaining = try ModelContext(container).fetch(FetchDescriptor<FeedSubscription>())
        #expect(remaining.count == 1)
        #expect(remaining.first?.customTitle == "New Name")
        #expect(remaining.first?.isPaused == true)
    }

    @Test func opmlFileImportIgnoresDuplicateAddresses() async throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID()).opml")
        defer { try? FileManager.default.removeItem(at: url) }
        let outline = "<outline xmlUrl='\(address)'/>"
        try Data("<opml><body><outline>\(outline)\(outline)</outline></body></opml>".utf8).write(to: url)
        let links = try await FeedManager.readOPML(url)
        #expect(links.map(\.absoluteString) == [address])
    }
}
