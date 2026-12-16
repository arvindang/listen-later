import Foundation
import ListenKit

/// Only hold immutable text snapshots while rendering. No SwiftData objects survive a suspension.
@MainActor
final class AudioWarmup {
    struct Job: Equatable {
        let id: UUID
        let article: Article

        init?(_ saved: SavedArticle) {
            guard let article = saved.article else { return nil }
            self.id = saved.id
            self.article = article
        }

        func entry(in cache: NarrationCache, voice: String) -> NarrationCache.Entry {
            cache.entry(id: id, article: article, voice: voice)
        }
    }

    private(set) var queue: [Job] = []
    private var saved: [Job] = []
    private var prepared = Set<UUID>()

    func update(_ articles: [SavedArticle], excluding active: String?) {
        let jobs = Array(articles.lazy.filter { $0.isReady && $0.id.uuidString != active }
            .compactMap { Job($0) }.prefix(2))
        guard queue != jobs else { return }
        prepared = prepared.filter { id in jobs.contains { $0.id == id && queue.contains($0) } }
        queue = jobs
    }

    func add(_ job: Job) {
        saved.removeAll { $0.id == job.id }
        saved.append(job)
    }

    func remove(_ id: UUID) {
        saved.removeAll { $0.id == id }
        queue.removeAll { $0.id == id }
        prepared.remove(id)
    }

    func reset() { prepared.removeAll() }

    func next(excluding active: String?) -> Job? {
        queue.first { $0.id.uuidString != active && !prepared.contains($0.id) }
            ?? saved.first { $0.id.uuidString != active }
    }

    func finish(_ job: Job) {
        if queue.contains(job) { prepared.insert(job.id) }
        saved.removeAll { $0 == job }
    }
}
