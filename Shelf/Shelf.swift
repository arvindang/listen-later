import Foundation

/// What the widgets show. The app writes it to the App Group folder; widgets can't open the library itself.
struct Shelf: Codable, Sendable {
    struct Item: Codable, Sendable, Identifiable, Equatable {
        var id: UUID
        var title: String
        var site: String
        var excerpt: String?
        var hue: Double?
        var duration: Double
        var played: Double
        var isStarted: Bool

        var left: Double { max(0, duration - played) }
        var progress: Double { duration > 0 ? min(1, played / duration) : 0 }
    }

    /// What's playing or paused first, then what you started, the queue, and the newest unplayed articles.
    var items: [Item] = []
    /// Whether the first item is playing.
    var isPlaying = false
    var speed = 1.0
    var asOf = Date.now

    static let limit = 8

    /// When the first item ends if nothing interrupts it.
    var ends: Date? {
        guard isPlaying, let first = items.first else { return nil }
        return asOf.addingTimeInterval(first.left / speed)
    }

    /// The shelf as it will be later, if it keeps playing.
    func at(_ date: Date) -> Shelf {
        guard isPlaying, !items.isEmpty else { return self }
        var later = self
        later.items[0].played = min(items[0].duration, items[0].played + date.timeIntervalSince(asOf) * speed)
        later.asOf = date
        return later
    }

    /// Whether a widget would look the same, so it isn't redrawn at every sentence.
    func looksLike(_ other: Shelf) -> Bool {
        guard isPlaying == other.isPlaying, speed == other.speed, items.count == other.items.count else { return false }
        let now = other.at(asOf)
        return zip(items, now.items).allSatisfy { a, b in
            a.id == b.id && a.title == b.title && a.hue == b.hue && a.isStarted == b.isStarted && abs(a.left - b.left) < 20
        }
    }

    // MARK: - Files

    private static var directory: URL? {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Inbox.group) else { return nil }
        let folder = root.appending(path: "Shelf", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func read() -> Shelf {
        guard let directory, let data = try? Data(contentsOf: directory.appending(path: "shelf.json")) else { return Shelf() }
        return (try? JSONDecoder().decode(Shelf.self, from: data)) ?? Shelf()
    }

    func write() {
        guard let directory = Self.directory, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: directory.appending(path: "shelf.json"), options: .atomic)
    }

    static func cover(_ id: UUID) -> URL? { directory?.appending(path: "\(id).jpg") }

    static func removeCovers(except kept: Set<UUID>) {
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        for file in files where file.pathExtension == "jpg" && !kept.contains(where: { $0.uuidString == file.deletingPathExtension().lastPathComponent }) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: - Links

    static func link(to id: UUID) -> URL { URL(string: "listenlab://article/\(id)")! }
    static func article(in link: URL) -> UUID? { link.scheme == "listenlab" ? UUID(uuidString: link.lastPathComponent) : nil }
}

func shortTime(_ seconds: Double) -> String {
    Duration.seconds(max(60, seconds)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
}
