import Foundation

/// A link sent from the share sheet, waiting for the app to fetch and store it.
struct SharedItem: Codable, Sendable, Identifiable {
    var id = UUID()
    var url: URL
    var title: String?
    /// The page as Safari had it, so articles behind a login come through in full.
    var html: String?
    var addToQueue = false
    var savedAt = Date.now
    /// A PDF's file name, when this is a PDF waiting in the inbox rather than a link. `url` is then where it was opened from.
    var file: String?
    /// Times the app started reading the PDF, so one that crashes it isn't tried forever.
    var attempts: Int?
}

/// One file per shared link in the App Group folder. The share sheet writes them and the app empties it.
enum Inbox {
    static let group = "group.com.arvindang.readio"

    private static var directory: URL? {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        let folder = root.appending(path: "Inbox", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Writing the same item again replaces it, or brings it back if the app already took it.
    static func save(_ item: SharedItem) throws {
        guard let directory else { throw CocoaError(.fileNoSuchFile) }
        try JSONEncoder().encode(item).write(to: directory.appending(path: "\(item.id).json"), options: .atomic)
    }

    static func all() -> [SharedItem] {
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "json" }.compactMap { try? JSONDecoder().decode(SharedItem.self, from: Data(contentsOf: $0)) }.sorted { $0.savedAt < $1.savedAt }
    }

    static func remove(_ item: SharedItem) {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory.appending(path: "\(item.id).json"))
        if let file = file(for: item) { try? FileManager.default.removeItem(at: file) }
    }

    // MARK: - PDFs

    /// Where a PDF waits until the app has read it.
    static func file(for item: SharedItem) -> URL? {
        guard item.file != nil else { return nil }
        return directory?.appending(path: "\(item.id).pdf")
    }

    /// Copies a PDF into the inbox. Files from iCloud Drive may have to download first, so call this off the main thread.
    static func receive(pdf source: URL, addToQueue: Bool) throws -> SharedItem {
        let item = SharedItem(url: source, addToQueue: addToQueue, file: source.lastPathComponent)
        guard let destination = file(for: item) else { throw CocoaError(.fileNoSuchFile) }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        var coordination: NSError?
        var failure: (any Error)?
        NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &coordination) { readable in
            do { try FileManager.default.copyItem(at: readable, to: destination) } catch { failure = error }
        }
        if let error = coordination ?? failure { throw error }
        do { try save(item) } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return item
    }
}
