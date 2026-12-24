import SwiftUI

/// Settings: what Bubble remembers, and the way to make it forget.
struct MemoryCard: View {
    @Bindable private var memory: Memory
    @State private var showAll = false
    @State private var sure: Bool
    @State private var problem: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Long lists start folded.
    private static let few = 6

    init(memory: Memory? = nil, sure: Bool = false) {
        self.memory = memory ?? .shared
        _sure = State(initialValue: sure)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $memory.on) { Text("Remember things about me") }
                    .toggleStyle(FaceToggle())
                hint(memory.on ? "Bubble keeps only what you ask it to, on this Mac, and asks you first. It sends your notes to your AI with each request, so it knows them. Passwords, codes and card numbers are never kept."
                     : "Off. Your notes stay on this Mac, and none of them are sent to the AI.")
                    .padding(.trailing, 64)
            }
            rule
            if memory.facts.isEmpty && memory.routines.isEmpty { empty } else {
                if !memory.facts.isEmpty { notes }
                if !memory.routines.isEmpty { routines }
                rule
                if sure { question } else { forgetAll }
            }
            if let problem {
                Text(problem).font(Theme.font(12)).foregroundStyle(Theme.red).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(Theme.font(14)).foregroundStyle(Theme.ink)
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background { CardFace() }
        .animation(reduceMotion ? nil : .pop, value: sure)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Nothing remembered yet")
            hint("Try “Remember that I sign my mails with Greg”, or “Save a routine called morning: open Mail, list today's events, play jazz”.")
        }
    }

    private var notes: some View {
        let all = Array(memory.facts.reversed())
        return VStack(alignment: .leading, spacing: 4) {
            heading("Notes", all.count)
            ForEach(showAll ? all : Array(all.prefix(Self.few))) { fact in
                row(delete: "Forget: \(fact.text)") { try memory.forget(fact) } content: {
                    Text(verbatim: fact.text)
                }
            }
            if all.count > Self.few {
                Button(showAll ? "Show fewer" : "Show all \(all.count)") { showAll.toggle() }
                    .buttonStyle(KeyButton()).inkFocus(4).padding(.top, 4)
            }
        }
    }

    private var routines: some View {
        VStack(alignment: .leading, spacing: 4) {
            heading("Routines", memory.routines.count)
            ForEach(memory.routines) { routine in
                row(delete: "Delete the routine \(routine.name)") { try memory.forget(routine) } content: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: routine.name)
                        ForEach(Array(routine.steps.enumerated()), id: \.offset) { i, step in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(verbatim: "\(i + 1).").monospacedDigit().frame(minWidth: 16, alignment: .trailing)
                                Text(verbatim: step).fixedSize(horizontal: false, vertical: true)
                            }
                            .font(Theme.font(12)).foregroundStyle(Theme.soft)
                        }
                    }
                }
            }
        }
    }

    private var forgetAll: some View {
        HStack(spacing: 16) {
            hint("You can also just say “forget that”.").frame(maxWidth: .infinity, alignment: .leading)
            Button("Forget everything") { sure = true }
                .buttonStyle(KeyButton(kind: .danger)).inkFocus(4).fixedSize()
        }
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Forget everything?").font(Theme.font(14, .bold)).accessibilityAddTraits(.isHeader)
                hint("\(counted) will be gone for good.")
            }
            HStack(spacing: 8) {
                Button("Keep") { sure = false }
                    .buttonStyle(KeyButton(kind: .main)).inkFocus(4).keyboardShortcut(.cancelAction)
                Button("Forget everything") { attempt { try memory.forgetEverything() }; sure = false; showAll = false }
                    .buttonStyle(KeyButton(kind: .danger)).inkFocus(4)
            }
        }
        .transition(.opacity)
    }

    private var counted: String {
        func say(_ n: Int, _ word: String) -> String? { n == 0 ? nil : "\(n) \(word)\(n == 1 ? "" : "s")" }
        return [say(memory.facts.count, "note"), say(memory.routines.count, "routine")].compactMap { $0 }.joined(separator: " and ")
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work(); problem = nil } catch { problem = (error as? DirectError)?.text ?? "That didn't work." }
    }

    private func heading(_ title: String, _ count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title).font(Theme.font(13, .bold))
            Text(verbatim: "\(count)").font(Theme.font(12)).foregroundStyle(Theme.soft)
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private func row<Content: View>(delete label: String, _ remove: @escaping () throws -> Void, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            content().fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
            BinButton(label: label) { attempt(remove) }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(Theme.font(12)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
    }

    private var rule: some View { Theme.line.frame(height: 1) }
}

private struct BinButton: View {
    let label: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Icon(.trash, size: 14).foregroundStyle(hover ? Theme.red : Theme.soft)
                .frame(width: 30, height: 30)
                .background(hover ? Theme.tint : .clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(Squish()).inkFocus(4)
        .onHover { hover = $0 }
        .animation(.tone, value: hover)
        .accessibilityLabel(label)
    }
}
