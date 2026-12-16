import SwiftData
import SwiftUI

@main
struct ReadioApp: App {
    @State private var session: LibrarySession?
    @Environment(\.scenePhase) private var phase

    init() {
        _session = State(initialValue: try? LibrarySession())
    }

    var body: some Scene {
        WindowGroup {
            if let session {
                RootView(library: session.library, lab: session.library.lab, feeds: session.feeds)
                    .modelContainer(session.store.container)
                    .environment(session.assistant)
                    .task { if !LibrarySession.testing { await session.library.lab.start() } }
                    .onChange(of: phase, initial: true) { _, new in session.phaseChanged(new) }
            } else {
                ContentUnavailableView {
                    Label("Couldn’t Open Your Library", systemImage: "books.vertical")
                } description: {
                    Text("Check available storage and try again. Your library hasn’t been reset.")
                } actions: {
                    Button("Try Again") { session = try? LibrarySession() }
                }
            }
        }
        .backgroundTask(.appRefresh(LibrarySession.refreshID)) { [session] in
            await session?.refreshInBackground()
        }
    }
}
