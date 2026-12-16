import Foundation
import Testing
@testable import ListenLab

@MainActor
struct AudioWarmupTests {
    private func article(_ title: String) -> SavedArticle {
        let article = SavedArticle(link: "", title: title, site: "Test")
        article.text = Data(#"{"title":"\#(title)","blocks":[]}"#.utf8)
        return article
    }

    @Test func prioritizesNextTwoReadyArticlesThenNewSaves() throws {
        let warmup = AudioWarmup()
        let active = article("Playing"), queued = article("First"), next = article("Second")
        let saved = article("Saved"), later = article("Third"), loading = article("Loading")
        loading.text = nil
        warmup.add(try #require(AudioWarmup.Job(saved)))
        warmup.update([active, loading, queued, next, later], excluding: active.id.uuidString)
        #expect(warmup.queue.map(\.id) == [queued.id, next.id])
        let first = try #require(warmup.next(excluding: nil))
        #expect(first.id == queued.id)
        warmup.finish(first)
        let second = try #require(warmup.next(excluding: nil))
        #expect(second.id == next.id)
        warmup.finish(second)
        #expect(warmup.next(excluding: nil)?.id == saved.id)
        warmup.remove(saved.id)
        #expect(warmup.next(excluding: nil) == nil)
    }

    @Test func tracksReordersContentEditsDeletionAndVoiceChanges() throws {
        let warmup = AudioWarmup()
        let a = article("A"), b = article("B")
        warmup.update([a, b], excluding: nil)
        warmup.update([b, a], excluding: nil)
        let first = try #require(warmup.next(excluding: nil))
        #expect(first.id == b.id)
        warmup.finish(first)
        warmup.remove(a.id)
        #expect(warmup.next(excluding: nil) == nil)
        b.text = article("Edited").text
        warmup.update([b], excluding: nil)
        let edited = try #require(warmup.next(excluding: nil))
        #expect(edited.article.title == "Edited")
        warmup.finish(edited)
        #expect(warmup.next(excluding: nil) == nil)
        warmup.reset()
        #expect(warmup.next(excluding: nil)?.id == b.id)
    }
}
