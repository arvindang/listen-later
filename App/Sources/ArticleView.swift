import ListenKit
import SwiftUI

struct ArticleView: View {
    let article: SavedArticle
    let library: Library
    @State private var text: Article?
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                header.padding(.bottom, 10)
                if let text {
                    ForEach(Array(text.blocks.enumerated()), id: \.offset) { _, block in
                        if block.type == .heading {
                            Text(block.text).font(.system(.title2, design: .serif, weight: .bold)).padding(.top, 12).accessibilityAddTraits(.isHeader)
                        } else {
                            Text(block.text).font(.system(.title3, design: .serif)).lineSpacing(6)
                        }
                    }
                    .textSelection(.enabled)
                } else if let failure = article.failure {
                    ContentUnavailableView {
                        Label("Couldn’t Load This Article", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(failure)
                    } actions: {
                        Button("Try Again") { Task { await library.load(article) } }.buttonStyle(.borderedProminent)
                        if let url = article.url { Button("Open Original") { openURL(url) } }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                }
            }
            .padding(.horizontal, 22).padding(.bottom, 40)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Menu("More", systemImage: "ellipsis") { ArticleMenu(article: article, library: library) } }
        }
        .task(id: article.isReady) { text = article.article }
    }

    private var header: some View {
        VStack(spacing: 14) {
            Artwork(article, size: 210).shadow(color: .black.opacity(0.2), radius: 18, y: 8)
            VStack(spacing: 6) {
                Text(article.title).font(.title2.bold())
                Text([article.site, article.author == article.site ? nil : article.author].compactMap(\.self).joined(separator: " · "))
                    .font(.headline).foregroundStyle(.purple)
                if let date = article.publishedAt { Text(date, format: .dateTime.day().month(.wide).year()).font(.subheadline).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.center)
            if article.isReady {
                HStack(spacing: 12) {
                    Button { library.play(article) } label: {
                        Label(library.isPlaying(article) ? "Pause" : article.isStarted ? "Resume · \(article.length)" : "Play · \(article.length)",
                              systemImage: library.isPlaying(article) ? "pause.fill" : "play.fill")
                            .font(.headline).frame(maxWidth: 260).padding(.vertical, 5)
                    }
                    .buttonStyle(.borderedProminent)
                    if article !== library.nowPlaying {
                        let queued = article.queueOrder != nil
                        Button(queued ? "Remove from Queue" : "Add to Queue", systemImage: queued ? "checkmark" : "text.badge.plus") {
                            if queued { library.unqueue(article) } else { library.playLast(article) }
                        }
                        .labelStyle(.iconOnly).font(.headline).frame(height: 32).buttonStyle(.bordered)
                        .contentTransition(.symbolEffect(.replace))
                    }
                }
                .buttonBorderShape(.capsule)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }
}
