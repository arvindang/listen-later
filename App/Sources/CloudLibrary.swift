import Foundation
import OSLog
import SwiftData

@MainActor
struct CloudLibrary {
    static let identifier = "iCloud.com.arvindang.listenlab"
    let container: ModelContainer
    /// Describes the store configuration. CloudKit can still be offline or signed out.
    let isCloudEnabled: Bool

    static func open(inMemory: Bool) throws -> CloudLibrary {
        let schema = Schema([SavedArticle.self, CloudReading.self, FeedSubscription.self, FeedStory.self])
        func make(_ database: ModelConfiguration.CloudKitDatabase) throws -> CloudLibrary {
            // Keep the original unnamed default.store outside the App Group. Opening
            // an alternate file on fallback would make an existing library disappear.
            let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory,
                                                   groupContainer: .none, cloudKitDatabase: database)
            let container = try ModelContainer(for: schema, configurations: [configuration])
            return CloudLibrary(container: container, isCloudEnabled: configuration.cloudKitContainerIdentifier != nil)
        }

        // Let SwiftData inspect the actual signing entitlements before opting in.
        // Preview, test and unsigned builds must never contact a CloudKit container.
        if !inMemory, ModelConfiguration(groupContainer: .none).cloudKitContainerIdentifier == identifier {
            do {
                return try make(.private(identifier))
            } catch {
                Logger(subsystem: Bundle.main.bundleIdentifier ?? "ListenLab", category: "CloudLibrary")
                    .error("Cloud store unavailable. Retrying locally: \(error.localizedDescription, privacy: .private)")
            }
        }
        return try make(.none)
    }

    /// Called after imports and when returning to the foreground. SwiftData handles
    /// transport. This step resolves independently saved copies and device edits.
    @discardableResult
    static func reconcile(in context: ModelContext) throws -> [UUID] {
        var request = FetchDescriptor<SavedArticle>()
        request.relationshipKeyPathsForPrefetching = [\.deviceReadings]
        let articles = try context.fetch(request)
        let groups = Dictionary(grouping: articles, by: key)
        var removed: [UUID] = []
        var changed = try FeedManager.mergeDuplicates(in: context)
        for group in groups.values {
            guard let kept = group.min(by: { $0.id.uuidString < $1.id.uuidString }) else { continue }
            let readings = group.flatMap { $0.deviceReadings ?? [] }
            if group.count > 1 {
                merge(group, into: kept)
                for article in group where article !== kept {
                    // Move the inverse before deleting, so the cascade only applies
                    // when the user really removes an article from the library.
                    for reading in article.deviceReadings ?? [] { reading.article = kept }
                    removed.append(article.id)
                    context.delete(article)
                }
                changed = true
            }
            kept.applyReadings(readings)
            if kept.hasChanges { changed = true }
        }
        if changed { try context.save() }
        return removed
    }

    private static func key(_ article: SavedArticle) -> String {
        let address = article.source.isEmpty ? article.link : article.source
        // Pasted text has no URL. Distinct pastes must stay separate.
        guard !address.isEmpty else { return "paste/\(article.id)" }
        guard var parts = URLComponents(string: address) else { return address }
        parts.host = parts.host?.lowercased()
        parts.scheme = parts.scheme?.lowercased()
        if let url = parts.url { return Library.clean(url) }
        return address
    }

    private static func merge(_ copies: [SavedArticle], into kept: SavedArticle) {
        // Every device must keep the same object even if its local copy is richer.
        // Use a stable order to break ties for pre-sync articles with no device rows.
        let ordered = copies.sorted { $0.id.uuidString < $1.id.uuidString }
        let ready = ordered.filter(\.isReady)
        if let content = ready.max(by: { ($0.text?.count ?? 0) < ($1.text?.count ?? 0) }), content !== kept {
            kept.source = content.source
            kept.title = content.title
            kept.site = content.site
            kept.author = content.author
            kept.excerpt = content.excerpt
            kept.publishedAt = content.publishedAt
            kept.duration = content.duration
            kept.text = content.text
            kept.failure = nil
        }
        if kept.image == nil, let cover = ordered.first(where: { $0.image != nil }) {
            kept.image = cover.image
            kept.imageHue = cover.imageHue
        }
        if let saved = ordered.map(\.savedAt).max() { kept.savedAt = saved }
        if let latest = ordered.max(by: { lastActivity($0) < lastActivity($1) }), latest !== kept {
            kept.playedAt = latest.playedAt
            kept.finishedAt = latest.finishedAt
            kept.resumeSegment = latest.resumeSegment
            kept.resumeTime = latest.resumeTime
            kept.playedSeconds = latest.playedSeconds
        }
        kept.queueOrder = ordered.compactMap(\.queueOrder).min()
    }

    private static func lastActivity(_ article: SavedArticle) -> Date {
        max(article.playedAt ?? .distantPast, article.finishedAt ?? .distantPast)
    }
}
