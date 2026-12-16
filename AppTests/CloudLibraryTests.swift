import Foundation
import SwiftData
import Testing
@testable import ListenLab

@MainActor
struct CloudLibraryTests {
    private let phone = UUID()
    private let tablet = UUID()
    private let earlier = Date(timeIntervalSince1970: 1_000)
    private let later = Date(timeIntervalSince1970: 2_000)

    @Test func isolatedLibraryDoesNotSyncOrCollapsePastedText() throws {
        let store = try CloudLibrary.open(inMemory: true)
        #expect(!store.isCloudEnabled)
        let context = store.container.mainContext
        for _ in 0..<2 {
            context.insert(SavedArticle(link: "", title: "Same title", site: "Pasted text"))
        }
        try context.save()
        #expect(try CloudLibrary.reconcile(in: context).isEmpty)
        #expect(try context.fetchCount(FetchDescriptor<SavedArticle>()) == 2)
    }

    @Test func duplicateImportsKeepContentProgressAndQueue() throws {
        let store = try CloudLibrary.open(inMemory: true)
        let context = store.container.mainContext
        let link = SavedArticle(link: "https://EXAMPLE.com/essay?utm_source=reader", title: "Loading", site: "Example")
        let ready = SavedArticle(link: "https://example.com/redirect", title: "An essay", site: "Example")
        link.id = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        ready.id = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        let removedID = ready.id
        ready.source = "https://example.com/essay"
        ready.text = Data(#"{"title":"An essay","blocks":[]}"#.utf8)
        context.insert(ready)
        context.insert(link)
        link.queueOrder = -1
        link.recordQueueChange(on: phone)
        ready.resumeSegment = 7
        ready.recordPositionChange(on: tablet)
        try context.save()

        #expect(try CloudLibrary.reconcile(in: context) == [removedID])
        let fresh = ModelContext(store.container)
        let copies = try fresh.fetch(FetchDescriptor<SavedArticle>())
        #expect(copies.count == 1)
        let kept = try #require(copies.first)
        #expect(kept.id == link.id)
        #expect(kept.isReady && kept.title == "An essay")
        #expect(kept.resumeSegment == 7)
        #expect(kept.queueOrder == -1)
        #expect(kept.deviceReadings?.count == 2)
        #expect(try CloudLibrary.reconcile(in: fresh).isEmpty)
        #expect(!fresh.hasChanges)
        fresh.delete(kept)
        try fresh.save()
        #expect(try fresh.fetchCount(FetchDescriptor<CloudReading>()) == 0)
    }

    @Test func lateArrivingOldEditsCannotUndoARewindOrQueueRemoval() throws {
        let store = try CloudLibrary.open(inMemory: true)
        let context = store.container.mainContext
        let article = SavedArticle(link: "https://example.com/essay", title: "Essay", site: "Example")
        context.insert(article)
        article.resumeSegment = 3
        article.resumeTime = 1.25
        article.playedSeconds = 21
        article.recordPositionChange(at: later, on: tablet)
        article.queueOrder = nil
        article.recordQueueChange(at: later, on: phone)
        // An older, conflicting copy of the shared article arrives last.
        article.resumeSegment = 27
        article.resumeTime = 5
        article.playedSeconds = 203
        article.recordPositionChange(at: earlier, on: phone)
        article.queueOrder = 2
        article.recordQueueChange(at: earlier, on: tablet)
        try context.save()
        try CloudLibrary.reconcile(in: context)

        #expect(article.resumeSegment == 3)
        #expect(article.resumeTime == 1.25)
        #expect(article.playedSeconds == 21)
        #expect(article.queueOrder == nil)
        #expect(article.deviceReadings?.count == 2)
        #expect(!context.hasChanges)
    }

    @Test func newerUnplayedEditClearsFinishEvenWithNoPlayedAt() throws {
        let store = try CloudLibrary.open(inMemory: true)
        let context = store.container.mainContext
        let article = SavedArticle(link: "https://example.com/story", title: "Story", site: "Example")
        context.insert(article)
        article.recordPositionChange(at: later, on: tablet)
        article.finishedAt = earlier
        article.recordPositionChange(at: earlier, on: phone)
        try context.save()
        try CloudLibrary.reconcile(in: context)
        #expect(article.finishedAt == nil)
        #expect(!article.isPlayed)
    }

    @Test func simultaneousEditsHaveAStableWinnerRegardlessOfArrivalOrder() throws {
        let article = SavedArticle(link: "https://example.com/story", title: "Story", site: "Example")
        let first = CloudReading(device: phone)
        let second = CloudReading(device: tablet)
        first.id = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        second.id = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
        first.positionChangedAt = later
        first.segment = 5
        first.queueChangedAt = later
        first.queueOrder = 1
        second.positionChangedAt = later
        second.segment = 6
        second.queueChangedAt = earlier
        second.queueOrder = 4

        for readings in [[first, second], [second, first]] {
            article.applyReadings(readings)
            #expect(article.resumeSegment == 6)
            #expect(article.queueOrder == 1)
        }
    }
}
