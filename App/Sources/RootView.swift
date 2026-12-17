import SwiftUI

struct RootView: View {
    let library: Library
    let lab: Lab
    let feeds: FeedManager
    @State private var tab = Screen.home
    @State private var showsPlayer = false
    @State private var path: [SavedArticle] = []
    @Namespace private var space

    enum Screen: String { case home, queue, feeds }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house.fill", value: .home) { HomeView(library: library, lab: lab, feeds: feeds, path: $path) }
            Tab("Queue", systemImage: "list.bullet", value: .queue) { QueueView(library: library) }
            Tab("Feeds", systemImage: "dot.radiowaves.left.and.right", value: .feeds) { FeedsView(manager: feeds) }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory(isEnabled: lab.source != nil) {
            MiniPlayer(library: library, lab: lab) { showsPlayer = true }
                .matchedTransitionSource(id: "player", in: space)
        }
        .fullScreenCover(isPresented: $showsPlayer) {
            PlayerView(library: library, lab: lab).navigationTransition(.zoom(sourceID: "player", in: space))
        }
        .tint(.purple)
        .onOpenURL { link in
            if link.isFileURL {
                // A PDF sent with AirDrop, or opened in Readio from Files, Mail or Safari.
                Task {
                    guard let article = await library.receive(link) else { return }
                    showsPlayer = false
                    tab = .home
                    path = [article]
                }
                return
            }
            guard let article = Shelf.article(in: link).flatMap(library.article) else { return }
            showsPlayer = article === library.nowPlaying
            if !showsPlayer {
                tab = .home
                path = [article]
            }
        }
        .alert("Couldn’t Save Library Changes", isPresented: Binding(
            get: { library.storageError != nil }, set: { if !$0 { library.storageError = nil } }
        )) {
            Button("Try Again") { library.persist() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(library.storageError ?? "")
        }
        .alert("Couldn’t Open the File", isPresented: Binding(
            get: { library.openError != nil }, set: { if !$0 { library.openError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.openError ?? "")
        }
        .task { await rehearse() }
    }

    /// Opens a given screen with given links, so the Mac can take screenshots of it.
    private func rehearse() async {
        let env = ProcessInfo.processInfo.environment
        if let links = env["LAB_ADD"]?.split(separator: " ") {
            var saved: [SavedArticle] = []
            for link in links.compactMap({ URL(string: String($0)) }) {
                let article = library.save(link, fetch: false)
                await library.load(article)
                saved.append(article)
            }
            if env["LAB_STATES"] != nil, saved.count > 3 {
                saved[1].playedSeconds = saved[1].duration * 0.4
                library.markPlayed(saved[2])
                library.play(saved[0])
            }
            if env["LAB_QUEUE"] != nil {
                saved.dropFirst().prefix(4).forEach { library.playLast($0) }
                if let first = saved.first { library.play(first) }
            }
        }
        if let screen = env["LAB_SHOW"] {
            if screen == "player" { showsPlayer = true } else { tab = Screen(rawValue: screen) ?? .home }
        }
    }
}

private struct MiniPlayer: View {
    let library: Library
    let lab: Lab
    let open: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: open) {
                HStack(spacing: 10) {
                    if let source = lab.source { Artwork(title: source.article.title, image: source.image, colors: source.colors, size: 32) }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(lab.source?.article.title ?? "").font(.subheadline.weight(.medium))
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .accessibilityHint("Opens the player")
            Button(lab.player.isPlaying ? "Pause" : "Play", systemImage: lab.player.isPlaying ? "pause.fill" : "play.fill") { lab.playOrPause() }
                .font(.title3).contentTransition(.symbolEffect(.replace)).frame(width: 36, height: 44)
            Button("Forward 15 Seconds", systemImage: "goforward.15") { lab.player.skip(15) }
                .font(.title3).frame(width: 36, height: 44)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .padding(.horizontal, 14)
    }

    private var subtitle: String {
        if case .preparing(let what) = lab.state, lab.player.isPlaying { return what + "…" }
        return lab.source?.site ?? ""
    }
}
