import ListenKit
import SwiftUI

/// One phrase of the article. The active one fills with white as each word is spoken.
struct PhraseView: View {
    let phrase: Phrase
    let words: [SpokenWord]?
    let player: Player
    let state: Emphasis
    @ScaledMetric(relativeTo: .title) private var size = 29.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    enum Emphasis: Equatable {
        case active
        /// Part of the sentence being read.
        case sentence(isPast: Bool)
        case distant(Int)
        /// The reader is scrolling, so everything is legible.
        case browsing

        var opacity: Double {
            switch self {
            case .active: 1
            case .sentence(let isPast): isPast ? 0.62 : 0.5
            case .distant(let n): max(0.16, 0.4 - 0.06 * Double(n))
            case .browsing: 0.72
            }
        }

        var blur: Double {
            if case .distant(let n) = self { return min(4.5, 0.7 * Double(n)) }
            return 0
        }
    }

    var body: some View {
        Group {
            if state == .active, let words {
                TimelineView(.animation(paused: !player.isPlaying)) { _ in
                    let p = player.position()
                    text.textRenderer(Sweep(filled: filled(p, words), lifts: !reduceMotion))
                }
            } else {
                text.textRenderer(Sweep(filled: nil, lifts: false)).opacity(state.opacity)
            }
        }
        .font(.system(size: phrase.isHeading ? size * 1.12 : size, weight: .bold))
        .foregroundStyle(.white)
        .lineSpacing(1)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .blur(radius: state.blur)
        .scaleEffect(state == .active || reduceMotion ? 1 : 0.97, anchor: .leading)
        .animation(.smooth(duration: 0.45), value: state)
        .contentShape(.rect)
        .accessibilityLabel(phrase.text)
    }

    private var text: Text {
        phrase.words.enumerated().reduce(Text(verbatim: "")) { all, item in
            let gap = item.offset == phrase.words.count - 1 ? "" : " "
            let word = Text(verbatim: item.element + gap).customAttribute(WordPosition(index: item.offset))
            return Text("\(all)\(word)")
        }
    }

    /// Words filled so far, with a fraction for the one being spoken.
    private func filled(_ p: Player.Position, _ words: [SpokenWord]) -> Double {
        if p.segment != phrase.segment { return p.segment > phrase.segment ? Double(phrase.words.count) : 0 }
        let time = p.time + 0.05 * Double(player.speed)
        var sum = 0.0
        for w in words[phrase.range.clamped(to: words.indices)] {
            guard time > w.start else { break }
            sum += min(1, (time - w.start) / max(w.end - w.start, 0.01))
        }
        return sum
    }
}

private struct WordPosition: TextAttribute { let index: Int }

private struct Sweep: TextRenderer {
    /// Nil draws the text plainly.
    let filled: Double?
    let lifts: Bool
    private let waiting = 0.5

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                guard let filled, let word = run[WordPosition.self] else { context.draw(run); continue }
                let part = min(max(filled - Double(word.index), 0), 1)
                var c = context
                if lifts { c.translateBy(x: 0, y: -1.5 * part) }
                if part >= 1 { c.draw(run); continue }
                var base = c
                base.opacity = waiting
                base.draw(run)
                guard part > 0 else { continue }
                let box = run.typographicBounds.rect.insetBy(dx: 0, dy: -4)
                let soft = 14.0
                let edge = box.minX + (box.width + soft) * part
                c.clipToLayer { mask in
                    mask.fill(Path(box), with: .linearGradient(
                        Gradient(colors: [.white, .clear]),
                        startPoint: CGPoint(x: edge - soft, y: 0), endPoint: CGPoint(x: edge, y: 0)))
                }
                c.opacity = 1 - waiting * (1 - part)
                c.draw(run)
            }
        }
    }
}
