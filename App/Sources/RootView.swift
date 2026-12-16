import SwiftUI

struct RootView: View {
    let library: Library
    let lab: Lab
    @State private var tab = Screen.home
    @State private var showsPlayer = false
    @Namespace private var space

    enum Screen: String { case home, queue }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Home", systemImage: "house.fill", value: .home) { HomeView(library: library) }
            Tab("Queue", systemImage: "list.bullet", value: .queue) { QueueView(library: library) }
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
            if env["LAB_QUEUE"] != nil {
                saved.dropFirst().prefix(4).forEach(library.playLast)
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
