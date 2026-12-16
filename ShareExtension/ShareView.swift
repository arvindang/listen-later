import SwiftUI

struct ShareView: View {
    let model: ShareModel
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var width

    private var visible: Bool { shown && !model.closing }

    var body: some View {
        ZStack(alignment: width == .regular ? .center : .bottom) {
            Color.clear.contentShape(.rect)
                .onTapGesture { model.close() }
                .accessibilityHidden(true)
            ShareCard(model: model)
                .frame(maxWidth: 440)
                .padding(12)
                .opacity(visible ? 1 : 0)
                .offset(y: visible || reduceMotion ? 0 : 60)
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: model.closing ? 0.2 : 0.35), value: visible)
        .allowsHitTesting(!model.closing)
        .onAppear { shown = true }
    }
}

private struct ShareCard: View {
    let model: ShareModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.scrollBounceBehavior(.basedOnSize)
        }
        .background(.regularMaterial, in: .rect(cornerRadius: 32, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 32, style: .continuous).strokeBorder(.primary.opacity(0.08), lineWidth: 0.5) }
        .clipShape(.rect(cornerRadius: 32, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 30, y: 10)
        .contentShape(.rect(cornerRadius: 32))
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: model.status)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { model.close() }
    }

    @ViewBuilder private var content: some View {
        Group {
            switch model.status {
            case .saving:
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Saving…").font(.headline)
                }
                .frame(maxWidth: .infinity, minHeight: 72)
            case .saved, .queued:
                SavedLink(model: model)
            case .noLink:
                Message(symbol: "link", title: "No link found", detail: nil, close: model.close)
            case .failed(let title, let reason):
                Message(symbol: "exclamationmark.triangle.fill", title: title, detail: reason, close: model.close)
            }
        }
        .padding(18)
    }
}

private struct SavedLink: View {
    let model: ShareModel
    @Environment(\.dynamicTypeSize) private var typeSize

    private var queued: Bool { model.status == .queued }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 14))
            row {
                LinkArtwork(source: model.source, image: model.artwork)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.title).font(.headline).lineLimit(2)
                    if !model.site.isEmpty {
                        Text(model.site).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Label { Text("Saved to Library") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        .font(.subheadline.weight(.medium)).labelIconToTitleSpacing(5)
                        .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { buttons }
                VStack(spacing: 10) { buttons }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button(action: model.addToQueue) {
            Label(queued ? "Added to Queue" : "Add to Queue", systemImage: queued ? "checkmark" : "text.line.last.and.arrowtriangle.forward")
                .contentTransition(.symbolEffect(.replace))
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent).tint(.purple)
        .buttonBorderShape(.capsule).controlSize(.large)
        .allowsHitTesting(!queued)
        .accessibilityRemoveTraits(queued ? .isButton : [])

        Button(action: model.close) { Text("Done").fontWeight(.semibold).padding(.horizontal, 4) }
            .buttonStyle(.bordered).tint(.primary)
            .buttonBorderShape(.capsule).controlSize(.large)
    }
}

private struct Message: View {
    let symbol: String
    let title: String
    let detail: String?
    let close: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(title).font(.headline)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            Button(action: close) { Text("Done").fontWeight(.semibold).frame(maxWidth: .infinity) }
                .buttonStyle(.bordered).tint(.primary)
                .buttonBorderShape(.capsule).controlSize(.large)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct LinkArtwork: View {
    let source: String
    let image: UIImage?
    private let size: CGFloat = 76

    var body: some View {
        ZStack {
            MeshGradient(width: 2, height: 2, points: [[0, 0], [1, 0], [0, 1], [1, 1]], colors: colors)
            Text(source.first { $0.isLetter || $0.isNumber }.map { $0.uppercased() } ?? "")
                .font(.system(size: size * 0.5, weight: .bold, design: .serif))
                .foregroundStyle(.white.opacity(0.92))
            if let image {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
        .animation(.easeOut(duration: 0.2), value: image)
        .accessibilityHidden(true)
    }

    private var colors: [Color] {
        let seed = source.unicodeScalars.reduce(UInt64(5381)) { ($0 &* 33) ^ UInt64($1.value) }
        let hue = Double(seed % 360) / 360
        let mid = Color(hue: hue, saturation: 0.62, brightness: 0.55)
        return [Color(hue: hue, saturation: 0.5, brightness: 0.88), mid, mid, Color(hue: hue, saturation: 0.75, brightness: 0.3)]
    }
}
