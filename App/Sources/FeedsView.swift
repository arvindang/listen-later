import SwiftData
import SwiftUI

struct FeedsView: View {
    let manager: FeedManager
    @Query(sort: \FeedSubscription.title) private var feeds: [FeedSubscription]
    @Query(filter: #Predicate<FeedStory> { $0.dismissedAt == nil }, sort: \FeedStory.sortDate, order: .reverse)
    private var stories: [FeedStory]
    @State private var filter: String?
    @State private var adding = false
    @State private var article: SavedArticle?
    @State private var request: UUID?
    @State private var status: String?

    var body: some View {
        NavigationStack {
            inbox
                .ambientBackground()
                .navigationTitle("Feeds")
                .toolbar {
                    if !feeds.isEmpty {
                        ToolbarItem(placement: .topBarLeading) {
                            Menu {
                                Picker("Feed", selection: $filter) {
                                    Text("All Feeds").tag(nil as String?)
                                    ForEach(feeds.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }) { feed in
                                        Text(feed.displayTitle).tag(Optional(feed.url))
                                    }
                                }
                            } label: {
                                Label("Filter Feeds", systemImage: filter == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                            }
                        }
                        ToolbarItem(placement: .primaryAction) {
                            NavigationLink {
                                ManageFeedsView(manager: manager)
                            } label: {
                                Label("Manage Feeds", systemImage: manager.failures.isEmpty ? "list.bullet.rectangle" : "exclamationmark.triangle")
                            }
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Follow a Feed", systemImage: "plus") { adding = true }
                    }
                }
                .navigationDestination(item: $article) { ArticleView(article: $0, library: manager.library) }
                .sheet(isPresented: $adding) { AddFeedView(manager: manager) }
                .onChange(of: feeds.map(\.url)) { _, options in
                    if let filter, !options.contains(filter) { self.filter = nil }
                }
                .onDisappear { request = nil }
                .alert("Feeds", isPresented: Binding(get: { manager.notice != nil }, set: { if !$0 { manager.notice = nil } })) {
                    Button("OK", role: .cancel) {}
                } message: { Text(manager.notice ?? "") }
        }
    }

    @ViewBuilder private var inbox: some View {
        let titles = Dictionary(feeds.map { ($0.url, $0.displayTitle) }, uniquingKeysWith: { first, _ in first })
        let visible = inboxStories(titles: titles)
        if feeds.isEmpty {
            ContentUnavailableView {
                Label("Follow a Feed", systemImage: "dot.radiowaves.left.and.right")
            } description: {
                Text("New stories arrive here. Save the ones you want to read or listen to.")
            } actions: {
                Button("Add Feed or Import OPML") { adding = true }.buttonStyle(.borderedProminent)
            }
        } else {
            List {
                Group {
                    if let filter { Text(titles[filter] ?? "").font(.headline).foregroundStyle(.secondary) }
                    if !manager.failures.isEmpty {
                        NavigationLink { ManageFeedsView(manager: manager) } label: {
                            Label("Some feeds couldn’t refresh", systemImage: "exclamationmark.triangle").font(.subheadline)
                        }
                    }
                    if let status {
                        HStack {
                            Text(status).font(.subheadline)
                            Spacer()
                            Button("Dismiss", systemImage: "xmark") { self.status = nil }.labelStyle(.iconOnly)
                        }
                        .buttonStyle(.borderless)
                    }
                    if visible.isEmpty {
                        ContentUnavailableView("You’re Caught Up", systemImage: "checkmark.circle",
                                               description: Text("Pull down to check for new stories."))
                            .listRowSeparator(.hidden)
                    } else {
                        ForEach(visible) { story in
                            let busy = manager.importing.contains(story.link)
                            FeedStoryRow(story: story, source: titles[story.feedURL] ?? "", busy: busy) { action in
                                perform(action, story: story)
                            }
                            .disabled(busy)
                            .swipeActions {
                                Button("Dismiss", systemImage: "checkmark", role: .destructive) { manager.dismiss(story) }
                                    .disabled(busy)
                            }
                            .swipeActions(edge: .leading) {
                                Button("Save", systemImage: "bookmark") { perform(.save, story: story) }.tint(.purple).disabled(busy)
                            }
                        }
                    }
                }
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .refreshable { await manager.refresh() }
        }
    }

    private func inboxStories(titles: [String: String]) -> [FeedStory] {
        var seen = Set<String>()
        return stories.filter {
            titles[$0.feedURL] != nil && (filter == nil || $0.feedURL == filter) && seen.insert($0.link).inserted
        }
    }

    private func perform(_ action: StoryAction, story: FeedStory) {
        if action == .dismiss { manager.dismiss(story); return }
        status = nil
        let id = UUID()
        if action == .read || action == .play { request = id }
        Task {
            do {
                guard let saved = try await manager.save(story, queue: action == .queue) else { return }
                if action == .save || action == .queue {
                    status = saved.failure ?? (action == .queue ? "Added to Queue" : "Saved to Library")
                } else if request == id {
                    if action == .play, saved.isReady {
                        if !manager.library.isPlaying(saved) { manager.library.play(saved) }
                    } else {
                        article = saved
                    }
                }
            } catch { manager.notice = error.localizedDescription }
        }
    }
}

private enum StoryAction { case save, read, play, queue, dismiss }

private struct FeedStoryRow: View {
    let story: FeedStory
    let source: String
    let busy: Bool
    let perform: (StoryAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(source).fontWeight(.semibold).foregroundStyle(.purple).lineLimit(1)
                Spacer()
                if let date = story.publishedAt { Text(date, style: .relative).foregroundStyle(.secondary) }
            }
            .font(.caption)
            Button { perform(.read) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(story.title).font(.headline)
                    if let excerpt = story.excerpt, !excerpt.isEmpty {
                        Text(excerpt).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Saves this story to your library and opens the reader")
            HStack(spacing: 14) {
                if busy {
                    ProgressView().controlSize(.small)
                    Text("Saving…").foregroundStyle(.secondary)
                } else {
                    Button("Play", systemImage: "play.fill") { perform(.play) }
                    Button("Save", systemImage: "bookmark") { perform(.save) }
                    Spacer()
                    Menu("More", systemImage: "ellipsis") {
                        Button("Add to Queue", systemImage: "text.badge.plus") { perform(.queue) }
                        if let url = FeedManager.address(story.link) {
                            Link("Open Original", destination: url)
                        }
                        Button("Dismiss", systemImage: "checkmark") { perform(.dismiss) }
                    }
                    .labelStyle(.iconOnly)
                }
            }
            .font(.subheadline.weight(.medium))
            .buttonStyle(.borderless)
            .frame(minHeight: 32)
        }
        .padding(.vertical, 6)
    }
}
