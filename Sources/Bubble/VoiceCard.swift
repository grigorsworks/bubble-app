import SwiftUI

/// Settings: what the Mac's own speech recognition listens for, and whether it is ready.
struct VoiceCard: View {
    private var voice = Voice.shared
    @State private var choosing = false
    @State private var search = ""
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var morph: Animation { reduceMotion ? .easeOut(duration: 0.14) : .morph }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Mac speech recognition")
                    hint(status).monospacedDigit().contentTransition(.opacity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                action
            }
            if case .downloading(let done) = voice.state { bar(done).transition(swap) }
            if let message { hint(message, colour: failed ? Theme.red : Theme.soft).transition(swap) }
            Theme.line.frame(height: 1)
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Language")
                    hint(voice.languageName.isEmpty ? "Looking" : voice.languageName)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(choosing ? "Done" : "Change") {
                    withAnimation(morph) { choosing.toggle(); search = "" }
                }
                .buttonStyle(KeyButton()).disabled(voice.languages.isEmpty || busy)
                .accessibilityLabel(choosing ? "Close the list of languages" : "Change the language")
            }
            if choosing { list.transition(swap) }
            Theme.line.frame(height: 1)
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: Binding(get: { voice.wakeWord }, set: { voice.wakeWord = $0 })) {
                    Text("Listen for “Bubble”")
                }
                .toggleStyle(FaceToggle())
                hint("The microphone stays on while Bubble waits for its name, so macOS shows its orange dot. Nothing is saved or sent, and Bubble ignores what it hears while this window is open. If your Mac is playing sound, Bubble asks you to say it again, so that a video or a call can't give it orders.")
                    .padding(.trailing, 64)
            }
            Theme.line.frame(height: 1)
            commands
            hint("Speech is turned into text on this Mac. Audio is never uploaded or saved.")
        }
        .font(Theme.font(14)).foregroundStyle(Theme.ink)
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background {
            CardFace()
        }
        .animation(morph, value: stage)
        .onAppear { voice.look() }
        .onChange(of: busy) { if busy { choosing = false } }
    }

    /// The words that do something by themselves.
    private var commands: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Say on its own")
            ForEach([("open chat", "Opens the chat"), ("settings", "Opens Settings"),
                     ("stop", "Stops what Bubble is doing"), ("quit", "Stops, and ends listening"),
                     ("quit Bubble", "Closes Bubble")], id: \.0) { word, does in
                HStack(spacing: 12) {
                    Text("“\(word)”").font(Theme.font(12, .bold))
                        .padding(.horizontal, 10).frame(height: 26)
                        .background(Theme.tint, in: RoundedRectangle(cornerRadius: 4))
                        .frame(width: 112, alignment: .leading)
                    hint(does)
                }
                .accessibilityElement(children: .combine)
            }
            hint("After “stop”, Bubble keeps listening. The others end listening. A new request replaces the one being done.")
        }
    }

    private var swap: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .top))
    }

    private var busy: Bool { if case .downloading = voice.state { true } else { false } }
    private var failed: Bool { if case .failed = voice.state { true } else { false } }

    /// Changes when the card's parts do, not at every percent.
    private var stage: Int {
        switch voice.state {
        case .checking, .ready, .listening, .writing: 0
        case .unsupported: 1
        case .needsFile: 2
        case .downloading: 3
        case .failed: 4
        }
    }

    private var status: String {
        switch voice.state {
        case .checking: "Checking"
        case .unsupported: "Not available in this language"
        case .needsFile: "Needs a language file"
        case .downloading(let done): "macOS is downloading the language file, \(Int(done * 100))%"
        case .ready: voice.talking ? "Listening" : (voice.awaitingName ? "Waiting for “Bubble”" : "Ready")
        case .listening: "Listening"
        case .writing: "Writing"
        case .failed: "Something went wrong"
        }
    }

    private var message: String? {
        switch voice.state {
        case .unsupported: "This Mac can't turn \(voice.languageName) into text by itself. Choose another language to speak in."
        case .needsFile: "macOS will download it from Apple. After that it works without the internet."
        case .failed(let message): message
        default: nil
        }
    }

    @ViewBuilder private var action: some View {
        switch voice.state {
        case .needsFile:
            Button("Download") { voice.download() }.buttonStyle(KeyButton(kind: .main)).transition(swap)
                .accessibilityLabel("Let macOS download the language file for \(voice.languageName)")
        case .downloading:
            Button("Stop") { voice.cancelDownload() }.buttonStyle(KeyButton()).transition(swap)
                .accessibilityLabel("Stop the download")
        case .failed:
            Button("Check again") { voice.look() }.buttonStyle(KeyButton()).transition(swap)
        default: EmptyView()
        }
    }

    private var list: some View {
        let found = voice.languages.filter { search.isEmpty || $0.name.localizedStandardContains(search) }
        return VStack(alignment: .leading, spacing: 8) {
            TextField("Find a language", text: $search).inkField().accessibilityLabel("Find a language")
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(found) { row($0) }
                }
            }
            .scrollIndicators(.never)
            .frame(height: min(216, max(36, CGFloat(found.count) * 36)))
            .overlay(alignment: .leading) {
                if found.isEmpty { hint("This Mac has no language called that.").padding(.horizontal, 12) }
            }
        }
    }

    private func row(_ language: Voice.Language) -> some View {
        let on = language.id == voice.languageID
        return Button {
            voice.choose(language.id)
            withAnimation(morph) { choosing = false; search = "" }
        } label: {
            HStack(spacing: 12) {
                Text(language.name).font(Theme.font(13, on ? .bold : .medium)).lineLimit(1)
                Spacer(minLength: 12)
                if !language.onThisMac { hint("Needs a download") }
                if on { Icon(.check, size: 14) }
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(on ? Theme.tint : (hovered == language.id ? Theme.tint.opacity(0.55) : .clear),
                        in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.98)).inkFocus(4)
        .onHover { inside in
            if inside { hovered = language.id } else if hovered == language.id { hovered = nil }
        }
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func bar(_ done: Double) -> some View {
        GeometryReader { geo in
            RoundedRectangle(cornerRadius: 2).fill(Theme.tint)
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(Theme.accent).frame(width: max(6, geo.size.width * done))
                }
        }
        .frame(height: 6)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: done)
        .accessibilityElement().accessibilityLabel("Download").accessibilityValue("\(Int(done * 100)) percent")
    }

    private func hint(_ text: String, colour: Color = Theme.soft) -> some View {
        Text(text).font(Theme.font(12)).foregroundStyle(colour).fixedSize(horizontal: false, vertical: true)
    }
}

/// Press to speak into the message box, press again to stop.
struct MicButton: View {
    @Binding var text: String
    private var voice = Voice.shared
    @State private var hover = false
    @State private var showProblem = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(text: Binding<String>) { _text = text }

    var body: some View {
        let on = voice.state == .listening
        Button {
            showProblem = false
            if !voice.press($text) {
                (NSApp.delegate as? AppDelegate)?.openSettings()
                SettingsPage.current = .voice
            }
        } label: {
            ZStack {
                if on {
                    // The pointer on it shows what a press does; otherwise it shows that it hears you.
                    if hover { Icon(.stop, size: 16).transition(swap) }
                    else { LevelBars(level: voice.level).transition(swap) }
                } else if voice.waiting || voice.state == .writing {
                    BusyDots(still: reduceMotion).transition(swap)
                } else {
                    Icon(.microphone, size: 16).transition(swap)
                }
            }
            .foregroundStyle(on ? Theme.onAccent : (hover ? Theme.ink : Theme.soft))
            .frame(width: 32, height: 32)
            .background(on ? Theme.accent : (hover ? Theme.tint : .clear), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish()).inkFocus(4)
        .onHover { hover = $0 }
        .animation(.tone, value: hover)
        .animation(reduceMotion ? .easeOut(duration: 0.14) : .pop, value: face)
        .help(label).accessibilityLabel(label)
        .overlay(alignment: .bottomTrailing) {
            ZStack(alignment: .bottomTrailing) {
                if let problem {
                    Text(problem).font(Theme.font(12)).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(12).frame(width: 248, alignment: .leading)
                        .background {
                            RoundedRectangle(cornerRadius: 4).fill(Theme.raised)
                                .shadow(color: .black.opacity(0.16), radius: 12, y: 3)
                        }
                        .transition(reduceMotion ? .opacity
                                    : .opacity.combined(with: .scale(scale: 0.97, anchor: .bottomTrailing)))
                }
            }
            .fixedSize().offset(y: -48).allowsHitTesting(false)
            .animation(reduceMotion ? .easeOut(duration: 0.14) : .pop, value: problem)
        }
        .zIndex(1)
        .onChange(of: voice.state) { _, new in
            if case .failed = new { showProblem = true } else { showProblem = false }
        }
        .task(id: showProblem) {
            guard showProblem, (try? await Task.sleep(for: .seconds(8))) != nil else { return }
            showProblem = false
        }
        .onDisappear { voice.cancel() }
    }

    private var swap: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9))
    }

    /// Which picture the button shows.
    private var face: Int {
        voice.state == .listening ? 2 : (voice.waiting || voice.state == .writing ? 1 : 0)
    }

    private var problem: String? {
        if showProblem, case .failed(let message) = voice.state { return message }
        return nil
    }

    private var label: String {
        if voice.state == .listening { return "Stop listening" }
        if voice.state == .writing { return "Writing what you said" }
        if voice.waiting { return "Cancel" }
        switch voice.state {
        case .unsupported, .needsFile, .downloading: return "Set up speaking"
        default: return "Speak"
        }
    }
}

private struct LevelBars: View {
    let level: Double

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array([0.55, 1, 0.8, 0.45].enumerated()), id: \.offset) { _, reach in
                RoundedRectangle(cornerRadius: 1).frame(width: 3, height: 4 + 14 * level * reach)
            }
        }
        .frame(height: 18)
        .animation(.tone, value: level)
    }
}

private struct BusyDots: View {
    let still: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: still)) { time in
            let t = time.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3.5) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().frame(width: 4.5, height: 4.5)
                        .opacity(still ? 0.8 : 0.65 + 0.35 * sin(t * 5 - Double(i) * 0.9))
                }
            }
        }
    }
}
