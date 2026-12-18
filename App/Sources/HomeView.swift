import SwiftData
import SwiftUI

struct HomeView: View {
    let library: Library
    let lab: Lab
    let feeds: FeedManager
    @Binding var path: [SavedArticle]
    @Query(sort: \SavedArticle.savedAt, order: .reverse) private var articles: [SavedArticle]
    @State private var adding = false
    @State private var clearing = false
    @State private var showingSync = false
    @State private var showingAssistant = false
    @State private var followingFeed = false
    @State private var managingFeeds = false
    @Environment(\.dynamicTypeSize) private var type

    /// What you started, then the queue.
    private var upNext: [SavedArticle] {
        let started = articles.filter { $0.isStarted && $0.queueOrder == nil && $0.isReady }.sorted { ($0.playedAt ?? .distantPast) > ($1.playedAt ?? .distantPast) }
        let queued = articles.filter { $0.queueOrder != nil && $0.isReady }.sorted(using: Library.queueSort)
        return started.prefix(3) + queued
    }

    var body: some View {
        let played = articles.count(where: \.isPlayed)
        NavigationStack(path: $path) {
            Group {
                if articles.isEmpty { EmptyLibrary { adding = true } } else { feed }
            }
            .ambientBackground()
            .navigationTitle("Home")
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Menu("Add", systemImage: "plus") {
                        Button("Add Article", systemImage: "doc.badge.plus") { adding = true }
                        Button("Follow a Feed", systemImage: "dot.radiowaves.left.and.right") { followingFeed = true }
                    }
                    Menu("More", systemImage: "ellipsis") {
                        VoicePicker(lab: lab)
                        Button("Manage Feeds", systemImage: "list.bullet.rectangle") { managingFeeds = true }
                        Divider()
                        Button("iCloud Sync", systemImage: library.syncIssue == nil ? "icloud" : "exclamationmark.icloud") { showingSync = true }
                        Button("Connect an AI Assistant", systemImage: "sparkles") { showingAssistant = true }
                        Button("Clear All Played", systemImage: "trash", role: .destructive) { clearing = true }.disabled(played == 0)
                    }
                    .confirmationDialog("Delete \(played) played \(played == 1 ? "article" : "articles")?", isPresented: $clearing, titleVisibility: .visible) {
                        Button("Clear All Played", role: .destructive, action: library.clearPlayed)
                    } message: {
                        Text("They’ll be removed from your library\(library.cloudEnabled ? " on all your devices" : ""). This can’t be undone.")
                    }
                }
            }
            .navigationDestination(for: SavedArticle.self) { ArticleView(article: $0, library: library) }
            .navigationDestination(isPresented: $managingFeeds) { ManageFeedsView(manager: feeds) }
            .sheet(isPresented: $adding) { AddView(library: library) }
            .sheet(isPresented: $followingFeed) { AddFeedView(manager: feeds) }
            .sheet(isPresented: $showingSync) { LibrarySyncView(library: library) }
            .sheet(isPresented: $showingAssistant) { AssistantView() }
        }
    }

    private var feed: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VoiceChip(lab: lab).padding(.horizontal, 20)
                if !upNext.isEmpty {
                    heading("Up Next")
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            ForEach(upNext) { article in
                                NavigationLink(value: article) { UpNextCard(article: article, library: library) }.buttonStyle(.plain)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .contentMargins(.horizontal, 20, for: .scrollContent)
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
                    .padding(.bottom, 18)
                }
                heading("Recently Saved")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: type.isAccessibilitySize ? 260 : 150, maximum: 260), spacing: 16, alignment: .top)], spacing: 22) {
                    ForEach(articles) { article in
                        NavigationLink(value: article) { Tile(article: article, library: library) }
                            .buttonStyle(.plain)
                            .contextMenu { ArticleMenu(article: article, library: library) }
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.vertical, 8)
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.title2.bold()).padding(.horizontal, 20).accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Cards

private struct UpNextCard: View {
    let article: SavedArticle
    let library: Library
    @ScaledMetric(relativeTo: .headline) private var textHeight = 148.0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 190)
                .overlay { Artwork(title: article.title, image: article.picture, colors: article.colors).scaledToFill() }
                .clipped()
            VStack(alignment: .leading, spacing: 5) {
                Text(article.site.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                Text(article.title).font(.headline).lineLimit(3)
                if let excerpt = article.excerpt { Text(excerpt).font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(3) }
                Spacer(minLength: 0)
            }
            .frame(height: textHeight, alignment: .top)
            .clipped()
            .padding(.horizontal, 16).padding(.top, 14)
            HStack {
                PlayPill(article: article, library: library, onColor: true)
                Spacer()
                Menu { ArticleMenu(article: article, library: library) } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.bold)).frame(width: 44, height: 44).contentShape(.rect)
                }
                .accessibilityLabel("More")
            }
            .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 8)
        }
        .foregroundStyle(.white)
        .frame(width: 264)
        .background(article.colors.deep.mix(with: article.colors.mid, by: 0.5))
        .clipShape(.rect(cornerRadius: 22, style: .continuous))
    }
}

private struct Tile: View {
    let article: SavedArticle
    let library: Library

    var body: some View {
        let state = library.state(of: article)
        VStack(alignment: .leading, spacing: 8) {
            Artwork(article)
                .opacity(state == .played ? 0.45 : 1)
                .overlay {
                    if !article.isReady {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.black.opacity(0.4))
                        if article.failure == nil { ProgressView().tint(.white) } else {
                            Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(.white)
                        }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    switch state {
                    case .new: EmptyView()
                    case .playing: badge("waveform").symbolEffect(.variableColor.iterative)
                    case .paused: badge("pause.fill")
                    case .played: badge("checkmark")
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(article.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    .foregroundStyle(state == .played ? .secondary : .primary)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func badge(_ icon: String) -> some View {
        Image(systemName: icon).font(.footnote.bold()).foregroundStyle(.white)
            .frame(width: 32, height: 32).background(.black.opacity(0.55), in: .circle).padding(8)
    }

    private var detail: String {
        if article.failure != nil { return "Couldn’t Load" }
        return article.isReady ? article.summary : "Loading…"
    }
}

extension Artwork {
    init(_ article: SavedArticle, size: CGFloat? = nil) {
        self.init(title: article.title, image: article.picture, colors: article.colors, size: size)
    }
}

extension SavedArticle {
    var length: String {
        if isPlayed { return "Played" }
        let time = shortTime(secondsLeft)
        return isStarted ? time + " left" : time
    }

    var summary: String { [site, length].filter { !$0.isEmpty }.joined(separator: " · ") }
}

struct PlayPill: View {
    let article: SavedArticle
    let library: Library
    var onColor = false

    var body: some View {
        let state = library.state(of: article)
        Button { library.play(article) } label: {
            HStack(spacing: 7) {
                Image(systemName: state.icon).contentTransition(.symbolEffect(.replace))
                if state == .playing || state == .paused {
                    Capsule().fill(.primary.opacity(0.25)).frame(width: 34, height: 4)
                        .overlay(alignment: .leading) { Capsule().frame(width: 34 * article.progress, height: 4) }
                }
                Text(article.length).monospacedDigit()
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 13).frame(minHeight: 32)
            .foregroundStyle(foreground(state))
            .background(background(state), in: .capsule)
            .overlay { if state == .paused { Capsule().strokeBorder(tint.opacity(0.7), lineWidth: 1.5) } }
            .contentShape(.capsule.inset(by: -6))
            .animation(.default, value: state)
        }
        .buttonStyle(.plain)
        .disabled(!article.isReady)
        .accessibilityLabel("\(state.action), \(article.length)")
    }

    private var tint: Color { onColor ? .white : .purple }

    private func foreground(_ state: Library.PlayState) -> Color {
        switch state {
        case .new: tint
        case .playing: onColor ? article.colors.deep : .white
        case .paused: tint
        case .played: onColor ? .white.opacity(0.7) : .secondary
        }
    }

    private func background(_ state: Library.PlayState) -> Color {
        switch state {
        case .new: tint.opacity(onColor ? 0.22 : 0.14)
        case .playing: tint
        case .paused, .played: .clear
        }
    }
}

extension Library.PlayState {
    var icon: String {
        switch self {
        case .new, .paused: "play.fill"
        case .playing: "pause.fill"
        case .played: "checkmark"
        }
    }

    var action: String {
        switch self {
        case .new: "Play"
        case .playing: "Pause"
        case .paused: "Resume"
        case .played: "Play Again"
        }
    }
}

struct ArticleMenu: View {
    let article: SavedArticle
    let library: Library
    @Environment(\.openURL) private var openURL

    var body: some View {
        if article.isReady {
            Button(library.isPlaying(article) ? "Pause" : "Play", systemImage: library.isPlaying(article) ? "pause" : "play") { library.play(article) }
            if article !== library.nowPlaying {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { library.playNext(article) }
                Button("Play Last", systemImage: "text.line.last.and.arrowtriangle.forward") { library.playLast(article) }
            }
            if article.queueOrder != nil { Button("Remove from Queue", systemImage: "text.badge.minus") { library.unqueue(article) } }
            if article.isPlayed {
                Button("Mark as Unplayed", systemImage: "circle") { library.markUnplayed(article) }
            } else {
                Button("Mark as Played", systemImage: "checkmark.circle") { library.markPlayed(article) }
            }
        } else if article.failure != nil, !article.link.isEmpty {
            Button("Try Again", systemImage: "arrow.clockwise") { Task { _ = await library.load(article) } }
        }
        if let url = article.url, url.scheme != nil {
            Divider()
            Button("Open Original", systemImage: "safari") { openURL(url) }
            ShareLink(item: url)
        }
        Divider()
        Button("Delete from Library", systemImage: "trash", role: .destructive) { library.delete(article) }
    }
}

// MARK: - Adding

private struct EmptyLibrary: View {
    let add: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Image(systemName: "headphones").font(.system(size: 54)).foregroundStyle(.purple).padding(.top, 48)
                VStack(spacing: 8) {
                    Text("Save Something to Listen To").font(.title2.bold())
                    Text("Send articles here from Safari, X or any app with a Share button.").foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                VStack(alignment: .leading, spacing: 20) {
                    step("square.and.arrow.up", "Tap Share", "On any article or post.")
                    step("ellipsis", "Choose Readio", "The first time, tap More at the end of the app row to find it.")
                    step("play.fill", "Come Back and Press Play", "Articles are read aloud on your device, even offline.")
                }
                .padding(20)
                .frame(maxWidth: 440, alignment: .leading)
                .background(.fill.quaternary, in: .rect(cornerRadius: 22, style: .continuous))
                Button(action: add) { Text("Paste a Link").font(.headline).padding(.horizontal, 12).padding(.vertical, 4) }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
        }
    }

    private func step(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.headline).foregroundStyle(.purple).frame(width: 28).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AddView: View {
    let library: Library
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var link: URL? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !typed.contains(where: \.isWhitespace), typed.contains(".") else { return nil }
        guard let url = URL(string: typed.contains("://") ? typed : "https://" + typed), url.scheme?.hasPrefix("http") == true, url.host() != nil else { return nil }
        return url
    }

    var body: some View {
        NavigationStack {
            TextField("Paste a link, or the text of an article", text: $text, axis: .vertical)
                .focused($focused)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(20)
                .frame(maxHeight: .infinity, alignment: .top)
                .navigationTitle("Add Article").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add") {
                            if let link { library.save(link) } else { library.save(text: text) }
                            dismiss()
                        }
                        .disabled(link == nil && text.split(whereSeparator: \.isWhitespace).count < 5)
                    }
                }
        }
        .onAppear { focused = true }
        .presentationDetents([.medium, .large])
    }
}
