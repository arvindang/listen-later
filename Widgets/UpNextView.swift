import SwiftUI
import WidgetKit

struct UpNextView: View {
    let shelf: Shelf
    let covers: [UUID: UIImage]
    let family: WidgetFamily

    var body: some View {
        Group {
            if let first = shelf.items.first {
                let rest = Array(shelf.items.dropFirst())
                switch family {
                case .systemSmall: small(first)
                case .systemMedium: medium(first, rest)
                case .systemLarge: large(first, rest)
                default: extraLarge(first, rest)
                }
            } else {
                empty
            }
        }
        .foregroundStyle(.white)
        .widgetURL(shelf.items.first.map { Shelf.link(to: $0.id) })
    }

    static func background(_ shelf: Shelf) -> some View {
        let colors = shelf.items.first.map { ArticleColors($0.title, hue: $0.hue) } ?? ArticleColors("", hue: 0.78)
        return LinearGradient(colors: [colors.mid, colors.deep], startPoint: .top, endPoint: .bottom)
    }

    // MARK: - Sizes

    private func small(_ item: Shelf.Item) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            cover(item, 54)
            Spacer(minLength: 6)
            Text(item.title).font(.footnote.weight(.semibold)).lineLimit(2)
            Spacer(minLength: 6)
            PlayButton(item: item, isPlaying: shelf.isPlaying)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func medium(_ item: Shelf.Item, _ rest: [Shelf.Item]) -> some View {
        HStack(spacing: 16) {
            if rest.isEmpty {
                header(item, 124)
            } else {
                small(item)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rest.prefix(3)) { row($0, cover: 36).frame(maxHeight: 48) }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func large(_ item: Shelf.Item, _ rest: [Shelf.Item]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            header(item, 104)
            list(rest, count: 4)
        }
    }

    private func header(_ item: Shelf.Item, _ size: CGFloat) -> some View {
        HStack(spacing: 14) {
            cover(item, size)
            VStack(alignment: .leading, spacing: 4) {
                site(item)
                Text(item.title).font(.headline).lineLimit(2)
                Spacer(minLength: 0)
                PlayButton(item: item, isPlaying: shelf.isPlaying)
            }
            Spacer(minLength: 0)
        }
        .frame(height: size)
    }

    private func extraLarge(_ item: Shelf.Item, _ rest: [Shelf.Item]) -> some View {
        HStack(spacing: 28) {
            VStack(alignment: .leading, spacing: 6) {
                cover(item, 150).padding(.bottom, 6)
                site(item)
                Text(item.title).font(.title3.bold()).lineLimit(2)
                if let excerpt = item.excerpt { Text(excerpt).font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(3) }
                Spacer(minLength: 0)
                PlayButton(item: item, isPlaying: shelf.isPlaying)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            list(rest, count: 5).frame(maxWidth: .infinity)
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "headphones").font(.title2).widgetAccentable()
            Spacer(minLength: 0)
            Text("Nothing to Play").font(.headline)
            Text("Share an article to Readio.").font(.caption).foregroundStyle(.white.opacity(0.75))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    // MARK: - Pieces

    private func list(_ items: [Shelf.Item], count: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Rows keep their place rather than follow their article. A tapped one moves to the top, and
            // if its button went with it the widget would keep showing the old list.
            ForEach(Array(items.prefix(count).enumerated()), id: \.offset) { _, item in
                HStack(spacing: 10) {
                    row(item, cover: 44)
                    Button(intent: PlayIntent(item.id, play: true)) {
                        Image(systemName: "play.fill").font(.footnote).frame(width: 32, height: 32).background(.white.opacity(0.2), in: .circle)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play \(item.title)")
                }
                .frame(maxHeight: 64)
            }
            Spacer(minLength: 0)
        }
    }

    private func row(_ item: Shelf.Item, cover size: CGFloat) -> some View {
        Link(destination: Shelf.link(to: item.id)) {
            HStack(spacing: 10) {
                cover(item, size)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title).font(.footnote.weight(.semibold)).lineLimit(1)
                    Text(item.detail).font(.caption2).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func site(_ item: Shelf.Item) -> some View {
        Text(item.site.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
    }

    private func cover(_ item: Shelf.Item, _ size: CGFloat) -> some View { Cover(item: item, image: covers[item.id], size: size) }
}

extension Shelf.Item {
    var detail: String { isStarted ? shortTime(left) + " left" : shortTime(duration) }
}

private struct Cover: View {
    let item: Shelf.Item
    let image: UIImage?
    let size: CGFloat
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill()
            } else if mode == .fullColor {
                Artwork(title: item.title, colors: ArticleColors(item.title, hue: item.hue), size: size)
            } else {
                Rectangle().fill(.white.opacity(0.2))
                    .overlay { Text(item.title.prefix(1)).font(.system(size: size * 0.6, weight: .bold, design: .serif)) }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: max(6, size * 0.12), style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct PlayButton: View {
    let item: Shelf.Item
    let isPlaying: Bool
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        // Tinted widgets turn every colour white, so a solid button would hide its own label.
        let solid = isPlaying && mode == .fullColor
        Button(intent: PlayIntent(item.id, play: !isPlaying)) {
            HStack(spacing: 6) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                if item.isStarted {
                    Capsule().fill(.primary.opacity(0.3)).frame(width: 26, height: 4)
                        .overlay(alignment: .leading) { Capsule().frame(width: 26 * item.progress, height: 4) }
                }
                Text(item.detail).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 11).frame(height: 30)
            .foregroundStyle(solid ? ArticleColors(item.title, hue: item.hue).deep : .white)
            .background(.white.opacity(solid ? 1 : isPlaying ? 0.35 : item.isStarted ? 0 : 0.22), in: .capsule)
            .overlay { if item.isStarted, !isPlaying { Capsule().strokeBorder(.white.opacity(0.7), lineWidth: 1.5) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(isPlaying ? "Pause" : item.isStarted ? "Resume" : "Play"), \(item.detail)")
    }
}
