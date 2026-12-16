import SwiftUI
import UIKit

/// More ▸ Connect an AI Assistant.
struct AssistantView: View {
    @Environment(Assistant.self) private var assistant
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingNewAddress = false
    @State private var confirmingTurnOff = false
    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                if assistant.isConnected, let address = assistant.mcpUrl {
                    connected(address)
                } else {
                    off
                }
                if let error = assistant.lastError {
                    Text(error).foregroundStyle(.red)
                }
            }
            .navigationTitle("AI Assistant")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .confirmationDialog("Get a new address?", isPresented: $confirmingNewAddress, titleVisibility: .visible) {
                Button("Get a New Address") { Task { await assistant.rotate() } }
            } message: {
                Text("The current address stops working right away. You’ll need to paste the new one into your assistant.")
            }
            .confirmationDialog("Turn off AI assistants?", isPresented: $confirmingTurnOff, titleVisibility: .visible) {
                Button("Turn Off", role: .destructive) { Task { await assistant.turnOff() } }
            } message: {
                Text("The address stops working on all your devices, and anything waiting for Readio is deleted from the server.")
            }
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        }
        .onAppear {
            assistant.lastError = nil
            assistant.reload()
        }
    }

    private var off: some View {
        Group {
            Section {
                Label {
                    Text("Let Claude, ChatGPT or another AI assistant add articles and feeds to Readio. Readio gives you a private address to paste into the assistant. Anyone with it can add to your Readio, nothing more.")
                } icon: {
                    Image(systemName: "sparkles").foregroundStyle(.purple)
                }
            } footer: {
                Text("Your library stays in your iCloud. Readio’s server only sees the links your assistant sends.")
            }
            Section {
                Button {
                    Task { await assistant.turnOn() }
                } label: {
                    HStack {
                        Text("Turn On")
                        Spacer()
                        if assistant.busy { ProgressView() }
                    }
                }
                .disabled(assistant.busy)
            }
        }
    }

    private func connected(_ address: String) -> some View {
        Group {
            Section {
                Text(address)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Button(copied ? "Copied" : "Copy Address", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = address
                    copied = true
                }
                if let url = URL(string: address) {
                    ShareLink(item: url) { Label("Share Address", systemImage: "square.and.arrow.up") }
                }
            } header: {
                Text("Your Private Address")
            } footer: {
                Text("Anyone with this address can add to your Readio, nothing more.")
            }
            Section {
                step("Claude", "Customize ▸ Connectors ▸ Add custom connector. Paste the address and choose No sign-in.")
                step("ChatGPT", "Settings ▸ Apps & Connectors ▸ Create. Paste the address and choose No authentication. If Create is missing, turn on Developer Mode under Advanced.")
            } header: {
                Text("Add It to Your Assistant")
            } footer: {
                Text("Then ask it to “add this article to Readio” or “follow this blog”. Requests arrive next time Readio opens.")
            }
            Section {
                Button {
                    confirmingNewAddress = true
                } label: {
                    HStack {
                        Text("Get a New Address")
                        Spacer()
                        if assistant.busy { ProgressView() }
                    }
                }
                Button("Turn Off", role: .destructive) { confirmingTurnOff = true }
            }
            .disabled(assistant.busy)
        }
    }

    private func step(_ app: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(app).font(.headline)
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
