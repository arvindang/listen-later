import ArticleImport
import Foundation
import SwiftData
import Testing
@testable import ListenLab

@MainActor
struct LibraryTests {
    @Test func tiedQueuePositionsRemainStableAcrossMovesAndReloads() throws {
        let store = try CloudLibrary.open(inMemory: true)
        let context = store.container.mainContext
        let library = Library(context: context, lab: Lab())
        let first = SavedArticle(link: "https://example.org/1", title: "First", site: "Example")
        let second = SavedArticle(link: "https://example.org/2", title: "Second", site: "Example")
        first.id = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        second.id = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        for entry in [second, first] {
            context.insert(entry)
            entry.queueOrder = 1
            entry.recordQueueChange(at: .distantPast)
        }
        try context.save()
        #expect(library.queue().map(\.id) == [first.id, second.id])
        library.move(from: IndexSet(integer: 1), to: 0)
        library.reconcile()
        #expect(library.queue().map(\.id) == [second.id, first.id])
        library.clearQueue()
        let fresh = ModelContext(store.container)
        try CloudLibrary.reconcile(in: fresh)
        let all = try fresh.fetch(FetchDescriptor<SavedArticle>())
        #expect(all.count == 2)
        #expect(all.allSatisfy { $0.queueOrder == nil })
    }

    @Test func feedQueueReusesAnExistingArticleAndKeepsItsPosition() async throws {
        let store = try CloudLibrary.open(inMemory: true)
        let context = store.container.mainContext
        let library = Library(context: context, lab: Lab())
        let manager = FeedManager(context: context, library: library)
        let url = try #require(URL(string: "https://example.org/feed"))
        let xml = "<rss><channel><item><title>Story</title><link>https://example.org/story?utm_source=feed</link></item></channel></rss>"
        let doc = try FeedClient.parse(Data(xml.utf8), url: url)
        let feed = FeedSubscription(url: url.absoluteString, autoQueue: false)
        try FeedManager.apply(doc, to: feed, initial: true, in: context)
        let saved = SavedArticle(link: "https://example.org/story", title: "Saved", site: "Example")
        saved.text = Data(#"{"title":"Saved","blocks":[]}"#.utf8)
        saved.resumeTime = 1.25
        context.insert(saved)
        saved.recordPositionChange()
        try context.save()
        let story = try #require(context.fetch(FetchDescriptor<FeedStory>()).first)
        let result = try await manager.save(story, queue: true)
        library.reconcile()
        #expect(result === saved)
        #expect(try context.fetchCount(FetchDescriptor<SavedArticle>()) == 1)
        #expect(library.queue().map(\.id) == [saved.id])
        #expect(saved.resumeTime == 1.25)
        #expect(story.dismissedAt != nil)
    }
}
