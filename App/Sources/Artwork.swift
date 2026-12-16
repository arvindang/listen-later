import SwiftUI

/// Colours for an article, from its lead image, or from its title if there isn't one.
struct ArticleColors {
    let deep: Color
    let mid: Color
    let bright: Color
    let cool: Color

    init(_ title: String, hue: Double? = nil) {
        let sets: [(Double, Double, Double)] = [
            (0.10, 0.07, 0.62), (0.60, 0.55, 0.75), (0.97, 0.03, 0.72), (0.45, 0.50, 0.60), (0.75, 0.82, 0.95), (0.03, 0.09, 0.90),
        ]
        let seed = title.unicodeScalars.reduce(UInt64(5381)) { ($0 &* 33) ^ UInt64($1.value) }
        let (a, b, c) = hue.map { ($0, $0, ($0 + 0.08).truncatingRemainder(dividingBy: 1)) } ?? sets[Int(seed % UInt64(sets.count))]
        deep = Color(hue: a, saturation: 0.75, brightness: 0.24)
        mid = Color(hue: b, saturation: 0.62, brightness: 0.42)
        bright = Color(hue: b, saturation: 0.55, brightness: 0.86)
        cool = Color(hue: c, saturation: 0.25, brightness: 0.36)
    }
}

struct Backdrop: View {
    let colors: ArticleColors

    var body: some View {
        MeshGradient(width: 3, height: 3, points: [
            [0, 0], [0.5, 0], [1, 0], [0, 0.45], [0.6, 0.5], [1, 0.4], [0, 1], [0.5, 1], [1, 1],
        ], colors: [
            colors.mid, colors.deep, colors.deep, colors.deep, colors.mid, colors.cool, colors.cool, colors.deep, colors.deep,
        ])
        .overlay(.black.opacity(0.18))
        .ignoresSafeArea()
    }
}

struct Artwork: View {
    let title: String
    var image: UIImage?
    let colors: ArticleColors
    /// Fills the width it is given when nil.
    var size: CGFloat?

    var body: some View {
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    MeshGradient(width: 2, height: 2, points: [[0, 0], [1, 0], [0, 1], [1, 1]],
                                 colors: [colors.bright, colors.mid, colors.mid, colors.deep])
                        .overlay(alignment: .bottomLeading) { initial }
                }
            }
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: size.map { max(6, $0 * 0.09) } ?? 12, style: .continuous))
            .accessibilityHidden(true)
    }

    private var initial: some View {
        GeometryReader { geo in
            Text(title.first { $0.isLetter || $0.isNumber }.map(String.init) ?? "")
                .font(.system(size: geo.size.width * 0.62, weight: .bold, design: .serif))
                .foregroundStyle(.white.opacity(0.92))
                .padding(.leading, geo.size.width * 0.12).padding(.bottom, geo.size.width * 0.02)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
    }
}

extension Artwork {
    init(_ article: SavedArticle, size: CGFloat? = nil) {
        self.init(title: article.title, image: article.picture, colors: article.colors, size: size)
    }
}
