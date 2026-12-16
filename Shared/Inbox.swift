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
}

/// One file per shared link in the App Group folder. The share sheet writes them and the app empties it.
enum Inbox {
    static let group = "group.com.arvindang.listenlab"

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
        return files.compactMap { try? JSONDecoder().decode(SharedItem.self, from: Data(contentsOf: $0)) }.sorted { $0.savedAt < $1.savedAt }
    }

    static func remove(_ item: SharedItem) {
        guard let directory else { return }
        try? FileManager.default.removeItem(at: directory.appending(path: "\(item.id).json"))
    }
}
