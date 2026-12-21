import SwiftUI

/// A soft dawn-to-dusk wash behind the main screens, so they never sit on flat white or black.
/// Light is a pale sky fading to blush; dark is a night navy fading to plum.
struct AmbientBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LinearGradient(stops: scheme == .dark ? Self.dusk : Self.dawn, startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea()
    }

    private static let dawn: [Gradient.Stop] = [
        .init(color: Color(red: 0.86, green: 0.90, blue: 0.96), location: 0),
        .init(color: Color(red: 0.95, green: 0.94, blue: 0.97), location: 0.45),
        .init(color: Color(red: 0.97, green: 0.92, blue: 0.94), location: 1),
    ]

    private static let dusk: [Gradient.Stop] = [
        .init(color: Color(red: 0.04, green: 0.08, blue: 0.13), location: 0),
        .init(color: Color(red: 0.08, green: 0.08, blue: 0.15), location: 0.5),
        .init(color: Color(red: 0.19, green: 0.12, blue: 0.19), location: 1),
    ]
}

extension View {
    /// Puts the ambient gradient behind a screen, clearing a list's own background so it shows through.
    func ambientBackground() -> some View {
        scrollContentBackground(.hidden).background { AmbientBackground() }
    }
}
