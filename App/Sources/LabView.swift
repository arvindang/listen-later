import AVKit
import ListenKit
import SwiftUI

struct LabView: View {
    @Bindable var lab: Lab
    @State private var sheet: Sheet?
    @Environment(\.scenePhase) private var phase

    private enum Sheet: String, Identifiable {
        case articles, readings
        var id: String { rawValue }
    }

    private var title: String { lab.source?.article.title ?? "" }
    private var colors: ArticleColors { ArticleColors(title) }

    var body: some View {
        GeometryReader { geo in
            if geo.size.width > 820, geo.size.width > geo.size.height {
                HStack(spacing: 48) {
                    VStack(spacing: 28) {
                        Spacer()
                        Artwork(title: title, colors: colors, size: min(geo.size.width * 0.3, geo.size.height * 0.42))
                        header(showsArtwork: false)
                        controls
                        Spacer()
                    }
                    .frame(width: geo.size.width * 0.36)
                    PhraseList(lab: lab)
                }
                .padding(.horizontal, 48)
            } else {
                VStack(spacing: 0) {
                    header(showsArtwork: true).padding(.top, 12)
                    PhraseList(lab: lab)
                    controls.padding(.bottom, 8)
                }
                .frame(maxWidth: 680)
                .padding(.horizontal, 26)
                .frame(maxWidth: .infinity)
            }
        }
        .background { Backdrop(colors: colors).animation(.smooth(duration: 0.8), value: title) }
        .overlay { status }
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .statusBarHidden(false)
        .sheet(item: $sheet) { which in
            switch which {
            case .articles: ArticlesView(lab: lab)
            case .readings: ReadingsView(lab: lab)
            }
        }
        .task(id: phase) { if phase == .active { await lab.follow() } }
    }

    private func header(showsArtwork: Bool) -> some View {
        HStack(spacing: 14) {
            if showsArtwork { Artwork(title: title, colors: colors, size: 60) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).lineLimit(showsArtwork ? 2 : 3)
                Text("Read by \(lab.voice)").font(.subheadline).foregroundStyle(.white.opacity(0.65))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Picker("Voice", selection: Binding { lab.voice } set: { lab.change(voice: $0) }) {
                    ForEach(lab.voices, id: \.self) { Text($0) }
                }
                .pickerStyle(.menu)
                Button("Test Readings", systemImage: "gauge.with.needle") { sheet = .readings }
            } label: {
                Image(systemName: "ellipsis").font(.title3.weight(.bold)).frame(width: 44, height: 44).contentShape(.rect)
            }
            .accessibilityLabel("More")
        }
        .foregroundStyle(.white)
    }

    private var controls: some View {
        VStack(spacing: 20) {
            Scrubber(elapsed: lab.elapsed, ready: lab.player.renderedSeconds, total: lab.totalSeconds, speed: lab.player.speed) {
                lab.player.seek(toSeconds: $0)
                lab.track()
            }
            HStack {
                Spacer()
                Button("Back 15 seconds", systemImage: "gobackward.15") { lab.player.skip(-15); lab.track() }.font(.title)
                Spacer()
                Button { lab.playOrPause() } label: {
                    Image(systemName: lab.player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 46)).frame(width: 76, height: 64)
                        .contentTransition(.symbolEffect(.replace.downUp))
                }
                .accessibilityLabel(lab.player.isPlaying ? "Pause" : "Play")
                Spacer()
                Button("Forward 15 seconds", systemImage: "goforward.15") { lab.player.skip(15); lab.track() }.font(.title)
                Spacer()
            }
            .disabled(lab.state != .ready)
            HStack {
                SpeedButton(player: lab.player).frame(maxWidth: .infinity)
                RoutePicker().frame(width: 44, height: 44).frame(maxWidth: .infinity)
                Button("Articles", systemImage: "list.bullet") { sheet = .articles }
                    .font(.title3.weight(.semibold)).frame(width: 44, height: 44).frame(maxWidth: .infinity)
            }
            .foregroundStyle(.white.opacity(0.75))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    @ViewBuilder private var status: some View {
        switch lab.state {
        case .ready: EmptyView()
        case .preparing(let what):
            VStack(spacing: 12) { ProgressView(); Text(what).font(.subheadline) }
                .padding(24).glassEffect(in: .rect(cornerRadius: 24))
        case .failed(let why):
            ContentUnavailableView("The voice didn’t load", systemImage: "exclamationmark.triangle", description: Text(why))
                .background(.black)
        }
    }
}

// MARK: - Text

private struct PhraseList: View {
    let lab: Lab
    @State private var browsing = false
    @State private var returning: Task<Void, Never>?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    private let anchor = UnitPoint(x: 0, y: 0.2)

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lab.phrases) { phrase in
                        PhraseView(phrase: phrase, words: lab.timings[phrase.segment], player: lab.player, state: emphasis(phrase))
                            .padding(.top, gap(above: phrase))
                            .id(phrase.id)
                            .onTapGesture {
                                browsing = false
                                lab.play(from: phrase)
                            }
                            .accessibilityAddTraits(.isButton)
                    }
                }
                .padding(.top, 64)
                .padding(.bottom, 420)
            }
            .scrollIndicators(.hidden)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.07),
                                       .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .onChange(of: lab.activePhrase) { if !browsing { center(proxy) } }
            .onChange(of: lab.selected) { browsing = false; proxy.scrollTo(0, anchor: anchor) }
            .onChange(of: browsing) { if !browsing { center(proxy) } }
            .onScrollPhaseChange { _, new in
                if new == .interacting {
                    returning?.cancel()
                    browsing = true
                } else if new == .idle, browsing {
                    returning?.cancel()
                    returning = Task {
                        try? await Task.sleep(for: .seconds(4))
                        if !Task.isCancelled, lab.player.isPlaying { browsing = false }
                    }
                }
            }
        }
    }

    private func center(_ proxy: ScrollViewProxy) {
        withAnimation(.spring(duration: 0.65, bounce: 0.12)) { proxy.scrollTo(lab.activePhrase, anchor: anchor) }
    }

    private func gap(above phrase: Phrase) -> CGFloat {
        if phrase.id == 0 { return 0 }
        if phrase.startsBlock { return phrase.isHeading ? 52 : 38 }
        return phrase.startsSentence ? 24 : 6
    }

    private func emphasis(_ phrase: Phrase) -> PhraseView.Emphasis {
        if phrase.id == lab.activePhrase { return .active }
        if browsing || voiceOver { return .browsing }
        if phrase.segment == lab.phrases[lab.activePhrase].segment { return .sentence(isPast: phrase.id < lab.activePhrase) }
        return .distant(min(7, abs(phrase.id - lab.activePhrase)))
    }
}

// MARK: - Controls

private struct Scrubber: View {
    let elapsed: Double
    let ready: Double
    let total: Double
    let speed: Float
    let seek: (Double) -> Void
    @State private var dragged: Double?

    var body: some View {
        let shown = dragged ?? elapsed
        VStack(spacing: 8) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule().fill(.white.opacity(0.16)).frame(width: width(ready, geo))
                    Capsule().fill(.white.opacity(dragged == nil ? 0.75 : 1)).frame(width: width(shown, geo))
                }
                .frame(height: dragged == nil ? 7 : 13)
                .clipShape(.capsule)
                .frame(maxHeight: .infinity)
                .contentShape(.rect.inset(by: -12))
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { dragged = min(max(0, $0.location.x / geo.size.width) * total, ready) }
                        .onEnded { _ in
                            if let dragged { seek(dragged) }
                            dragged = nil
                        }
                )
                .animation(.smooth(duration: 0.2), value: dragged == nil)
            }
            .frame(height: 14)
            HStack {
                Text(clock(shown))
                Spacer()
                Text("−" + clock((total - shown) / Double(speed)))
            }
            .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(.white.opacity(0.6))
        }
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(clock(shown)) of \(clock(total))")
        .accessibilityAdjustableAction { seek(elapsed + ($0 == .increment ? 15 : -15)) }
    }

    private func width(_ seconds: Double, _ geo: GeometryProxy) -> CGFloat {
        total > 0 ? geo.size.width * min(1, seconds / total) : 0
    }

    private func clock(_ seconds: Double) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: .minuteSecond))
    }
}

private struct SpeedButton: View {
    @Bindable var player: Player
    @State private var open = false

    var body: some View {
        Button { open = true } label: {
            Text(label(player.speed)).font(.headline).monospacedDigit().frame(minWidth: 56, minHeight: 44).contentShape(.rect)
        }
        .accessibilityLabel("Speed")
        .accessibilityValue(label(player.speed))
        .popover(isPresented: $open) {
            VStack(spacing: 16) {
                Text(label(player.speed)).font(.title2.weight(.bold)).monospacedDigit()
                Slider(value: $player.speed, in: 0.7...3, step: 0.05) { Text("Speed") }
                HStack {
                    ForEach([1, 1.2, 1.5, 2] as [Float], id: \.self) { s in
                        Button(label(s)) { player.speed = s }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                    }
                }
            }
            .padding(20).frame(width: 300)
            .presentationCompactAdaptation(.popover)
        }
    }

    private func label(_ s: Float) -> String { Double(s).formatted(.number.precision(.fractionLength(0...2))) + "×" }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .white.withAlphaComponent(0.75)
        v.activeTintColor = .white
        return v
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}

// MARK: - Sheets

private struct ArticlesView: View {
    let lab: Lab
    @State private var text = ""
    @State private var pasting = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(lab.sources) { source in
                Button {
                    if source.id != lab.selected {
                        lab.select(source.id)
                        lab.listen()
                    }
                    dismiss()
                } label: {
                    HStack(spacing: 14) {
                        Artwork(title: source.article.title, colors: ArticleColors(source.article.title), size: 48)
                        Text(source.article.title).font(.headline).foregroundStyle(.primary).lineLimit(2)
                        Spacer()
                        if source.id == lab.selected { Image(systemName: "speaker.wave.2.fill").foregroundStyle(.secondary) }
                    }
                }
            }
            .disabled(lab.state != .ready)
            .navigationTitle("Articles").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { Button("Paste Text", systemImage: "plus") { pasting = true } }
            }
            .navigationDestination(isPresented: $pasting) {
                TextEditor(text: $text).padding(.horizontal)
                    .navigationTitle("Paste Text").navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Add") { lab.add(pasted: text); lab.listen(); dismiss() }.disabled(text.isEmpty || lab.state != .ready)
                        }
                    }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct ReadingsView: View {
    @Bindable var lab: Lab

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Rendering speed", value: lab.reading.speed > 0 ? String(format: "%.0f× real time", lab.reading.speed) : "–")
                    LabeledContent("First audio", value: lab.reading.firstAudio.map { String(format: "%.1f s", $0) } ?? "–")
                    LabeledContent("Stalls", value: "\(lab.player.stalls)")
                    LabeledContent("Memory", value: "\(lab.memoryMB) MB")
                    LabeledContent("Heat", value: lab.thermal.capitalized)
                    Picker("Run on", selection: $lab.engine) {
                        Text("Neural Engine").tag(Engine.neuralEngine)
                        Text("CPU").tag(Engine.cpu)
                    }
                    Button("Render Again") { lab.listen() }
                } footer: {
                    if let notice = lab.notice { Text(notice) }
                }
                Section {
                    if let ends = lab.longTestEnds {
                        LabeledContent("Time left") { Text(ends, style: .timer) }
                        Button("Stop Test", role: .destructive) { lab.stopLongTest() }
                    } else {
                        Button("Start 1-Hour Test") { lab.startLongTest() }
                    }
                } footer: {
                    Text("Lock the phone and leave it playing.")
                }
                ShareLink("Share Results", item: LabLog.shared.url)
            }
            .navigationTitle("Test Readings").navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}
