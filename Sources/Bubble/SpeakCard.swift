import SwiftUI

/// Settings: whether Bubble reads its answers aloud, and how it sounds.
struct SpeakCard: View {
    @Bindable private var speaker = Speaker.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $speaker.on) { Text("Read answers aloud") }
                    .toggleStyle(FaceToggle()).disabled(!speaker.works)
                hint(speaker.works ? "When you talk to Bubble, it talks back. Answers to typed messages stay silent."
                     : "The voice is missing from this copy of Bubble. Install the newest version.")
                    .padding(.trailing, 64)
            }
            if speaker.works {
                Theme.line.frame(height: 1)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Voice").frame(maxWidth: .infinity, alignment: .leading)
                        Button(speaker.speaking ? "Stop" : "Listen") { speaker.speaking ? speaker.hush() : speaker.sample() }
                            .buttonStyle(KeyButton()).inkFocus(4)
                            .accessibilityLabel(speaker.speaking ? "Stop the example" : "Hear this voice")
                    }
                    Chips(label: "Voice", options: Speaker.personas.map { ($0.id, $0.name) }, selection: $speaker.persona)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Speed")
                    Chips(label: "Speed", options: [(0.85, "Slower"), (1.0, "Normal"), (1.15, "Faster"), (1.3, "Fastest")], selection: $speaker.speed)
                }
                Theme.line.frame(height: 1)
                hint("The voice runs on this Mac. Nothing is sent anywhere. These voices speak English; other languages use the Mac's own voice.")
            }
        }
        .font(Theme.font(14)).foregroundStyle(Theme.ink)
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background { CardFace() }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(Theme.font(12)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
    }
}
