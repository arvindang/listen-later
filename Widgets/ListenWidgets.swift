import SwiftUI
import WidgetKit

@main
struct ListenWidgets: WidgetBundle {
    var body: some Widget {
        UpNextWidget()
        LockScreenWidget()
    }
}

struct UpNextWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "UpNext", provider: ShelfTimeline()) { UpNextEntryView(entry: $0) }
            .configurationDisplayName("Up Next")
            .description("Play what’s next without opening the app.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}

struct LockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LockScreen", provider: ShelfTimeline()) { LockScreenEntryView(entry: $0) }
            .configurationDisplayName("Listening")
            .description("The article you’re on, and how much is left.")
            .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

private struct UpNextEntryView: View {
    let entry: ShelfEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        UpNextView(shelf: entry.shelf, covers: entry.covers, family: family)
            .containerBackground(for: .widget) { UpNextView.background(entry.shelf) }
    }
}

private struct LockScreenEntryView: View {
    let entry: ShelfEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        LockScreenView(shelf: entry.shelf, family: family).containerBackground(.clear, for: .widget)
    }
}

// MARK: - Timeline

struct ShelfEntry: TimelineEntry {
    let date: Date
    let shelf: Shelf
    let covers: [UUID: UIImage]
}

/// The app asks for a new timeline when something changes; while playing, each minute has its own entry.
struct ShelfTimeline: TimelineProvider {
    func placeholder(in context: Context) -> ShelfEntry { ShelfEntry(date: .now, shelf: .example, covers: [:]) }

    func getSnapshot(in context: Context, completion: @escaping (ShelfEntry) -> Void) {
        let shelf = Shelf.read()
        completion(context.isPreview && shelf.items.isEmpty ? placeholder(in: context) : entry(shelf, at: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ShelfEntry>) -> Void) {
        let shelf = Shelf.read()
        guard let ends = shelf.ends else { return completion(Timeline(entries: [entry(shelf, at: .now)], policy: .never)) }
        let covers = covers(shelf)
        let dates = Array(stride(from: Date.now, to: ends, by: 60).prefix(120))
        var entries = dates.map { ShelfEntry(date: $0, shelf: shelf.at($0), covers: covers) }
        var after = shelf.at(ends)
        after.isPlaying = false
        entries.append(ShelfEntry(date: max(ends, .now), shelf: after, covers: covers))
        completion(Timeline(entries: entries, policy: .never))
    }

    private func entry(_ shelf: Shelf, at date: Date) -> ShelfEntry { ShelfEntry(date: date, shelf: shelf.at(date), covers: covers(shelf)) }

    private func covers(_ shelf: Shelf) -> [UUID: UIImage] {
        shelf.items.reduce(into: [:]) { found, item in
            found[item.id] = Shelf.cover(item.id).flatMap { UIImage(contentsOfFile: $0.path()) }
        }
    }
}

extension Shelf {
    static let example = Shelf(items: [
        ("Your Morning Read", "Saved Article"), ("A Long Story for the Walk", "Saved Article"),
        ("Something You Meant to Read", "Saved Article"), ("One for Later", "Saved Article"),
    ].enumerated().map { i, text in
        Item(id: UUID(), title: text.0, site: text.1, duration: Double(i + 2) * 320, played: i == 0 ? 200 : 0, isStarted: i == 0)
    })
}
