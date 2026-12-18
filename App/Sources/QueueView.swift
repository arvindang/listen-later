import SwiftData
import SwiftUI

struct QueueView: View {
    let library: Library
    @Query(filter: #Predicate<SavedArticle> { $0.queueOrder != nil }, sort: Library.queueSort) private var queue: [SavedArticle]

    var body: some View {
        NavigationStack {
            List {
                if let playing = library.nowPlaying {
                    Section(library.isPlaying(playing) ? "Now Playing" : "Paused") { row(playing, number: nil) }
                        .listRowBackground(Color.clear)
                }
                if !queue.isEmpty {
                    Section("Up Next · \(total)") {
                        ForEach(Array(queue.enumerated()), id: \.element.id) { index, article in
                            row(article, number: index + 1)
                                .swipeActions { Button("Remove", systemImage: "text.badge.minus", role: .destructive) { library.unqueue(article) } }
                        }
                        .onMove(perform: library.move)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .animation(.default, value: queue.map(\.id))
            .overlay {
                if queue.isEmpty, library.nowPlaying == nil {
                    ContentUnavailableView("Nothing in the Queue", systemImage: "list.bullet",
                                           description: Text("Touch and hold an article, then choose Play Next or Play Last."))
                }
            }
            .ambientBackground()
            .navigationTitle("Queue")
            .toolbar {
                if !queue.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Menu("More", systemImage: "ellipsis") {
                            Button("Clear Queue", systemImage: "text.badge.xmark", role: .destructive, action: library.clearQueue)
                        }
                    }
                }
            }
        }
    }

    private var total: String {
        shortTime(queue.reduce(0) { $0 + $1.secondsLeft })
    }

    private func row(_ article: SavedArticle, number: Int?) -> some View {
        HStack(spacing: 12) {
            if let number { Text("\(number)").font(.headline).monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 22) }
            Button { library.play(article) } label: {
                HStack(spacing: 12) {
                    Artwork(article, size: 56)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(article.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(article.isReady ? article.summary : article.failure == nil ? "Loading…" : "Couldn’t Load")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if number == nil {
                        Image(systemName: library.isPlaying(article) ? "pause.fill" : "play.fill").font(.title3).foregroundStyle(.purple)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if number != nil { Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true) }
        }
        .contextMenu { ArticleMenu(article: article, library: library) }
    }
}
