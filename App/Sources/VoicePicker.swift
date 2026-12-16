import SwiftUI

/// The narrator's voice, for a menu. Until the model has loaded the list, it shows the current voice, disabled.
struct VoicePicker: View {
    let lab: Lab
    /// Lists the voices in place rather than in a submenu, for a menu that is only about the voice.
    var inline = false

    var body: some View {
        if lab.voices.isEmpty {
            if inline {
                waiting
            } else {
                Menu {
                    waiting
                } label: {
                    Label {
                        Text("Voice")
                        Text(lab.voice)
                    } icon: {
                        Image(systemName: "person.wave.2")
                    }
                }
            }
        } else if inline {
            picker.pickerStyle(.inline)
        } else {
            picker.pickerStyle(.menu)
        }
    }

    private var picker: some View {
        Picker(selection: Binding { lab.voice } set: { lab.change(voice: $0) }) {
            ForEach(lab.voices, id: \.self) { Text($0) }
        } label: {
            Label("Voice", systemImage: "person.wave.2")
        }
    }

    private var waiting: some View {
        Button {} label: {
            Text(lab.voice)
            Text(status)
        }
        .disabled(true)
    }

    private var status: String {
        if case .failed = lab.state { return "The voice didn’t load" }
        return "Loading voices…"
    }
}

/// A small capsule that shows the voice and changes it.
struct VoiceChip: View {
    let lab: Lab

    var body: some View {
        Menu {
            VoicePicker(lab: lab, inline: true)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "person.wave.2")
                Text("Voice: \(lab.voice)")
                Image(systemName: "chevron.down").font(.caption2.weight(.bold))
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 13).frame(minHeight: 32)
            .foregroundStyle(.purple)
            .background(Color.purple.opacity(0.14), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Voice")
        .accessibilityValue(lab.voice)
    }
}
