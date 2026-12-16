import ArticleImport
import Foundation
import SwiftData
import Testing
@testable import ListenLab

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

    @Test func opmlFileImportIgnoresDuplicateAddresses() async throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID()).opml")
        defer { try? FileManager.default.removeItem(at: url) }
        let outline = "<outline xmlUrl='\(address)'/>"
        try Data("<opml><body><outline>\(outline)\(outline)</outline></body></opml>".utf8).write(to: url)
        let links = try await FeedManager.readOPML(url)
        #expect(links.map(\.absoluteString) == [address])
    }
}
