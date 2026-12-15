import SwiftUI

@main
struct ListenLabApp: App {
    @State private var lab = Lab()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            LabView(lab: lab)
                .task { await lab.start() }
                .onChange(of: phase) { _, new in lab.phaseChanged(new) }
        }
    }
}
