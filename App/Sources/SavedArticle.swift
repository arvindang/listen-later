import Foundation
import ListenKit
import SwiftData
import UIKit

/// Defaults and optional relationships keep the library compatible with CloudKit.
@Model
final class SavedArticle {
    var id = UUID()
    /// As shared.
    var link = ""
    /// Where the text came from.
    var source = ""
    var title = ""
    var author: String?
    var site = ""
    var excerpt: String?
    var publishedAt: Date?
    var savedAt = Date.now
    @Attribute(.externalStorage) var text: Data?
    @Attribute(.externalStorage) var image: Data?
    var imageHue: Double?
    var duration = 0.0
    var failure: String?

    var playedSeconds = 0.0
    var resumeSegment = 0
    var resumeTime = 0.0
    var playedAt: Date?
    var finishedAt: Date?
    /// Nil when it isn't in the queue.
    var queueOrder: Double?
    @Relationship(deleteRule: .cascade, inverse: \CloudReading.article)
    var deviceReadings: [CloudReading]?

    init(link: String, title: String, site: String) {
        self.link = link
        self.title = title
        self.site = site
    }

    var article: Article? { text.flatMap { try? JSONDecoder().decode(Article.self, from: $0) } }
    var isReady: Bool { text != nil }
    var isStarted: Bool { playedSeconds > 5 && finishedAt == nil }
    /// Queueing a played article again makes it count as unplayed.
    var isPlayed: Bool { finishedAt != nil && queueOrder == nil }
    var progress: Double { duration > 0 ? min(1, playedSeconds / duration) : 0 }
    var secondsLeft: Double { max(0, duration - playedSeconds) }
    var url: URL? { URL(string: source.isEmpty ? link : source) }
    var colors: ArticleColors { ArticleColors(title, hue: imageHue) }

    private nonisolated(unsafe) static let pictures = NSCache<NSUUID, UIImage>()
    var picture: UIImage? {
        guard let image else { return nil }
        if let known = Self.pictures.object(forKey: id as NSUUID) { return known }
        guard let made = UIImage(data: image) else { return nil }
        Self.pictures.setObject(made, forKey: id as NSUUID)
        return made
    }

    func set(_ article: Article) {
        title = article.title
        text = try? JSONEncoder().encode(article)
        duration = Script.segments(for: article).map(Lab.estimate).reduce(0, +)
        failure = nil
    }
}
