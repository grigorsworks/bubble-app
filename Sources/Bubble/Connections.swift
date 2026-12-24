import Foundation
import Security

/// A company you connect with an API key: the same list as Wayzerr's. The raw value names its key in the Keychain.
enum Provider: String, CaseIterable, Identifiable, Sendable {
    case openAI = "OpenAI", claude = "Claude", google = "Google Gemini", xAI = "xAI", openRouter = "OpenRouter"
    case groq = "Groq", mistral = "Mistral", deepSeek = "DeepSeek", custom = "Custom"

    var id: String { rawValue }
    var title: String { self == .claude ? "Anthropic (Claude)" : rawValue }
    var short: String { self == .claude ? "Anthropic" : rawValue }

    var line: String {
        switch self {
        case .openAI: "GPT models"
        case .claude: "Claude models"
        case .google: "Gemini models"
        case .xAI: "Grok models"
        case .openRouter: "Hundreds of models"
        case .groq: "Very fast open models"
        case .mistral: "Mistral models"
        case .deepSeek: "DeepSeek models"
        case .custom: "Any OpenAI-compatible API"
        }
    }

    var keyPage: String {
        switch self {
        case .openAI: "platform.openai.com/api-keys"
        case .claude: "console.anthropic.com/settings/keys"
        case .google: "aistudio.google.com/apikey"
        case .xAI: "console.x.ai"
        case .openRouter: "openrouter.ai/keys"
        case .groq: "console.groq.com/keys"
        case .mistral: "console.mistral.ai/api-keys"
        case .deepSeek: "platform.deepseek.com/api_keys"
        case .custom: ""
        }
    }

    /// Where it lives, up to the part every request shares. Custom is whatever the user typed.
    var base: String {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .claude: "https://api.anthropic.com/v1"
        case .google: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .xAI: "https://api.x.ai/v1"
        case .openRouter: "https://openrouter.ai/api/v1"
        case .groq: "https://api.groq.com/openai/v1"
        case .mistral: "https://api.mistral.ai/v1"
        case .deepSeek: "https://api.deepseek.com/v1"
        case .custom: UserDefaults.standard.string(forKey: "customURL") ?? ""
        }
    }

    private var modelSetting: String {
        switch self { case .claude: "claudeModel"; case .openAI: "openAIModel"; default: "model." + rawValue }
    }
    var model: String {
        get {
            let saved = (UserDefaults.standard.string(forKey: modelSetting) ?? "").trimmingCharacters(in: .whitespaces)
            return saved.isEmpty && self == .claude ? "claude-sonnet-5-5" : saved
        }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: modelSetting) }
    }
    /// The list the company gave when it was connected.
    var models: [String] {
        get { UserDefaults.standard.stringArray(forKey: "models." + rawValue) ?? [] }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "models." + rawValue) }
    }

    /// Your own server may work without a key.
    var isConnected: Bool { self == .custom ? !base.isEmpty : KeyVault.hasKey(self) }

    /// A web address Bubble may send a key and your screen to: https, or a server on this Mac.
    static func cleanAddress(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        if text.hasSuffix("/chat/completions") { text.removeLast("/chat/completions".count) }
        guard let url = URLComponents(string: text), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        let here = ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host.lowercased())
        return url.scheme == "https" || (url.scheme == "http" && here) ? text : nil
    }

    /// What to start with, from the company's list: fast and cheap, but still clever. The user can change it.
    func favourite(in list: [String]) -> String {
        // Each wish is tried in turn, and the newest model that fits it wins.
        let wishes: [String] = switch self {
        case .openAI: ["^gpt-[0-9.]+-(mini|terra)$", "^gpt-[0-9.]+$", "^gpt-"]
        case .claude: ["^claude-sonnet-5-5(-[0-9]{8})?$", "sonnet"]
        case .google: ["^gemini-[0-9.]+-flash$", "^gemini-[0-9.]+-flash-preview$", "^gemini-.*flash", "^gemini"]
        case .xAI: ["^grok-[0-9.-]*(mini|fast)(-latest)?$", "^grok-[0-9.-]*(mini|fast)", "^grok-[0-9.]+$", "^grok"]
        case .openRouter: ["^anthropic/claude-sonnet-5[.-]5$", "^google/gemini-[0-9.]+-flash$", "^openai/gpt-[0-9.]+-mini$",
                           "^openrouter/auto$"]
        case .groq: ["gpt-oss-120b", "llama.*versatile", "llama"]
        case .mistral: ["^mistral-medium-latest$", "^mistral-medium", "latest$"]
        case .deepSeek: ["flash", "^deepseek-chat$"]
        case .custom: []
        }
        for wish in wishes {
            let hits = list.filter { $0.range(of: wish, options: .regularExpression) != nil }
            if let best = hits.max(by: { CloudChoice.version($0).lexicographicallyPrecedes(CloudChoice.version($1)) }) { return best }
        }
        return list.first ?? ""
    }

    /// The newest and most useful first: by the company's own dates where it gives them, else by version.
    /// Previews, old snapshots and special kinds go to the back.
    static func bestFirst(_ ids: [String], made: [String: Double]) -> [String] {
        func aside(_ id: String) -> Bool {
            id.range(of: "preview|exp|instruct|gpt-3|-20\\d\\d-?\\d\\d-?\\d\\d|-\\d{4}$|codex|search",
                     options: .regularExpression) != nil
        }
        return ids.enumerated().sorted { a, b in
            if aside(a.element) != aside(b.element) { return !aside(a.element) }
            let x = made[a.element] ?? 0, y = made[b.element] ?? 0
            if x != y { return x > y }
            let v = CloudChoice.version(a.element), w = CloudChoice.version(b.element)
            return v != w ? w.lexicographicallyPrecedes(v) : a.offset < b.offset
        }.map(\.element)
    }
}

/// API keys live only in the Mac's Keychain.
enum KeyVault {
    private static func query(_ p: Provider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.bubble.app.apikey",
         kSecAttrAccount as String: p.rawValue]
    }
    /// A counter, never the key: it tells the app to reconnect.
    static func keyChanged() {
        UserDefaults.standard.set(UserDefaults.standard.integer(forKey: "keyChanges") + 1, forKey: "keyChanges")
    }
    static func hasKey(_ p: Provider) -> Bool {
        SecItemCopyMatching(query(p) as CFDictionary, nil) == errSecSuccess
    }
    static func save(_ key: String, for p: Provider) -> Bool {
        defer { keyChanged() }
        let data = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(query(p) as CFDictionary, data as CFDictionary)
        if status == errSecItemNotFound {
            return SecItemAdd(query(p).merging(data) { $1 } as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }
    static func remove(_ p: Provider) -> Bool {
        defer { keyChanged() }
        let status = SecItemDelete(query(p) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// An AI you sign in to with your own plan. Bubble runs the company's own command-line app, which keeps the sign-in.
struct CloudAgent: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    /// The company's app that does the work, and its command.
    let app: String, command: String
    /// Its npm package, downloaded only when the user presses Set up.
    var package: String?
    /// Otherwise the user runs this in Terminal.
    var script: String?
    var login: [String]
    var logout: [String]? = nil
    var folders: [String] = []
    var note: String?

    static let all: [CloudAgent] = [
        CloudAgent(id: "claude", name: "Claude", app: "Claude Code", command: "claude",
                   script: "curl -fsSL https://claude.ai/install.sh | bash",
                   login: ["auth", "login", "--claudeai"], logout: ["auth", "logout"], folders: ["~/.claude/local"]),
        CloudAgent(id: "codex", name: "ChatGPT", app: "Codex", command: "codex", package: "@openai/codex",
                   login: ["login"], logout: ["logout"],
                   folders: ["/Applications/Codex.app/Contents/Resources", "~/.codex/bin"]),
        CloudAgent(id: "gemini", name: "Gemini", app: "Gemini CLI", command: "gemini", package: "@google/gemini-cli",
                   login: ["-p", "Reply with just the word OK.", "--skip-trust", "-o", "text"],
                   note: "Google has moved free and personal plans away from this app, so it may refuse them."),
        CloudAgent(id: "cursor", name: "Cursor", app: "Cursor CLI", command: "cursor-agent",
                   script: "curl -fsS https://cursor.com/install | bash",
                   login: ["login"], logout: ["logout"], folders: ["~/.cursor/bin"]),
        CloudAgent(id: "augment", name: "Augment", app: "Auggie", command: "auggie", package: "@augmentcode/auggie",
                   login: ["login", "--headless"], logout: ["logout"]),
        CloudAgent(id: "amp", name: "Amp", app: "Amp CLI", command: "amp", package: "@ampcode/cli",
                   login: ["login"], logout: ["logout"], folders: ["~/.amp/bin"]),
        CloudAgent(id: "copilot", name: "GitHub Copilot", app: "Copilot CLI", command: "copilot", package: "@github/copilot",
                   login: ["login", "--web-flow"]),
    ]
    static func find(_ id: String) -> CloudAgent? { all.first { $0.id == id } }
    static let claude = all[0]

    /// Where Bubble keeps the apps it set up itself.
    static let home = NSHomeDirectory() + "/Library/Application Support/Bubble/cli"

    /// An app opened from Finder has no shell PATH, so the usual places are checked. Only looks for files.
    static var places: [String] {
        let home = NSHomeDirectory(), nvm = "\(home)/.nvm/versions/node"
        let nodes = ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { "\(nvm)/\($0)/bin" }
        return ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin",
                "\(home)/.volta/bin", "\(home)/Library/pnpm", "\(home)/.asdf/shims", "\(home)/.local/share/mise/shims",
                "/opt/local/bin", "/usr/bin"] + nodes
    }
    static func program(_ command: String, in folders: [String] = []) -> String? {
        (folders + places).map { "\($0)/\(command)" }.first { path in
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue,
                  FileManager.default.isExecutableFile(atPath: path) else { return false }
            return startable(path)
        }
    }
    /// Some packages first put a text file where the program will go.
    private static func startable(_ path: String) -> Bool {
        guard let file = FileHandle(forReadingAtPath: path), let head = try? file.read(upToCount: 4), head.count == 4 else { return false }
        try? file.close()
        let magic = head.map { String(format: "%02x", $0) }.joined()
        return ["cffaedfe", "cefaedfe", "cafebabe", "bebafeca"].contains(magic) || head.starts(with: Data("#!".utf8))
    }

    var path: String? {
        Self.program(command, in: ["\(Self.home)/node_modules/.bin"]
                     + folders.map { NSString(string: $0).expandingTildeInPath })
    }

    /// Only what these apps need to run, plus the folder that holds `node`.
    static func environment(for path: String) -> [String: String] {
        let old = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        for name in ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "LC_ALL", "SSH_AUTH_SOCK", "__CF_USER_TEXT_ENCODING"] {
            env[name] = old[name]
        }
        let folder = (path as NSString).deletingLastPathComponent
        let node = program("node").map { ($0 as NSString).deletingLastPathComponent }
        env["PATH"] = ([folder, node].compactMap { $0 } + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]).joined(separator: ":")
        env["NO_COLOR"] = "1"
        return env
    }
}
