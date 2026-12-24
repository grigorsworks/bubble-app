import SwiftUI

/// What is connected with a key, and how something gets connected. Outlives Settings, because the window
/// folds away while the user is in the browser.
@MainActor @Observable final class Connected {
    static let shared = Connected()

    private(set) var saved: Set<Provider> = []
    private(set) var models: [Provider: [String]] = [:]
    private(set) var picked: [Provider: String] = [:]
    /// The company whose list is being fetched again.
    private(set) var refreshing: Provider?
    /// After OpenRouter's sign-in, while its models are fetched.
    private(set) var finishing = false
    private(set) var routerNote: String?

    func look() {
        saved = Set(Provider.allCases.filter(\.isConnected))
        models = Dictionary(uniqueKeysWithValues: saved.map { ($0, $0.models) })
        picked = Dictionary(uniqueKeysWithValues: saved.map { ($0, $0.model) })
    }

    /// Tries the key first and saves it only when it works. Returns what went wrong, in the user's words.
    func connect(_ p: Provider, key typed: String, address: String = "") async -> String? {
        let base = p == .custom ? address : p.base
        // A saved key is only ever sent back to the address it was saved for.
        let same = p == .custom && Provider.cleanAddress(address) == p.base
        let key = typed.isEmpty && same ? KeyVault.read(p) ?? "" : typed
        let list: [String]
        do { list = try await ModelList.fetch(p, base: base, key: key) } catch {
            return (error as? BrainError)?.message ?? "Couldn't connect. Try again."
        }
        guard !Task.isCancelled else { return nil }
        let new = !p.isConnected
        if !typed.isEmpty {
            guard KeyVault.save(typed, for: p) else { return "Couldn't save the key to the Keychain." }
        } else if !same {
            guard KeyVault.remove(p) else { return "Couldn't remove the old key from the Keychain." }
        }
        if p == .custom { UserDefaults.standard.set(Provider.cleanAddress(address), forKey: "customURL") }
        p.models = list
        if new || !list.contains(p.model) { p.model = p.favourite(in: list) }
        if new { use(p) }
        look()
        return nil
    }

    func refresh(_ p: Provider) async -> String? {
        guard refreshing == nil else { return nil }
        refreshing = p
        defer { refreshing = nil }
        do {
            let list = try await ModelList.fetch(p, base: p.base, key: KeyVault.read(p) ?? "")
            // Removed while it was asking.
            guard p.isConnected else { return nil }
            p.models = list
            if p.model.isEmpty { p.model = p.favourite(in: list) }
            look()
            return nil
        } catch {
            return (error as? BrainError)?.message ?? "Couldn't get the list. Try again."
        }
    }

    /// The app notices the new model by itself and connects again.
    func pick(_ model: String, for p: Provider) { p.model = model; look() }

    func use(_ p: Provider) {
        UserDefaults.standard.set(p.rawValue, forKey: "provider")
        UserDefaults.standard.set("api", forKey: "connection")
    }

    func remove(_ p: Provider) -> Bool {
        guard KeyVault.remove(p) else { return false }
        if p == .custom { UserDefaults.standard.removeObject(forKey: "customURL") }
        p.models = []
        p.model = ""
        look()
        return true
    }

    func signInToRouter() {
        routerNote = nil
        OpenRouterSignIn.shared.start { key in
            self.finishing = true
            Task {
                self.routerNote = await self.connect(.openRouter, key: key)
                self.finishing = false
            }
        }
    }
}

/// Which AI Bubble thinks with: Wayzerr's "AI & apps" page, with its API and Cloud tabs.
/// Looking at a tab changes nothing. The AI in use carries the "Default" chip.
struct AISettings: View {
    @AppStorage("connection") private var connection = "api"
    @AppStorage("provider") private var providerName = Provider.claude.rawValue
    @AppStorage("cliTool") private var cliTool = "claude"
    private var shelf = Connected.shared
    private var info = CloudInfo.shared
    private var router = OpenRouterSignIn.shared

    @State private var tab = UserDefaults.standard.string(forKey: "connection") ?? "api"
    /// The company whose key is being pasted, and the one about to be removed.
    @State private var connecting: Provider?
    @State private var removing: Provider?
    @State private var key = ""
    @State private var address = ""
    @State private var trying: Task<Void, Never>?
    @State private var note: String?
    @State private var copied: String?
    /// The code from a sign-in page, on its way to the app that asked for it.
    @State private var pasted = ""
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL

    private var saved: Set<Provider> { shelf.saved }
    /// Always two to a line, however wide the window.
    private var two: [GridItem] {
        [GridItem(.flexible(), spacing: 12, alignment: .top), GridItem(.flexible(), spacing: 12, alignment: .top)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            summary.padding(.top, 6)
            tabs.padding(.top, 16).padding(.bottom, 20)
            Group { if tab == "api" { api } else if tab == "apple" { apple } else { cloud } }
                .modifier(RiseIn()).id(tab)
        }
        .foregroundStyle(Theme.ink)
        .onAppear {
            shelf.look()
            for agent in CloudAgent.all {
                info.look(agent.id)
                CloudAccount.of(agent).refresh()
            }
            // The list of the company in use is fetched again, quietly. Its key is in use anyway.
            if connection == "api", let p = Provider(rawValue: providerName), saved.contains(p) {
                Task { _ = await shelf.refresh(p) }
            }
        }
        .onDisappear { for agent in CloudAgent.all { CloudAccount.of(agent).keepSignedIn() } }
    }

    // MARK: The top

    private var summary: some View {
        var names = CloudAgent.all.filter { [.signedIn, .asking].contains(CloudAccount.of($0).state) }.map(\.name)
        if saved.contains(.openRouter) { names.append("OpenRouter") }
        return HStack(spacing: 8) {
            pill("API", Theme.apiInk, Theme.apiTint, saved.isEmpty ? nil : "\(saved.count) connected").layoutPriority(1)
            pill("CLI", Theme.cloudInk, Theme.cloudTint, names.isEmpty ? nil : names.joined(separator: ", "))
        }
    }

    private func pill(_ tag: String, _ ink: Color, _ tint: Color, _ text: String?) -> some View {
        HStack(spacing: 8) {
            Text(tag).font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(ink).fixedSize()
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(tint, in: RoundedRectangle(cornerRadius: 4))
            Text(text ?? "Not connected").font(Theme.font(13)).lineLimit(1)
                .foregroundStyle(text == nil ? Theme.soft : Theme.ink)
        }
        .padding(.leading, 6).padding(.trailing, 12).padding(.vertical, 5)
        // Drawn twice as wide and cut in half: a thin inner stroke leaves ticks at the round ends.
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            tabKey("api", "API", Art.key)
            tabKey("cli", "CLI", Art.cloud)
            tabKey("apple", "This Mac", Art.laptop)
        }
        .padding(3)
        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.edge, lineWidth: 1).allowsHitTesting(false))
    }

    private func tabKey(_ tag: String, _ title: String, _ icon: NSImage) -> some View {
        let on = tab == tag
        return Button { close(); tab = tag } label: {
            HStack(spacing: 7) {
                LineIcon(image: icon)
                Text(title).font(.system(size: 14, weight: .medium))
            }
            .foregroundStyle(on || hovered == tag ? Theme.ink : Theme.quiet)
            .padding(.horizontal, 16).frame(height: 32)
            .background {
                if on { RoundedRectangle(cornerRadius: 4).fill(Theme.picked).strokeBorder(Theme.edge, lineWidth: 1) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.97)).inkFocus(4)
        .onHover { over(tag, $0) }
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: This Mac

    private var apple: some View {
        VStack(alignment: .leading, spacing: 0) {
            hint("Apple's AI runs on this Mac. It is free, needs no account, has no limits, and what you say stays here.").padding(.bottom, 16)
            LazyVGrid(columns: two, spacing: 12) {
                cloudCard("Apple's AI", Art.laptop, ok: AppleBrain.available, isDefault: connection == "apple") {
                    Text(AppleBrain.available ? "Ready" : "Not available")
                } actions: {
                    small(AppleBrain.problem ?? "Good for quick commands in English and short texts. It makes more mistakes, and big jobs need a bigger AI.")
                    if connection != "apple", AppleBrain.available {
                        Button("Make default") { connection = "apple" }.buttonStyle(SmallKey())
                            .accessibilityLabel("Make Apple's AI the default")
                    }
                }
            }
        }
    }

    // MARK: API

    private var api: some View {
        let rows = Provider.allCases.filter(saved.contains)
        let left = Provider.allCases.filter { !saved.contains($0) }
        return VStack(alignment: .leading, spacing: 0) {
            hint("Connect an AI with an API key. You pay the provider for what you use.").padding(.bottom, 16)
            if rows.isEmpty {
                hint("No API key added yet. Pick a provider below.")
                    .frame(maxWidth: .infinity).padding(.vertical, 18).background { CardFace() }
            } else {
                LazyVGrid(columns: two, spacing: 12) { ForEach(rows) { providerCard($0) } }
            }

            if !left.isEmpty {
                Text("Add a provider").font(Theme.font(16, .bold)).accessibilityAddTraits(.isHeader)
                    .padding(.top, 32).padding(.bottom, 10)
                VStack(spacing: 12) {
                    // Pairs, so the form can open right under the tile that was pressed.
                    ForEach(Array(stride(from: 0, to: left.count, by: 2)), id: \.self) { i in
                        HStack(spacing: 12) {
                            tile(left[i])
                            if i + 1 < left.count { tile(left[i + 1]) } else { Color.clear.frame(height: 1) }
                        }
                        if let p = connecting, left[i..<min(i + 2, left.count)].contains(p) {
                            keyForm(p, title: "Connect \(p == .custom ? "your own server" : p.short)", go: "Connect")
                                .background(Reveal()).id(p)
                        }
                    }
                }
            }
        }
    }

    private func tile(_ p: Provider) -> some View {
        let on = hovered == p.id || connecting == p
        return Button {
            let same = connecting == p
            close()
            if !same { connecting = p }
        } label: {
            let connect = Text("Connect").font(Theme.font(13, .bold)).foregroundStyle(Theme.link).fixedSize()
            let name = Text(p.short).font(Theme.font(14, .bold)).lineLimit(1)
            HStack(spacing: 14) {
                Logo(image: p.logo, letter: String(p.short.prefix(1)))
                // In a small window the name matters more than the line below it, so "Connect" takes that line's place.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 3) {
                            name
                            Text(p.line).font(Theme.font(13)).foregroundStyle(Theme.soft).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        connect
                    }
                    VStack(alignment: .leading, spacing: 3) { name.minimumScaleFactor(0.8); connect }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 16).frame(maxWidth: .infinity).frame(height: 76)
            .background(Theme.tile, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(on ? Theme.edge : Theme.line, lineWidth: 1))
            .offset(y: hovered == p.id && !reduceMotion ? -2 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(Squish(scale: 0.98)).inkFocus(4)
        .onHover { over(p.id, $0) }
        .animation(.easeOut(duration: 0.15), value: hovered)
        .accessibilityLabel("Connect \(p.short). \(p.line)")
    }

    private func isDefault(_ p: Provider) -> Bool { connection == "api" && providerName == p.rawValue }

    /// The custom server's address without its https part.
    private var host: String { Provider.custom.base.replacingOccurrences(of: "^https?://", with: "", options: .regularExpression) }

    private func providerCard(_ p: Provider) -> some View {
        cloudCard(p == .custom ? "Your server" : p.short, p.logo, ok: true, isDefault: isDefault(p)) {
            Text(p == .custom ? host : "Key saved").truncationMode(.middle)
        } actions: {
            if connecting == p {
                keyForm(p, title: "Change key for \(p.short)", go: "Save")
            } else if removing == p {
                removal(p, "Remove \(p.short)? Its key is deleted from this Mac.")
            } else {
                models(of: p)
                HStack(spacing: 8) {
                    if !isDefault(p) {
                        Button("Make default") { shelf.use(p) }.buttonStyle(SmallKey())
                            .accessibilityLabel("Make \(p.short) the default")
                    }
                    Button(shelf.refreshing == p ? "Refreshing\u{2026}" : "Refresh") {
                        note = nil
                        Task {
                            let trouble = await shelf.refresh(p)
                            if connecting == nil { note = trouble.map { p.short + ": " + $0 } }
                        }
                    }
                    .buttonStyle(SmallKey()).disabled(shelf.refreshing != nil)
                    .accessibilityLabel("Refresh \(p.short) models")
                }
                HStack(spacing: 8) {
                    Button("Change key") { close(); connecting = p; address = p.base }
                        .buttonStyle(SmallKey()).accessibilityLabel("Change the \(p.short) key")
                    Button("Remove") { removing = p; note = nil }.buttonStyle(SmallKey(danger: true))
                        .accessibilityLabel("Remove \(p.short)")
                }
                if let note, note.hasPrefix(p.short + ": ") { hint(note, colour: Theme.red) }
            }
        }
    }

    /// The models of a company with a key, on its card.
    private func models(of p: Provider) -> some View {
        let current = shelf.picked[p] ?? ""
        return ModelPicker(who: p.short, models: (shelf.models[p] ?? []).map { CloudModel(id: $0, name: ModelPicker.title($0)) },
                           current: current.isEmpty ? nil : current, none: "No model picked",
                           open: isDefault(p)) { shelf.pick($0, for: p) }
    }

    /// The model, the plan's usage and the rest of a signed-in app.
    @ViewBuilder private func signedInParts(_ agent: CloudAgent, isDefault: Bool) -> some View {
        usage(of: agent)
        ModelPicker(who: agent.name, models: info.models[agent.id] ?? [], current: info.current[agent.id],
                    none: "\(agent.app) picks the model", open: isDefault) { info.pick($0, for: agent.id) }
        if info.chosen.contains(agent.id) {
            Button("Use automatic") { info.pick(nil, for: agent.id) }.buttonStyle(SmallKey())
                .accessibilityLabel("Let Bubble pick the \(agent.name) model")
        }
    }

    // MARK: Usage

    @ViewBuilder private func usage(of agent: CloudAgent) -> some View {
        let known = info.usage[agent.id], asking = info.asking.contains(agent.id)
        VStack(alignment: .leading, spacing: 6) {
            if !["claude", "codex"].contains(agent.id) || known?.lines.isEmpty == true {
                small("Usage isn't available for this one")
            } else if let known {
                ForEach(known.lines, id: \.label) { bar($0) }
                HStack(spacing: 8) {
                    // Numbers that aren't fresh say how old they are.
                    if -known.at.timeIntervalSinceNow > 90 { small("As of \(ago(known.at))") }
                    Button(asking ? "Checking\u{2026}" : "Refresh") { info.refresh(agent, force: true) }
                        .buttonStyle(.plain).font(Theme.font(12, .bold)).foregroundStyle(Theme.link).inkFocus(4)
                        .disabled(asking).accessibilityLabel("Refresh \(agent.name) usage")
                }
            } else {
                small(asking ? "Checking usage\u{2026}" : "Usage couldn't be checked")
            }
        }
    }

    private func bar(_ line: PlanUsage.Line) -> some View {
        // After the reset the old number says nothing any more.
        let over = line.resets.map { $0 < Date() } ?? false
        var text = over ? "\(line.label): reset since it was checked" : "\(line.label): \(Int(line.percent.rounded())) % used"
        if !over, let resets = line.resets {
            let day = Calendar.current.isDateInToday(resets) ? "" : resets.formatted(.dateTime.weekday(.abbreviated)) + " "
            text += ", resets \(day)\(resets.formatted(date: .omitted, time: .shortened))"
        }
        let part = over ? 0 : min(max(line.percent / 100, 0), 1)
        return VStack(alignment: .leading, spacing: 3) {
            small(text)
            GeometryReader { room in
                RoundedRectangle(cornerRadius: 2).fill(Theme.tint)
                    .overlay(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2).fill(Theme.glow).frame(width: room.size.width * part)
                    }
            }
            .frame(height: 4).accessibilityHidden(true)
        }
    }

    private func ago(_ date: Date) -> String {
        let minutes = Int(-date.timeIntervalSinceNow / 60)
        return minutes < 60 ? "\(max(minutes, 1)) min ago" : minutes < 1_440 ? "\(minutes / 60) h ago" : "\(minutes / 1_440) days ago"
    }

    /// Asks before a key goes.
    @ViewBuilder private func removal(_ p: Provider, _ question: String, go: String = "Remove") -> some View {
        hint(question, colour: Theme.ink)
        HStack(spacing: 8) {
            Button("Cancel") { removing = nil; note = nil }.buttonStyle(SmallKey())
                .accessibilityLabel("Keep \(p.short)")
            Button(go) { if shelf.remove(p) { close() } else { note = "Couldn't remove the key." } }
                .buttonStyle(SmallKey(danger: true)).accessibilityLabel("\(go), \(p.short)")
        }
        if let note { hint(note, colour: Theme.red) }
    }

    private func keyForm(_ p: Provider, title: String, go: String) -> some View {
        let changing = saved.contains(p), busy = trying != nil
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if !changing { Logo(image: p.logo, letter: String(p.short.prefix(1)), size: 28) }
                Text(title).font(Theme.font(changing ? 14 : 16, .bold))
            }
            if p == .custom {
                VStack(alignment: .leading, spacing: 6) {
                    Text("API address").font(Theme.font(13, .bold))
                    TextField("https://\u{2026}/v1", text: $address)
                        .inkField().onSubmit { save(p) }.accessibilityLabel("API address")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                if p == .custom { Text("API key (optional)").font(Theme.font(13, .bold)) }
                SecureField(changing ? "Paste a new key" : p == .custom ? "Paste its key, if it has one"
                            : "Paste your \(p.short) API key", text: $key)
                    .inkField().onSubmit { save(p) }.accessibilityLabel("\(p.short) API key")
            }
            if let note { hint(note, colour: Theme.red) }
            hint(p == .custom ? "An AI on this Mac works too, for example http://localhost:11434/v1 for Ollama."
                 : "Get a key: \(p.keyPage). Your key is kept in the Mac's Keychain.")
                .textSelection(.enabled)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel") { if changing { stopTrying(); connecting = nil; key = ""; note = nil } else { close() } }
                    .buttonStyle(KeyButton()).accessibilityLabel("Cancel connecting \(p.short)")
                Button(busy ? "Connecting\u{2026}" : go) { save(p) }.buttonStyle(KeyButton(kind: .main))
                    .disabled(busy || !ready(p))
                    .accessibilityLabel(busy ? "Connecting \(p.short)" : "\(go) \(p.short)")
            }
        }
        .padding(changing ? 0 : 16)
        .background { if !changing { CardFace() } }
    }

    // MARK: Cloud

    private var cloud: some View {
        VStack(alignment: .leading, spacing: 0) {
            hint("Sign in with the AI plan you already pay for, with no API key. Bubble then thinks with it.")
                .padding(.bottom, 16)
            LazyVGrid(columns: two, spacing: 12) {
                ForEach(CloudAgent.all.prefix(3)) { agentCard($0) }
                routerCard
                ForEach(CloudAgent.all.dropFirst(3)) { agentCard($0) }
                serverCard
            }
        }
    }

    private func agentCard(_ agent: CloudAgent) -> some View {
        let account = CloudAccount.of(agent), state = account.state
        let isDefault = connection == "cli" && cliTool == agent.id
        let signedIn = state == .signedIn || state == .asking
        return cloudCard(agent.name, agent.logo, ok: signedIn, isDefault: isDefault) {
            switch state {
            case .signedIn, .asking: good("Signed in")
            case .missing, .signedOut: Text("Use your \(agent.name) plan")
            case .settingUp: Text("Downloading\u{2026}")
            case .checking: Text("Checking\u{2026}")
            case .signingIn: Text("Finish in your browser")
            case .signingOut: Text("Signing out\u{2026}")
            case .unknown: Text("Couldn't check the sign-in")
            }
        } actions: {
            if let about = agent.note, !signedIn { small(about) }
            if let trouble = account.note { hint(trouble, colour: Theme.red).textSelection(.enabled) }
            switch state {
            case .missing, .signedOut:
                wide("Sign in", Art.login, label: "Sign in to \(agent.name)") { pasted = ""; account.signIn() }
                if state == .missing {
                    if account.canSetUp {
                        small("Downloads \(agent.app) first, \(agent.package == nil ? "with its maker's installer" : "from npm, for Bubble only")")
                    } else {
                        small("It needs Node.js. Or paste the install command into Terminal.")
                        HStack(spacing: 8) {
                            Button(copied == agent.id ? "Copied" : "Copy command") { copy(account) }.buttonStyle(SmallKey())
                                .accessibilityLabel(copied == agent.id ? "Copied" : "Copy the command that installs \(agent.app)")
                            Button("Look again") { copied = nil; account.refresh() }.buttonStyle(SmallKey())
                                .accessibilityLabel("Look for \(agent.app) again")
                        }
                    }
                }
            case .settingUp:
                busy("Downloading \(agent.app) (one time)\u{2026}")
                Button("Cancel") { account.cancel() }.buttonStyle(SmallKey())
                    .accessibilityLabel("Cancel downloading \(agent.app)")
            case .signingIn:
                busy("Sign in to \(agent.name) in your browser.")
                if let code = account.code {
                    Text(code).font(.system(size: 22, weight: .bold, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.6).textSelection(.enabled)
                        .accessibilityLabel("Your code: \(code)")
                }
                if account.wantsCode, ["claude", "gemini", "augment"].contains(agent.id) {
                    TextField("Paste the code from the page", text: $pasted).inkField()
                        .onSubmit { account.send(code: pasted); pasted = "" }
                        .accessibilityLabel("Code from the \(agent.name) sign-in page")
                    Button("Send code") { account.send(code: pasted); pasted = "" }.buttonStyle(SmallKey())
                        .accessibilityLabel("Send the code to \(agent.app)")
                }
                // Copilot may show its code without naming the page to type it on.
                if let page = account.page
                    ?? (agent.id == "copilot" && account.code != nil ? URL(string: "https://github.com/login/device") : nil) {
                    Button("Open sign-in page") { openURL(page) }.buttonStyle(SmallKey())
                        .accessibilityLabel("Open the \(agent.name) sign-in page")
                }
                Button("Cancel") { account.cancel() }.buttonStyle(SmallKey())
                    .accessibilityLabel("Cancel signing in to \(agent.name)")
            case .signedIn:
                signedInParts(agent, isDefault: isDefault)
                HStack(spacing: 8) {
                    if !isDefault {
                        Button("Make default") { cliTool = agent.id; connection = "cli" }.buttonStyle(SmallKey())
                            .accessibilityLabel("Make \(agent.name) the default")
                    }
                    // An app that can't be signed out from here says at once how to do it.
                    Button("Sign out") { if agent.logout == nil { account.signOut() } else { account.askSignOut() } }
                        .buttonStyle(SmallKey(danger: true)).accessibilityLabel("Sign out of \(agent.name)")
                }
            case .asking:
                small("\(agent.app) in your terminal is signed out too.")
                HStack(spacing: 8) {
                    Button("Cancel") { account.keepSignedIn() }.buttonStyle(SmallKey())
                        .accessibilityLabel("Stay signed in to \(agent.name)")
                    Button("Sign out") { account.signOut() }.buttonStyle(SmallKey(danger: true))
                        .accessibilityLabel("Sign out of \(agent.name)")
                }
            case .unknown:
                Button("Check again") { account.refresh() }.buttonStyle(SmallKey())
                    .accessibilityLabel("Check \(agent.name) again")
            case .checking, .signingOut: EmptyView()
            }
        }
        // Only an app that is signed in is asked for its models and usage.
        .task(id: signedIn) { if signedIn { info.refresh(agent) } }
    }

    private func busy(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            small(text)
        }
    }

    /// OpenRouter gives Bubble a key of its own when you sign in, so it also shows on the API tab.
    private var routerCard: some View {
        let on = saved.contains(.openRouter)
        return cloudCard("OpenRouter", Art.openRouter, ok: on, isDefault: on && isDefault(.openRouter)) {
            if on { good("Signed in") }
            else if router.waiting { Text("Finish in your browser") }
            else if shelf.finishing { Text("Connecting\u{2026}") }
            else { Text("Hundreds of models") }
        } actions: {
            if let trouble = router.note ?? shelf.routerNote, !on { hint(trouble, colour: Theme.red) }
            if on, removing == .openRouter {
                removal(.openRouter, "Sign out? Its key is deleted from this Mac.", go: "Sign out")
            } else if on {
                models(of: .openRouter)
                keyActions(.openRouter, "Sign out")
            } else if router.waiting {
                Button("Cancel") { router.cancel() }.buttonStyle(SmallKey())
                    .accessibilityLabel("Cancel signing in to OpenRouter")
            } else if !shelf.finishing {
                wide("Sign in", Art.login, label: "Sign in to OpenRouter") { shelf.signInToRouter() }
            }
        }
    }

    private var serverCard: some View {
        let on = saved.contains(.custom)
        return cloudCard("Any server", Art.cloud, ok: on, isDefault: on && isDefault(.custom), dashed: !on) {
            if on { good("Connected \u{00B7} \(host.prefix { $0 != "/" })") } else { Text("Anything that talks like OpenAI") }
        } actions: {
            if on, removing == .custom {
                removal(.custom, "Remove it? Its address and key are deleted from this Mac.")
            } else if on {
                models(of: .custom)
                keyActions(.custom, "Remove")
            } else {
                wide("Connect a server", Art.plus) { close(); tab = "api"; connecting = .custom }
            }
        }
    }

    private func keyActions(_ p: Provider, _ leave: String) -> some View {
        HStack(spacing: 8) {
            if !isDefault(p) {
                Button("Make default") { shelf.use(p) }.buttonStyle(SmallKey())
                    .accessibilityLabel("Make \(p == .custom ? "your server" : p.short) the default")
            }
            Button(leave) { removing = p; note = nil }.buttonStyle(SmallKey(danger: true))
                .accessibilityLabel(p == .custom ? "Remove your server" : "\(leave) of \(p.short)")
        }
    }

    private func cloudCard<Line: View, Actions: View>(_ name: String, _ logo: NSImage?, ok: Bool, isDefault: Bool,
                                                      dashed: Bool = false,
                                                      @ViewBuilder line: () -> Line,
                                                      @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Logo(image: logo, letter: String(name.prefix(1)))
                VStack(alignment: .leading, spacing: 2) {
                    let title = Text(name).font(.system(size: 16, weight: .bold)).lineLimit(1)
                    if isDefault {
                        // In a small window the chip goes below the name instead of cutting it.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { title; defaultChip }
                            VStack(alignment: .leading, spacing: 4) { title.minimumScaleFactor(0.75); defaultChip }
                        }
                    } else { title.minimumScaleFactor(0.75) }
                    line().font(Theme.font(13)).foregroundStyle(Theme.soft).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.bottom, 4)
            // Buttons to connect line up at the bottom; a connected card reads from the top, however tall its neighbour is.
            if !ok { Spacer(minLength: 0) }
            actions()
            if ok { Spacer(minLength: 0) }
        }
        .padding(16).frame(maxWidth: .infinity, minHeight: 140, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.tile, in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4)
            .strokeBorder(ok ? Theme.okEdge : dashed ? Theme.edge : Theme.line,
                          style: StrokeStyle(lineWidth: 1, dash: dashed ? [4, 3] : []))
            .allowsHitTesting(false))
    }

    // MARK: Small parts

    private func good(_ text: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(Theme.ok).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(text).foregroundStyle(Theme.ok)
        }
    }

    private func wide(_ title: String, _ icon: NSImage, label: String? = nil, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { HStack(spacing: 8) { LineIcon(image: icon, size: 18); Text(title).lineLimit(1) } }
            .buttonStyle(WideKey()).accessibilityLabel(label ?? title)
    }

    private var defaultChip: some View {
        Text("Default").font(Theme.font(11, .bold)).foregroundStyle(Theme.soft).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(Theme.tint, in: RoundedRectangle(cornerRadius: 4))
    }

    private func hint(_ text: String, colour: Color = Theme.soft) -> some View {
        Text(text).font(Theme.font(13)).lineSpacing(3).foregroundStyle(colour).fixedSize(horizontal: false, vertical: true)
    }

    private func small(_ text: String) -> some View {
        Text(text).font(Theme.font(12)).lineSpacing(2).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
    }

    private func over(_ id: String, _ inside: Bool) {
        if inside { hovered = id } else if hovered == id { hovered = nil }
    }

    // MARK: Doing it

    private func stopTrying() { trying?.cancel(); trying = nil }

    private func close() {
        stopTrying()
        connecting = nil; removing = nil; key = ""; address = ""; note = nil
    }

    private func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func ready(_ p: Provider) -> Bool { !clean(p == .custom ? address : key).isEmpty }

    private func save(_ p: Provider) {
        guard trying == nil, ready(p) else { return }
        note = nil
        let key = clean(key), address = clean(address)
        trying = Task {
            let trouble = await shelf.connect(p, key: key, address: address)
            // Cancelled: the form is gone, or already open for someone else.
            guard !Task.isCancelled else { return }
            trying = nil
            if let trouble { note = trouble } else { close() }
        }
    }

    private func copy(_ account: CloudAccount) {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(account.installCommand, forType: .string) { copied = account.agent.id }
    }
}

/// The models of one AI, best first: the one in use, ten of them, and ten more each press.
private struct ModelPicker: View {
    let who: String
    let models: [CloudModel]
    let current: String?
    /// What to say when no model of the list is asked for.
    let none: String
    let pick: (String) -> Void
    @State private var open: Bool
    @State private var count = 10
    @State private var search = ""
    @State private var hovered: String?

    init(who: String, models: [CloudModel], current: String?, none: String, open: Bool, pick: @escaping (String) -> Void) {
        self.who = who
        self.models = models
        self.current = current
        self.none = none
        self.pick = pick
        _open = State(initialValue: open)
    }

    private static let nice = ["claude-opus-5-6": "Opus 5.6", "claude-opus-5-5": "Opus 5.5", "claude-sonnet-5-6": "Sonnet 5.6",
                               "claude-sonnet-5-5": "Sonnet 5.5", "claude-haiku-5-5": "Haiku 5.5", "claude-fable-5-2": "Fable 5.2"]
    static func title(_ id: String) -> String { nice[id] ?? id }

    private var using: CloudModel? {
        current.map { id in models.first { $0.id == id } ?? CloudModel(id: id, name: Self.title(id)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Text("Model").font(Theme.font(13, .bold))
                    Text(using?.name ?? none).font(Theme.font(13)).foregroundStyle(Theme.soft)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if !models.isEmpty { Text(open ? "Hide" : "Change").font(Theme.font(12, .bold)).foregroundStyle(Theme.link).fixedSize() }
                }
                .frame(minHeight: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).inkFocus(4).disabled(models.isEmpty)
            .accessibilityLabel("\(who) model: \(using?.name ?? none)")
            .accessibilityValue(open ? "Open" : "Closed")
            if open, !models.isEmpty { list }
        }
    }

    private var found: [CloudModel] {
        let words = search.split(separator: " ")
        return words.isEmpty ? models : models.filter { model in
            words.allSatisfy { model.id.localizedCaseInsensitiveContains($0) || model.name.localizedCaseInsensitiveContains($0) }
        }
    }

    /// The first `count`, and always the one in use.
    private var shown: [CloudModel] {
        let first = Array(found.prefix(count))
        guard search.isEmpty, let using, !first.contains(where: { $0.id == using.id }) else { return first }
        return [using] + first
    }

    @ViewBuilder private var list: some View {
        let shown = shown
        if models.count > 10 {
            TextField("Search \(models.count) models", text: $search).inkField().accessibilityLabel("Search \(who) models")
        }
        if shown.isEmpty {
            Text("No model with that name.").font(Theme.font(13)).foregroundStyle(Theme.soft)
        } else {
            VStack(spacing: 0) { ForEach(shown) { line($0) } }
                .padding(4)
                .background(Theme.paper, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.edge, lineWidth: 1).allowsHitTesting(false))
        }
        if found.count > count {
            Button("Load more models") { count += 10 }.buttonStyle(SmallKey())
                .accessibilityLabel("Load more \(who) models")
        }
    }

    private func line(_ model: CloudModel) -> some View {
        let id = model.id, on = id == current
        return Button { pick(id) } label: {
            HStack(spacing: 8) {
                Text(model.name).font(Theme.font(13, on ? .bold : .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if on { LineIcon(image: Art.check, size: 14).foregroundStyle(Theme.glow) }
            }
            .foregroundStyle(on || hovered == id ? Theme.ink : Theme.quiet)
            .padding(.horizontal, 10).frame(height: 30)
            .background(on ? Theme.picked : hovered == id ? Theme.tint : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).inkFocus(4)
        .onHover { if $0 { hovered = id } else if hovered == id { hovered = nil } }
        .accessibilityLabel("Use \(model.name)")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// How Wayzerr brings in a tab: it fades in while rising six points.
private struct RiseIn: ViewModifier {
    @State private var here = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.opacity(here || reduceMotion ? 1 : 0).offset(y: here || reduceMotion ? 0 : 6)
            .onAppear {
                withAnimation(reduceMotion ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.28)) { here = true }
            }
    }
}

/// Behind something that just opened: moves the page so all of it can be seen.
private struct Reveal: NSViewRepresentable {
    final class Spot: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // After the page has made room for it.
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil else { return }
                scrollToVisible(bounds.insetBy(dx: 0, dy: -12))
            }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    func makeNSView(context: Context) -> Spot { Spot() }
    func updateNSView(_ view: Spot, context: Context) {}
}

private extension Provider {
    /// Nil shows the first letter instead.
    var logo: NSImage? {
        switch self {
        case .openAI: Art.openAI
        case .claude: Art.claude
        case .google: Art.gemini
        case .xAI: Art.xAI
        case .openRouter: Art.openRouter
        case .groq: Art.groq
        case .mistral: Art.mistral
        case .deepSeek: nil
        case .custom: Art.cloud
        }
    }
}

private extension CloudAgent {
    var logo: NSImage? {
        switch id {
        case "claude": Art.claude
        case "codex": Art.openAI
        case "gemini": Art.gemini
        case "cursor": Art.cursor
        case "copilot": Art.gitHub
        default: nil
        }
    }
}

/// Wayzerr's small grey button.
private struct SmallKey: ButtonStyle {
    var danger = false

    func makeBody(configuration: Configuration) -> some View {
        Squish(scale: 0.96).makeBody(configuration: configuration)
            .font(.system(size: 13, weight: .medium)).lineLimit(1)
            .foregroundStyle(danger ? Theme.red : Theme.ink)
            .padding(.horizontal, 11).frame(height: 28)
            .modifier(Glow(fill: Theme.raised, edge: Theme.edge))
    }
}

/// Wayzerr's wide sign-in button.
private struct WideKey: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        Squish(scale: 0.98).makeBody(configuration: configuration)
            .font(Theme.font(14, .bold))
            .foregroundStyle(enabled ? Theme.onAccent : Theme.soft)
            .frame(maxWidth: .infinity).frame(height: 40)
            .modifier(Glow(fill: enabled ? Theme.accent : Theme.raised, edge: enabled ? .clear : Theme.line))
    }
}

/// A flat face that gets a touch lighter under the pointer.
private struct Glow: ViewModifier {
    let fill: Color, edge: Color
    @State private var hover = false
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        content
            .background {
                shape.fill(fill)
                shape.fill(Theme.ink).opacity(hover && enabled ? 0.08 : 0)
                shape.strokeBorder(edge, lineWidth: 1)
            }
            .contentShape(shape)
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.15), value: hover)
            .inkFocus(4)
    }
}
