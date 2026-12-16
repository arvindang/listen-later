import ArticleImport
import Foundation
import ListenKit
import Observation
import SwiftData
import UIKit

/// Saved articles, the queue, and what plays next.
@MainActor @Observable
final class Library {
    let lab: Lab
    private(set) var nowPlaying: SavedArticle?
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private var importing = Set<UUID>()

    init(context: ModelContext, lab: Lab) {
        self.context = context
        self.lab = lab
        lab.onFinish = { [weak self] in self?.finished() }
        lab.player.onMove = { [weak self] in self?.moved(to: $0) }
        restore()
    }

    // MARK: - Importing

    /// Takes everything sent from the share sheet, and picks up imports that were cut short.
    func refresh() {
        var arriving = Set<UUID>()
        for item in Inbox.all() where !importing.contains(item.id) {
            let article = save(item.url, title: item.title, addToQueue: item.addToQueue, fetch: false)
            importing.insert(item.id)
            arriving.insert(article.id)
            Task {
                if !article.isReady { await load(article, html: item.html) }
                // "Add to Queue" may have been tapped while the page was loading.
                if !item.addToQueue, Inbox.all().contains(where: { $0.id == item.id && $0.addToQueue }) { playLast(article) }
                Inbox.remove(item)
                importing.remove(item.id)
            }
        }
        for article in all() where !article.isReady && article.failure == nil && !importing.contains(article.id) && !arriving.contains(article.id) {
            Task { await load(article) }
        }
    }

    @discardableResult
    func save(_ url: URL, title: String? = nil, addToQueue: Bool = false, fetch: Bool = true) -> SavedArticle {
        let link = Self.clean(url)
        let article: SavedArticle
        if let known = all().first(where: { $0.link == link || $0.source == link }) {
            known.savedAt = .now
            article = known
        } else {
            let host = url.host()?.replacing(/^www\./, with: "") ?? link
            article = SavedArticle(link: link, title: title ?? host, site: host)
            context.insert(article)
        }
        if addToQueue { playLast(article) }
        try? context.save()
        if fetch, !article.isReady { Task { await load(article) } }
        return article
    }

    func save(text: String) {
        let pasted = Article(pasted: text)
        guard !pasted.blocks.isEmpty else { return }
        let article = SavedArticle(link: "", title: pasted.title, site: "Pasted Text")
        article.set(pasted)
        article.excerpt = pasted.blocks.first?.text
        context.insert(article)
        try? context.save()
    }

    func load(_ article: SavedArticle, html: String? = nil) async {
        guard let url = URL(string: article.link), importing.insert(article.id).inserted else { return }
        defer { importing.remove(article.id) }
        article.failure = nil
        do {
            let found = try await ArticleImporter.load(url, html: html)
            guard article.modelContext != nil else { return }
            let source = Self.clean(found.url)
            // Two links to the same article: keep the one that may already be partly played.
            if let twin = all().first(where: { $0.id != article.id && $0.isReady && $0.source == source }) {
                twin.savedAt = article.savedAt
                if article.queueOrder != nil, twin.queueOrder == nil { playLast(twin) }
                context.delete(article)
                try? context.save()
                return
            }
            article.source = source
            article.author = found.author
            article.site = found.site
            article.excerpt = found.excerpt
            article.publishedAt = found.publishedAt
            article.set(found.article)
            try? context.save()
            if let link = found.imageURL, let data = await ArticleImporter.data(link), let picture = await Picture.make(from: data),
               article.modelContext != nil {
                article.image = picture.data
                article.imageHue = picture.hue
            }
        } catch {
            guard article.modelContext != nil else { return }
            article.failure = (error as? ImportError)?.localizedDescription ?? "The page couldn’t be loaded."
        }
        try? context.save()
    }

    private static let trackers: Set = ["fbclid", "gclid", "igshid", "mc_cid", "mc_eid", "ref_src", "ref_url", "at_medium", "at_campaign"]

    static func clean(_ url: URL) -> String {
        guard var c = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url.absoluteString }
        let isPost = ["x.com", "twitter.com"].contains(c.host?.lowercased())
        c.fragment = nil
        c.queryItems = isPost ? nil : c.queryItems?.filter { !$0.name.hasPrefix("utm_") && !trackers.contains($0.name) }
        if c.queryItems?.isEmpty == true { c.queryItems = nil }
        return c.string ?? url.absoluteString
    }

    func delete(_ article: SavedArticle) {
        if article === nowPlaying { stop() }
        context.delete(article)
        try? context.save()
    }

    // MARK: - Queue

    private func all() -> [SavedArticle] { (try? context.fetch(FetchDescriptor<SavedArticle>())) ?? [] }

    func queue() -> [SavedArticle] {
        (try? context.fetch(FetchDescriptor<SavedArticle>(predicate: #Predicate { $0.queueOrder != nil }, sortBy: [SortDescriptor(\.queueOrder)]))) ?? []
    }

    func playNext(_ article: SavedArticle) { article.queueOrder = (queue().first?.queueOrder ?? 1) - 1; try? context.save() }
    func playLast(_ article: SavedArticle) { article.queueOrder = (queue().last?.queueOrder ?? 0) + 1; try? context.save() }
    func unqueue(_ article: SavedArticle) { article.queueOrder = nil; try? context.save() }
    func clearQueue() { queue().forEach { $0.queueOrder = nil }; try? context.save() }

    func move(from: IndexSet, to: Int) {
        var order = queue()
        order.move(fromOffsets: from, toOffset: to)
        for (i, article) in order.enumerated() { article.queueOrder = Double(i) }
        try? context.save()
    }

    // MARK: - Playing

    func isPlaying(_ article: SavedArticle) -> Bool { article === nowPlaying && lab.player.isPlaying }

    func play(_ article: SavedArticle) {
        if article === nowPlaying { return lab.playOrPause() }
        guard open(article) else { return }
        article.queueOrder = nil
        article.finishedAt = nil
        article.playedAt = .now
        try? context.save()
        lab.listen()
    }

    @discardableResult
    private func open(_ article: SavedArticle) -> Bool {
        guard let text = article.article else { return false }
        lab.open(Lab.Source(id: article.id.uuidString, article: text, site: article.site, image: article.picture, colors: article.colors),
                 at: .init(segment: article.resumeSegment, time: article.resumeTime))
        nowPlaying = article
        UserDefaults.standard.set(article.id.uuidString, forKey: "nowPlaying")
        return true
    }

    private func restore() {
        guard let id = UserDefaults.standard.string(forKey: "nowPlaying").flatMap(UUID.init),
              let article = all().first(where: { $0.id == id }) else { return }
        open(article)
    }

    private func stop() {
        nowPlaying = nil
        UserDefaults.standard.removeObject(forKey: "nowPlaying")
        lab.close()
    }

    private func moved(to position: Player.Position) {
        guard let nowPlaying, lab.source?.id == nowPlaying.id.uuidString else { return }
        nowPlaying.resumeSegment = position.segment
        nowPlaying.resumeTime = position.time
        nowPlaying.playedSeconds = lab.player.elapsed
        nowPlaying.duration = lab.player.totalSeconds
        nowPlaying.playedAt = .now
    }

    func markPlayed(_ article: SavedArticle) {
        if article === nowPlaying { stop() }
        article.finishedAt = .now
        article.playedSeconds = 0
        article.resumeSegment = 0
        article.resumeTime = 0
        article.queueOrder = nil
        try? context.save()
    }

    private func finished() {
        let done = nowPlaying
        nowPlaying = nil
        if let done { markPlayed(done) }
        if let next = queue().first(where: \.isReady) { play(next) } else { stop() }
    }
}
