import SwiftUI

/// Settings: the apps and websites Bubble never sees.
struct PrivacyCard: View {
    private let list: PrivateList
    @State private var site = ""
    @State private var problem: String?
    @State private var choosing: Bool
    @State private var search = ""
    @State private var apps: [Installed.App]
    @State private var hovered: String?

    init(list: PrivateList? = nil, choosing: Bool = false, apps: [Installed.App] = []) {
        self.list = list ?? Private.list
        _choosing = State(initialValue: choosing)
        _apps = State(initialValue: apps)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            hint("Bubble never looks at these and never clicks or types in them. You can also say “never look at WhatsApp”.")
            if !(list.apps.isEmpty && list.sites.isEmpty) {
                VStack(spacing: 0) {
                    ForEach(list.apps) { app in
                        row(app.name, "App", remove: { list.remove(app: app.id) }) { AppIcon(id: app.id, path: apps.first { $0.id == app.id }?.path, size: 28) }
                    }
                    ForEach(list.sites, id: \.self) { host in
                        row(Site.shown(host), "Website, with everything below it", remove: { list.remove(site: host) }) {
                            Text(Site.shown(host).prefix(1).uppercased()).font(Theme.font(13, .bold)).foregroundStyle(Theme.quiet)
                                .frame(width: 28, height: 28)
                                .background(Theme.tint, in: RoundedRectangle(cornerRadius: 4))
                        }
                    }
                }
                .padding(.horizontal, -8)
                Theme.line.frame(height: 1)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("Website", text: $site, prompt: Text("Website address").foregroundStyle(Theme.soft))
                        .inkField().onSubmit(addSite)
                        .accessibilityLabel("Website to keep private")
                    Button("Add", action: addSite)
                        .buttonStyle(KeyButton()).inkFocus(4).fixedSize()
                        .disabled(site.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityLabel("Add website")
                    Button(choosing ? "Close apps" : "Choose app") { choosing.toggle(); search = "" }
                        .buttonStyle(KeyButton()).inkFocus(4).fixedSize()
                }
                if let problem { Text(problem).font(Theme.font(12)).foregroundStyle(Theme.red).fixedSize(horizontal: false, vertical: true) }
            }
            if choosing { chooser }
        }
        .font(Theme.font(14)).foregroundStyle(Theme.ink)
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background { CardFace() }
        .animation(.tone, value: hovered)
        .onChange(of: site) { problem = nil }
        .task(id: choosing) {
            guard choosing, apps.isEmpty else { return }
            apps = await Task.detached { Installed.all() }.value
        }
    }

    private var chooser: some View {
        let words = Site.squash(search), taken = Set(list.apps.map { $0.id.lowercased() })
        let shown = apps.filter { !taken.contains($0.id.lowercased()) && (words.isEmpty || Site.squash($0.name).contains(words)) }
        return VStack(alignment: .leading, spacing: 8) {
            TextField("Find an app", text: $search, prompt: Text("Find an app").foregroundStyle(Theme.soft)).inkField()
                .accessibilityLabel("Find an app")
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shown) { app in
                        Button { list.add(app: .init(id: app.id, name: app.name)) } label: {
                            HStack(spacing: 10) {
                                AppIcon(id: app.id, path: app.path, size: 24)
                                Text(app.name).font(Theme.font(13)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 8)
                                Icon(.plus, size: 12).foregroundStyle(hovered == app.id ? Theme.glow : Theme.soft)
                            }
                            .padding(.horizontal, 10).frame(height: 36)
                            .background(hovered == app.id ? Theme.tint : .clear, in: RoundedRectangle(cornerRadius: 4))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(Squish(scale: 0.99)).inkFocus(4)
                        .onHover { over(app.id, $0) }
                        .accessibilityLabel("Make \(app.name) private")
                    }
                }
                .padding(4)
            }
            .scrollIndicators(.never)
            .frame(height: 220)
            .overlay {
                if shown.isEmpty { hint(apps.isEmpty ? "Looking for your apps…" : words.isEmpty ? "All your apps are private." : "No app has that name.") }
            }
            .background(Theme.paper, in: RoundedRectangle(cornerRadius: 4))
            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.edge, lineWidth: 1).allowsHitTesting(false) }
        }
    }

    private func row<Mark: View>(_ name: String, _ kind: String, remove: @escaping () -> Void, @ViewBuilder mark: () -> Mark) -> some View {
        HStack(spacing: 12) {
            mark()
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1).truncationMode(.middle).help(name)
                Text(kind).font(Theme.font(12)).foregroundStyle(Theme.soft).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: remove) {
                Icon(.close, size: 12).foregroundStyle(hovered == "x" + name ? Theme.ink : Theme.soft)
                    .frame(width: 28, height: 28)
                    .background(hovered == "x" + name ? Theme.tint : .clear, in: RoundedRectangle(cornerRadius: 4))
                    .contentShape(Rectangle())
            }
            .buttonStyle(Squish()).inkFocus(4)
            .onHover { over("x" + name, $0) }
            .help("Bubble may see it again")
            .accessibilityLabel("Remove \(name), so Bubble may see it again")
        }
        .padding(.horizontal, 8).frame(height: 48)
    }

    private func over(_ key: String, _ inside: Bool) {
        if inside { hovered = key } else if hovered == key { hovered = nil }
    }

    private func addSite() {
        guard !site.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let host = Site.typed(site) ?? Site.known[Site.squash(site)] else { problem = "That isn't a website address. Try one like paypal.com."; return }
        if let cover = list.cover(host) { problem = "\(Site.shown(cover)) is already private."; return }
        list.add(site: host)
        site = ""
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(Theme.font(12)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
    }
}

/// The real icon of an app, or a quiet tile when the app is gone.
private struct AppIcon: View {
    let id: String
    let path: String?
    let size: CGFloat
    @State private var image: NSImage?

    init(id: String, path: String?, size: CGFloat) {
        self.id = id
        self.path = path
        self.size = size
        _image = State(initialValue: (path ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.path).map { NSWorkspace.shared.icon(forFile: $0) })
    }

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().interpolation(.high) } else { RoundedRectangle(cornerRadius: 4).fill(Theme.tint) }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Settings: what Bubble did, by day, with the way back where there is one.
struct HistoryCard: View {
    private let history: History
    @State private var all = false
    @State private var sure = false

    init(history: History? = nil) { self.history = history ?? .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: Binding(get: { history.on }, set: { history.on = $0 })) { Text("Remember what Bubble did") }
                    .toggleStyle(FaceToggle())
                hint(history.on ? "Kept on this Mac only, without the text it typed. The newest \(History.most) things stay."
                                : "Nothing new is written down. Things you can undo show here until Bubble quits.")
                    .padding(.trailing, 64)
            }
            Theme.line.frame(height: 1)
            if history.entries.isEmpty {
                hint(history.on ? "Nothing yet. What Bubble does for you shows up here." : "Nothing here.")
            } else {
                ForEach(days, id: \.day) { group in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(group.day)).font(Theme.font(12, .bold)).foregroundStyle(Theme.soft).accessibilityAddTraits(.isHeader)
                        ForEach(group.entries) { row($0) }
                    }
                }
                Theme.line.frame(height: 1)
                HStack(spacing: 8) {
                    if history.entries.count > Self.few {
                        Button(all ? "Show less" : "Show all \(history.entries.count)") { all.toggle() }.buttonStyle(KeyButton()).inkFocus(4)
                    }
                    Spacer(minLength: 0)
                    if sure { Button("Keep it") { sure = false }.buttonStyle(KeyButton()).inkFocus(4) }
                    Button(sure ? "Clear everything" : "Clear") {
                        if sure { history.clear(); all = false }
                        sure.toggle()
                    }
                    .buttonStyle(KeyButton(kind: .danger)).inkFocus(4)
                    .accessibilityLabel(sure ? "Clear the whole history" : "Clear the history")
                }
                if sure { hint("This also removes every Undo in the list.").frame(maxWidth: .infinity, alignment: .trailing) }
            }
        }
        .font(Theme.font(14)).foregroundStyle(Theme.ink)
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background { CardFace() }
    }

    private static let few = 12

    private var days: [(day: Date, entries: [History.Entry])] {
        var out: [(day: Date, entries: [History.Entry])] = []
        for e in history.entries.prefix(all ? History.most : Self.few) {
            let day = Calendar.current.startOfDay(for: e.date)
            if out.last?.day == day { out[out.count - 1].entries.append(e) } else { out.append((day, [e])) }
        }
        return out
    }

    private func title(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    private func row(_ e: History.Entry) -> some View {
        let working = history.busy == e.id
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(e.date.formatted(date: .omitted, time: .shortened)).font(Theme.font(12)).monospacedDigit()
                .foregroundStyle(Theme.soft).lineLimit(1).frame(width: 60, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(e.text + (e.times > 1 ? "  ×\(e.times)" : "")).font(Theme.font(13)).foregroundStyle(e.undone ? Theme.soft : Theme.ink)
                    .lineLimit(3)
                if let p = e.problem {
                    Text("Undo didn't work: \(p)").font(Theme.font(12)).foregroundStyle(Theme.red)
                } else if let a = e.answer, !a.isEmpty {
                    Text(a).font(Theme.font(12)).foregroundStyle(Theme.soft)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if working || e.undone {
                Text(working ? "Undoing…" : "Undone").font(Theme.font(12)).foregroundStyle(Theme.soft).fixedSize()
            } else if e.canUndo {
                Button { Task { _ = try? await history.undo(e.id) } } label: {
                    Text("Undo").font(Theme.font(12, .bold)).foregroundStyle(history.busy == nil ? Theme.link : Theme.soft)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Theme.tint, in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                }
                .buttonStyle(Squish()).inkFocus(4).disabled(history.busy != nil)
                .accessibilityLabel("Undo: \(e.text)")
            }
        }
        .padding(.vertical, 4)
        .frame(minHeight: 32)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(Theme.font(12)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
    }
}
