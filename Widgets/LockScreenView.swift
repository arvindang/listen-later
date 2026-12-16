import SwiftUI
import WidgetKit

struct LockScreenView: View {
    let shelf: Shelf
    let family: WidgetFamily

    var body: some View {
        let item = shelf.items.first
        Group {
            switch family {
            case .accessoryInline:
                Label(item?.title ?? "Nothing to Play", systemImage: "headphones")
            case .accessoryCircular:
                if let item {
                    Button(intent: PlayIntent(item.id, play: !shelf.isPlaying)) {
                        Gauge(value: item.progress) { EmptyView() } currentValueLabel: {
                            Image(systemName: shelf.isPlaying ? "pause.fill" : "play.fill")
                        }
                        .gaugeStyle(.accessoryCircularCapacity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(shelf.isPlaying ? "Pause" : "Play") \(item.title), \(item.detail)")
                } else {
                    Image(systemName: "headphones").font(.title2)
                }
            default:
                VStack(alignment: .leading, spacing: 2) {
                    if let item {
                        Label(item.detail, systemImage: shelf.isPlaying ? "waveform" : "headphones").font(.caption2.weight(.semibold)).widgetAccentable()
                        Text(item.title).font(.headline).lineLimit(item.isStarted ? 1 : 2)
                        if item.isStarted { Gauge(value: item.progress) { EmptyView() }.gaugeStyle(.accessoryLinearCapacity) }
                    } else {
                        Text("Nothing to Play").font(.headline).widgetAccentable()
                        Text("Share an article to Listen Lab.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .widgetURL(item.map { Shelf.link(to: $0.id) })
    }
}
