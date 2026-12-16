import AppIntents
import Foundation

/// The play button in a widget. iOS runs it inside the app, starting the app in the background if needed.
struct PlayIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play or Pause an Article"
    static let isDiscoverable = false

    @Parameter(title: "Article") var id: String
    @Parameter(title: "Play") var play: Bool

    @MainActor static var perform: @MainActor (UUID, Bool) async -> Void = { _, _ in }

    init() {}
    init(_ id: UUID, play: Bool) {
        self.id = id.uuidString
        self.play = play
    }

    func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: id) { await Self.perform(id, play) }
        return .result()
    }
}
