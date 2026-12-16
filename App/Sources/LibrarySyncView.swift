import CloudKit
import SwiftUI

struct LibrarySyncView: View {
    let library: Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var account: CKAccountStatus?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label(status, systemImage: library.cloudEnabled && account == .available ? "icloud" : "icloud.slash")
                    if let issue = library.syncIssue {
                        Text(issue).font(.callout).foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("iCloud keeps your saved articles, queue, listening position and feeds up to date across devices. Narrated audio stays on this device.")
                }
                if library.lastImport != nil || library.lastExport != nil {
                    Section("This Session") {
                        if let date = library.lastImport {
                            LabeledContent("Last download") { Text(date, style: .time) }
                        }
                        if let date = library.lastExport {
                            LabeledContent("Last upload") { Text(date, style: .time) }
                        }
                    }
                }
            }
            .navigationTitle("iCloud Sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .task(id: phase) {
                guard library.cloudEnabled, phase == .active else { return }
                do { account = try await CKContainer(identifier: CloudLibrary.identifier).accountStatus() }
                catch { account = .couldNotDetermine }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var status: String {
        guard library.cloudEnabled else { return "Sync unavailable. Changes are saved on this device." }
        guard let account else { return "Checking iCloud…" }
        switch account {
        case .available: return library.syncIssue == nil ? "iCloud Sync is on" : "iCloud Sync needs attention"
        case .noAccount: return "Sign in to iCloud in Settings to sync your library."
        case .restricted: return "iCloud access is restricted on this device."
        default: return "iCloud is temporarily unavailable."
        }
    }
}
