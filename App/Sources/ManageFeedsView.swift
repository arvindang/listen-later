import SwiftData
import SwiftUI

struct ManageFeedsView: View {
    let manager: FeedManager
    @Query private var feeds: [FeedSubscription]
    @State private var removing: FeedSubscription?
    @State private var renaming: FeedSubscription?
    @State private var name = ""
    @State private var adding = false

    init(manager: FeedManager) {
        self.manager = manager
    }

    private var sorted: [FeedSubscription] {
        feeds.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }

    var body: some View {
        List {
            ForEach(sorted) { feed in
                NavigationLink {
                    FeedSettingsView(manager: manager, feed: feed)
                } label: {
                    ManagedFeedRow(feed: feed, failure: manager.failures[feed.url],
                                   refreshing: manager.refreshing.contains(feed.url))
                }
                .swipeActions {
                    Button("Unfollow", systemImage: "trash") { removing = feed }.tint(.red)
                }
                .swipeActions(edge: .leading) {
                    Button(feed.isPaused ? "Resume" : "Pause", systemImage: feed.isPaused ? "play" : "pause") {
                        manager.setPaused(!feed.isPaused, for: feed)
                    }
                    .tint(.purple)
                }
                .contextMenu {
                    Button("Rename", systemImage: "pencil") {
                        name = feed.customTitle ?? ""
                        renaming = feed
                    }
                    Button(feed.isPaused ? "Resume Updates" : "Pause Updates", systemImage: feed.isPaused ? "play" : "pause") {
                        manager.setPaused(!feed.isPaused, for: feed)
                    }
                    Button("Unfollow", systemImage: "trash", role: .destructive) { removing = feed }
                }
            }
            .listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .overlay {
            if feeds.isEmpty {
                ContentUnavailableView {
                    Label("No Feeds", systemImage: "dot.radiowaves.left.and.right")
                } description: {
                    Text("Feeds you follow appear here.")
                } actions: {
                    Button("Follow a Feed") { adding = true }.buttonStyle(.borderedProminent)
                }
            }
        }
        .ambientBackground()
        .navigationTitle("Manage Feeds")
        .refreshable { await manager.refresh() }
        .sheet(isPresented: $adding) { AddFeedView(manager: manager) }
        .alert("Rename Feed", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
               presenting: renaming) { feed in
            TextField(feed.title.isEmpty ? "Name" : feed.title, text: $name)
            Button("Save") { manager.rename(feed, to: name) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Leave the name empty to use the feed’s own title.")
        }
        .unfollowConfirmation($removing, manager: manager)
    }
}

private struct ManagedFeedRow: View {
    let feed: FeedSubscription
    let failure: String?
    let refreshing: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(feed.displayTitle).font(.headline).lineLimit(2)
                Group {
                    if let failure {
                        Text(failure)
                    } else if feed.isPaused {
                        Text("Paused")
                    } else if let last = feed.lastFetchedAt {
                        Text("Updated \(last, style: .relative) ago")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            }
            Spacer()
            if refreshing {
                ProgressView()
            } else if feed.isPaused {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Paused")
            }
        }
        .padding(.vertical, 2)
    }
}

private struct FeedSettingsView: View {
    let manager: FeedManager
    let feed: FeedSubscription
    @State private var name: String
    @State private var removing: FeedSubscription?
    @Environment(\.dismiss) private var dismiss

    init(manager: FeedManager, feed: FeedSubscription) {
        self.manager = manager
        self.feed = feed
        _name = State(initialValue: feed.customTitle ?? "")
    }

    var body: some View {
        Form {
            Section("Name") {
                TextField(feed.title.isEmpty ? "Name" : feed.title, text: $name)
                    .submitLabel(.done)
                    .onSubmit { manager.rename(feed, to: name) }
            }
            Section {
                Toggle("Queue New Stories", isOn: Binding(get: { feed.autoQueue },
                                                          set: { manager.setAutoQueue($0, for: feed) }))
                Toggle("Pause Updates", isOn: Binding(get: { feed.isPaused },
                                                      set: { manager.setPaused($0, for: feed) }))
            } footer: {
                Text("Paused feeds aren’t checked for new stories until you resume them.")
            }
            Section {
                if manager.refreshing.contains(feed.url) {
                    HStack {
                        Text("Refreshing…").foregroundStyle(.secondary)
                        Spacer()
                        ProgressView()
                    }
                } else {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await manager.refresh(feed) } }
                }
            } footer: {
                if let failure = manager.failures[feed.url] {
                    Text(failure)
                } else if let last = feed.lastFetchedAt {
                    Text("Updated \(last, style: .relative) ago")
                }
            }
            Section {
                Button("Unfollow", role: .destructive) { removing = feed }
            }
        }
        .navigationTitle(feed.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { manager.rename(feed, to: name) }
        .unfollowConfirmation($removing, manager: manager) { dismiss() }
    }
}

private extension View {
    func unfollowConfirmation(_ removing: Binding<FeedSubscription?>, manager: FeedManager,
                              then done: @escaping () -> Void = {}) -> some View {
        confirmationDialog("Unfollow \(removing.wrappedValue?.displayTitle ?? "this feed")?",
                           isPresented: Binding(get: { removing.wrappedValue != nil },
                                                set: { if !$0 { removing.wrappedValue = nil } }),
                           titleVisibility: .visible, presenting: removing.wrappedValue) { feed in
            Button("Unfollow", role: .destructive) {
                manager.unsubscribe(feed)
                done()
            }
        } message: { _ in
            Text("This removes its stories from Feeds. Saved and queued articles stay in your library.")
        }
    }
}
