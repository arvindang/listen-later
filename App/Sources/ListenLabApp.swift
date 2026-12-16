import SwiftData
import SwiftUI

@main
struct ListenLabApp: App {
    @State private var lab: Lab
    @State private var library: Library
    private let container: ModelContainer
    @Environment(\.scenePhase) private var phase

    init() {
        // LAB_ADD runs on an empty throwaway library, so test links never reach the real one.
        let test = ProcessInfo.processInfo.environment["LAB_ADD"] != nil
        // Without .none, SwiftData puts the library in the App Group, where iOS can end the app for holding it open in the background.
        container = try! ModelContainer(for: SavedArticle.self, configurations: ModelConfiguration(isStoredInMemoryOnly: test, groupContainer: .none))
        let lab = Lab()
        _lab = State(initialValue: lab)
        _library = State(initialValue: Library(context: container.mainContext, lab: lab))
    }

    var body: some Scene {
        WindowGroup {
            RootView(library: library, lab: lab)
                .task { await lab.start() }
                .onChange(of: phase, initial: true) { _, new in
                    lab.phaseChanged(new)
                    if new == .active { library.refresh() }
                }
        }
        .modelContainer(container)
    }
}
