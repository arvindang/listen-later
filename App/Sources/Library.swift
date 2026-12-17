import ArticleImport
import Foundation
import ListenKit
import Observation
import SwiftData
import UIKit
import WidgetKit

/// Saved articles, the queue, and what plays next.
@MainActor @Observable
final class Library {
    let lab: Lab
    let cloudEnabled: Bool
    var syncIssue: String?
    var lastImport: Date?
    var lastExport: Date?
    private(set) var nowPlaying: SavedArticle?
    @ObservationIgnored private let context: ModelContext
    /// Screenshot runs use their own, so they don't lose your place.
    @ObservationIgnored private let defaults = ProcessInfo.processInfo.environment["LAB_ADD"] == nil ? UserDefaults.standard : UserDefaults(suiteName: "screenshots")!
    @ObservationIgnored private var importing = Set<UUID>()
    @ObservationIgnored private var applyingRemotePosition = false
    var storageError: String?
    /// A file that couldn't be opened at all, so there's no article to show the problem on.
    var openError: String?

    init(context: ModelContext, lab: Lab, cloudEnabled: Bool = false) {
        self.cloudEnabled = cloudEnabled
        self.context = context
        self.lab = lab
        lab.onFinish = { [weak self] in self?.finished() }
        lab.player.onMove = { [weak self] in self?.moved(to: $0) }
        lab.player.onToggle = { [weak self] in self?.updateWidgetsSoon() }
        restore()
        prepareQueue()
        updateWidgetsSoon()
    }

    // MARK: - Importing

    /// Takes everything sent from the share sheet, and picks up imports that were cut short.
    func refresh() {
        guard !LibrarySession.testing, ProcessInfo.processInfo.environment["LAB_ADD"] == nil else { return }
        var arriving = Set<UUID>()
        for item in Inbox.all() where !importing.contains(item.id) {
            if item.file != nil {
                read(item)
                continue
            }
            let article = save(item.url, title: item.title, addToQueue: item.addToQueue, fetch: false)
            importing.insert(item.id)
            arriving.insert(article.id)
            Task {
                defer { importing.remove(item.id) }
                var saved: SavedArticle? = article
                if !article.isReady { saved = await load(article, html: item.html) ?? article }
                // "Add to Queue" may have been tapped while the page was loading.
                if let saved, saved.modelContext != nil, !saved.isDeleted, !item.addToQueue,
                   Inbox.all().contains(where: { $0.id == item.id && $0.addToQueue }) { playLast(saved) }
                // Even if the article was deleted meanwhile, or it would come back next time.
                if persist() { Inbox.remove(item) }
            }
        }
        for article in all() where !article.isReady && article.failure == nil && !importing.contains(article.id) && !arriving.contains(article.id) {
            Task { _ = await load(article) }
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
        if addToQueue, article !== nowPlaying, article.queueOrder == nil {
            setOrder(article, (queue().last?.queueOrder ?? 0) + 1)
        }
        commit()
        if fetch, !article.isReady { Task { _ = await load(article) } }
        return article
    }

    func save(text: String) {
        let pasted = Article(pasted: text)
        guard !pasted.blocks.isEmpty else { return }
        let article = SavedArticle(link: "", title: pasted.title, site: "Pasted Text")
        article.set(pasted)
        article.excerpt = pasted.blocks.first?.text
        context.insert(article)
        commit()
        lab.preRender(article)
    }

    // MARK: - PDFs

    /// A PDF opened in Readio from AirDrop, Files or another app. It goes to the end of the queue.
    func receive(_ file: URL) async -> SavedArticle? {
        let item: SharedItem
        do {
            item = try await Task.detached(priority: .userInitiated) { try Inbox.receive(pdf: file, addToQueue: true) }.value
        } catch {
            openError = "Readio couldn’t open “\(file.lastPathComponent)”. \(error.localizedDescription)"
            return nil
        }
        Self.discardDelivered(file)
        return read(item)
    }

    /// AirDrop and Mail leave a copy in Documents/Inbox, which the inbox now has its own copy of.
    private nonisolated static func discardDelivered(_ file: URL) {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let inbox = documents.appending(path: "Inbox").resolvingSymlinksInPath().path()
        if file.resolvingSymlinksInPath().path().hasPrefix(inbox) { try? FileManager.default.removeItem(at: file) }
    }

    /// The article for a PDF in the inbox: shown at once as loading, then filled in once its text is read.
    @discardableResult
    private func read(_ item: SharedItem) -> SavedArticle? {
        // A PDF that was being read when the app quit already has its article.
        let article: SavedArticle
        if let known = self.article(item.id) {
            article = known
        } else {
            let name = ((item.file ?? "PDF") as NSString).deletingPathExtension
            article = SavedArticle(link: "", title: name.isEmpty ? "PDF" : name, site: "PDF")
            article.id = item.id
            context.insert(article)
            if item.addToQueue { setOrder(article, (queue().last?.queueOrder ?? 0) + 1) }
            commit()
        }
        guard !article.isReady, let file = Inbox.file(for: item) else {
            Inbox.remove(item)
            return article
        }
        guard importing.insert(item.id).inserted else { return article }
        var attempt = item
        attempt.attempts = (item.attempts ?? 0) + 1
        try? Inbox.save(attempt)
        Task {
            defer { importing.remove(item.id) }
            let name = item.file
            do {
                // Twice already and the app never finished: it's likely too big to read here.
                guard (attempt.attempts ?? 0) <= 2 else { throw CocoaError(.fileReadTooLarge) }
                let found = try await Task.detached(priority: .userInitiated) { try await PDFImport.load(file: file, name: name) }.value
                guard article.modelContext != nil, !article.isDeleted else { return Inbox.remove(item) }
                article.author = found.author
                article.excerpt = found.excerpt
                article.set(found.article)
                commit()
                lab.preRender(article)
            } catch {
                guard article.modelContext != nil, !article.isDeleted else { return Inbox.remove(item) }
                article.failure = (error as? ImportError)?.localizedDescription
                    ?? ((error as? CocoaError)?.code == .fileReadTooLarge ? "This PDF is too large for Readio to read." : "Readio couldn’t read this PDF.")
                commit()
            }
            if persist() { Inbox.remove(item) }
        }
        return article
    }

    /// Returns the existing record instead if this URL resolves to an article we already have.
    @discardableResult
    func load(_ article: SavedArticle, html: String? = nil) async -> SavedArticle? {
        guard article.modelContext != nil, !article.isDeleted else { return nil }
        let id = article.id
        guard let url = URL(string: article.link), importing.insert(id).inserted else { return nil }
        defer { importing.remove(id) }
        article.failure = nil
        do {
            let found = try await ArticleImporter.load(url, html: html)
            guard article.modelContext != nil, !article.isDeleted, !Task.isCancelled else { return nil }
            let source = Self.clean(found.url)
            // Two links to the same article: keep the one that may already be partly played.
            if let twin = all().first(where: { $0.id != article.id && $0.isReady && $0.source == source }) {
                twin.savedAt = max(twin.savedAt, article.savedAt)
                if article.queueOrder != nil, twin.queueOrder == nil { playLast(twin) }
                context.delete(article)
                lab.removeAudio(for: id)
                commit()
                return twin
            }
            article.source = source
            article.author = found.author
            article.site = found.site
            article.excerpt = found.excerpt
            article.publishedAt = found.publishedAt
            article.set(found.article)
            commit()
            lab.preRender(article)
            if let link = found.imageURL, let data = await ArticleImporter.data(link), let picture = await Picture.make(from: data),
               article.modelContext != nil {
                article.image = picture.data
                article.imageHue = picture.hue
            }
        } catch {
            guard article.modelContext != nil, !article.isDeleted, !Task.isCancelled else { return nil }
            article.failure = (error as? ImportError)?.localizedDescription ?? "The page couldn’t be loaded."
        }
        commit()
        return article.modelContext == nil || article.isDeleted ? nil : article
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
        lab.removeAudio(for: article.id)
        context.delete(article)
        commit()
    }

    func clearPlayed() {
        for article in all() where article.isPlayed && !isPlaying(article) {
            if article === nowPlaying { stop() }
            lab.removeAudio(for: article.id)
            context.delete(article)
        }
        commit()
    }

    @discardableResult
    func persist() -> Bool {
        do {
            if context.hasChanges { try context.save() }
            return true
        } catch {
            storageError = error.localizedDescription
            return false
        }
    }

    private func prepareQueue() {
        lab.setUpcoming(Array(queue().lazy.filter { [self] in $0.isReady && $0 !== nowPlaying }.prefix(2)))
    }

    private func commit() {
        persist()
        prepareQueue()
        updateWidgetsSoon()
    }

    // MARK: - Queue

    private func all() -> [SavedArticle] { (try? context.fetch(FetchDescriptor<SavedArticle>())) ?? [] }

    func queue() -> [SavedArticle] {
        (try? context.fetch(FetchDescriptor<SavedArticle>(predicate: #Predicate { $0.queueOrder != nil }, sortBy: Self.queueSort))) ?? []
    }

    static let queueSort = [SortDescriptor(\SavedArticle.queueOrder), SortDescriptor(\SavedArticle.id)]

    private func setOrder(_ article: SavedArticle, _ order: Double?, at date: Date = .now) {
        guard article.queueOrder != order else { return }
        article.queueOrder = order
        article.recordQueueChange(at: date)
    }

    func playNext(_ article: SavedArticle) {
        guard article !== nowPlaying else { return }
        setOrder(article, (queue().first?.queueOrder ?? 1) - 1)
        commit()
    }

    /// - Parameter date: when this was decided. The latest decision wins across devices.
    func playLast(_ article: SavedArticle, at date: Date = .now) {
        guard article !== nowPlaying else { return }
        setOrder(article, (queue().last?.queueOrder ?? 0) + 1, at: date)
        commit()
    }

    func unqueue(_ article: SavedArticle) { setOrder(article, nil); commit() }
    func clearQueue() { queue().forEach { setOrder($0, nil) }; commit() }

    func move(from: IndexSet, to: Int) {
        var order = queue()
        guard from.allSatisfy(order.indices.contains), (0...order.count).contains(to) else { return }
        order.move(fromOffsets: from, toOffset: to)
        for (i, article) in order.enumerated() { setOrder(article, Double(i)) }
        commit()
    }

    // MARK: - Playing

    enum PlayState { case new, playing, paused, played }

    func state(of article: SavedArticle) -> PlayState {
        if article === nowPlaying { return lab.player.isPlaying ? .playing : .paused }
        if article.isPlayed { return .played }
        return article.isStarted ? .paused : .new
    }

    func isPlaying(_ article: SavedArticle) -> Bool { state(of: article) == .playing }

    func play(_ article: SavedArticle) {
        if article === nowPlaying { return lab.playOrPause() }
        guard open(article) else { return }
        setOrder(article, nil)
        article.finishedAt = nil
        article.playedAt = .now
        article.recordPositionChange()
        commit()
        lab.listen()
    }

    @discardableResult
    private func open(_ article: SavedArticle) -> Bool {
        guard let text = article.article else { return false }
        lab.open(Lab.Source(id: article.id.uuidString, article: text, site: article.site, image: article.picture, colors: article.colors),
                 at: .init(segment: article.resumeSegment, time: article.resumeTime))
        nowPlaying = article
        defaults.set(article.id.uuidString, forKey: "nowPlaying")
        return true
    }

    private func restore() {
        guard let id = defaults.string(forKey: "nowPlaying").flatMap(UUID.init),
              let article = all().first(where: { $0.id == id }), !article.isPlayed, article.queueOrder == nil else { return }
        open(article)
    }

    private func stop() {
        nowPlaying = nil
        defaults.removeObject(forKey: "nowPlaying")
        lab.close()
    }

    private func moved(to position: Player.Position) {
        guard !applyingRemotePosition, let nowPlaying, nowPlaying.modelContext != nil, !nowPlaying.isDeleted,
              lab.source?.id == nowPlaying.id.uuidString else { return }
        nowPlaying.resumeSegment = position.segment
        nowPlaying.resumeTime = position.time
        nowPlaying.playedSeconds = lab.player.elapsed
        nowPlaying.duration = lab.player.totalSeconds
        nowPlaying.finishedAt = nil
        nowPlaying.playedAt = .now
        nowPlaying.recordPositionChange()
        if !lab.player.isPlaying { persist() }
        updateWidgetsSoon()
    }

    func markPlayed(_ article: SavedArticle) {
        if article === nowPlaying { stop() }
        article.finishedAt = .now
        article.playedSeconds = 0
        article.resumeSegment = 0
        article.resumeTime = 0
        setOrder(article, nil)
        article.recordPositionChange()
        commit()
    }

    func markUnplayed(_ article: SavedArticle) {
        article.finishedAt = nil
        article.recordPositionChange()
        commit()
    }

    private func finished() {
        let done = nowPlaying
        nowPlaying = nil
        if let done { markPlayed(done) }
        if let next = queue().first(where: \.isReady) { play(next) } else { stop() }
    }

    /// Apply a newer position while paused, without sending the old position back to iCloud.
    func reconcile() {
        let previous = lab.source?.id
        let address = nowPlaying.flatMap { article -> String? in
            guard article.modelContext != nil, !article.isDeleted else { return nil }
            let url = article.source.isEmpty ? article.link : article.source
            return url.isEmpty ? nil : url
        }
        do {
            let removed = try CloudLibrary.reconcile(in: context)
            defer {
                for id in removed { lab.removeAudio(for: id) }
                prepareQueue()
                updateWidgetsSoon()
            }
            guard let previous, let id = UUID(uuidString: previous) else { return }
            let replacement = article(id) ?? address.flatMap { url in all().first { $0.source == url || $0.link == url } }
            applyingRemotePosition = true
            defer { applyingRemotePosition = false }
            guard let replacement, replacement.isReady else {
                stop()
                lab.removeAudio(for: id)
                return
            }
            let changed = replacement.id != id
            let playing = lab.player.isPlaying
            if !playing, replacement.isPlayed || replacement.queueOrder != nil { return stop() }
            if playing, !changed { return }
            let position = Player.Position(segment: replacement.resumeSegment, time: replacement.resumeTime)
            if changed || position != lab.player.position() || lab.source?.article != replacement.article {
                if open(replacement), playing { lab.listen() }
            }
        } catch {
            storageError = error.localizedDescription
        }
    }

    // MARK: - Widgets

    @ObservationIgnored private var shown: Shelf?
    @ObservationIgnored private var widgetUpdate: Task<Void, Never>?

    func article(_ id: UUID) -> SavedArticle? { all().first { $0.id == id } }

    /// The play button in a widget.
    func playFromWidget(_ id: UUID, play wanted: Bool) async {
        if let article = article(id), isPlaying(article) != wanted { play(article) }
        updateWidgets()
        await lab.start()
    }

    /// Several changes in a row make one update.
    private func updateWidgetsSoon() {
        guard widgetUpdate == nil else { return }
        widgetUpdate = Task {
            try? await Task.sleep(for: .milliseconds(200))
            updateWidgets()
        }
    }

    private func updateWidgets() {
        widgetUpdate = nil
        guard !LibrarySession.testing, ProcessInfo.processInfo.environment["LAB_ADD"] == nil else { return }
        let ready = all().filter { $0.isReady && !$0.isPlayed && $0 !== nowPlaying }
        let started = ready.filter { $0.isStarted && $0.queueOrder == nil }.sorted { ($0.playedAt ?? .distantPast) > ($1.playedAt ?? .distantPast) }.prefix(3)
        let queued = ready.filter { $0.queueOrder != nil }.sorted(using: Self.queueSort)
        let rest = ready.filter { article in article.queueOrder == nil && !started.contains { $0 === article } }.sorted { $0.savedAt > $1.savedAt }
        let articles = ([nowPlaying].compactMap(\.self) + started + queued + rest).prefix(Shelf.limit)

        let shelf = Shelf(items: articles.map {
            .init(id: $0.id, title: $0.title, site: $0.site, excerpt: $0.excerpt, hue: $0.imageHue, duration: $0.duration,
                  played: $0 === nowPlaying ? lab.player.elapsed : $0.playedSeconds, isStarted: $0 === nowPlaying || $0.isStarted)
        }, isPlaying: lab.player.isPlaying && nowPlaying != nil, speed: Double(lab.player.speed))
        if let shown, shelf.looksLike(shown) { return }
        shown = shelf
        for article in articles {
            guard let file = Shelf.cover(article.id), !FileManager.default.fileExists(atPath: file.path()), let picture = article.picture else { continue }
            let scale = 360 / min(picture.size.width, picture.size.height)
            let size = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
            try? picture.preparingThumbnail(of: size)?.jpegData(compressionQuality: 0.8)?.write(to: file)
        }
        Shelf.removeCovers(except: Set(articles.map(\.id)))
        shelf.write()
        WidgetCenter.shared.reloadAllTimelines()
    }
}
