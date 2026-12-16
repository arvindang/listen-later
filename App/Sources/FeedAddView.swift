import SwiftUI
import UniformTypeIdentifiers

struct AddFeedView: View {
    let manager: FeedManager
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var autoQueue = false
    @State private var choosingFile = false
    @State private var opml: [URL] = []
    @State private var operation: Task<Void, Never>?
    @State private var progress = 0
    @State private var error: String?
    @State private var summary: String?

    var body: some View {
        NavigationStack {
            Form {
                if let summary {
                    Text(summary)
                } else if !opml.isEmpty {
                    Section {
                        if operation != nil {
                            ProgressView(value: Double(progress), total: Double(opml.count)) {
                                Text("Importing \(progress) of \(opml.count)")
                            }
                        } else {
                            Button("Import \(opml.count) \(opml.count == 1 ? "Feed" : "Feeds")") { importAll() }
                        }
                    } footer: {
                        Text("Imported subscriptions start with automatic queueing off.")
                    }
                    Section("Feeds") {
                        ForEach(opml, id: \.self) { site in Text(site.host() ?? "").lineLimit(1) }
                    }
                } else {
                    Section {
                        TextField("Website or feed URL", text: $input)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .onSubmit { follow() }
                        Toggle("Queue New Stories", isOn: $autoQueue)
                    } footer: {
                        Text("Automatically save new stories to your library and add them to the end of your queue. Existing stories stay in Feeds.")
                    }
                    Section {
                        Button("Import OPML", systemImage: "square.and.arrow.down") { choosingFile = true }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .disabled(operation != nil)
            .navigationTitle(opml.isEmpty ? "Follow a Feed" : "Import OPML")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(summary != nil ? "Done" : operation != nil ? "Stop" : "Cancel") {
                        operation?.cancel()
                        dismiss()
                    }
                }
                if opml.isEmpty {
                    ToolbarItem(placement: .confirmationAction) {
                        if operation == nil {
                            Button("Follow") { follow() }.disabled(FeedManager.address(input) == nil)
                        } else {
                            ProgressView()
                        }
                    }
                }
            }
            .interactiveDismissDisabled(operation != nil)
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.xml, UTType(filenameExtension: "opml") ?? .data]) { result in
                operation = Task {
                    defer { operation = nil }
                    do {
                        error = nil
                        opml = try await FeedManager.readOPML(result.get())
                    } catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func follow() {
        guard operation == nil, let url = FeedManager.address(input) else { return }
        error = nil
        operation = Task {
            defer { operation = nil }
            do {
                try await manager.follow(url, autoQueue: autoQueue)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }

    private func importAll() {
        operation = Task {
            defer { operation = nil }
            var added = 0, skipped = 0
            var failed: [String] = []
            await withTaskGroup(of: Outcome.self) { group in
                var pending = opml.makeIterator()
                func enqueue(_ url: URL) {
                    group.addTask { [manager] in
                        do {
                            try await manager.follow(url, autoQueue: false)
                            return .added
                        } catch FeedManager.Issue.duplicate { return .skipped }
                        catch { return .failed(url.host() ?? "") }
                    }
                }
                for _ in 0..<4 { if let url = pending.next() { enqueue(url) } }
                for await result in group {
                    guard !Task.isCancelled else { break }
                    progress += 1
                    switch result {
                    case .added: added += 1
                    case .skipped: skipped += 1
                    case .failed(let site): failed.append(site)
                    }
                    if let url = pending.next() { enqueue(url) }
                }
            }
            summary = "Added \(added). Already following \(skipped)."
            if !failed.isEmpty { error = "Couldn’t import \(failed.count) feeds. \(failed.joined(separator: ", "))" }
        }
    }

    private enum Outcome: Sendable { case added, skipped, failed(String) }
}
