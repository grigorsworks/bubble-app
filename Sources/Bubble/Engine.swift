import Foundation
import Security

/// Builds the AI connection the user picked in Settings.
enum Engine {
    private static var provider: Provider { Provider(rawValue: UserDefaults.standard.string(forKey: "provider") ?? "") ?? .claude }
    private static var usesCloud: Bool { UserDefaults.standard.string(forKey: "connection") == "cli" }
    /// Apple's own model on this Mac: no account, no key, no limits.
    private static var usesApple: Bool { UserDefaults.standard.string(forKey: "connection") == "apple" }
    private static var cloud: String { UserDefaults.standard.string(forKey: "cliTool") ?? "claude" }

    /// Changes whenever the choice in Settings changes, so the app knows when to reconnect.
    static var choice: String {
        if usesApple { return "apple|\(AppleBrain.available)" }
        let changes = String(UserDefaults.standard.integer(forKey: "keyChanges"))
        return (usesCloud ? ["cli", cloud, CloudChoice.picked(cloud) ?? "", changes] : ["api", provider.rawValue, provider.model, provider.base, changes])
            .joined(separator: "|")
    }

    /// Nil when there is nothing usable yet; `problem` then says why.
    static func makeBrain() -> Brain? {
        if usesApple { return AppleBrain.available ? AppleBrain() : nil }
        if usesCloud {
            guard let agent = CloudAgent.find(cloud), let path = agent.path else { return nil }
            let model = CloudChoice.picked(agent.id)
            if agent.id == "claude" { return ClaudeCLI(path: path, model: model, choosesModel: true) }
            // Without a list the first message is left to the app's own model; the list is there for the next one.
            if CloudChoice.list(agent.id).isEmpty { Task { @MainActor in CloudInfo.shared.refresh(agent) } }
            return AgentCLI(agent: agent, path: path, model: model, choosesModel: true)
        }
        let p = provider, key = KeyVault.read(p)
        guard !p.model.isEmpty, key != nil || (p == .custom && p.isConnected) else { return nil }
        switch p {
        case .claude: return ClaudeAPI(key: key ?? "", model: p.model)
        case .openAI: return OpenAIAPI(key: key ?? "", model: p.model)
        default: return ChatAPI(provider: p, key: key ?? "", model: p.model)
        }
    }

    /// Why nothing is connected, in plain words.
    static var problem: String? {
        if usesApple { return AppleBrain.problem }
        if usesCloud {
            guard let agent = CloudAgent.find(cloud) else { return "Pick another AI in Settings. Bubble can't use this one." }
            return agent.path == nil && agent.id != "claude" ? "\(agent.app) isn't on this Mac yet. Set up \(agent.name) in Settings." : nil
        }
        return provider.isConnected && provider.model.isEmpty ? "Pick a model for \(provider.rawValue) in Settings." : nil
    }
}

extension KeyVault {
    /// Read only at the moment a connection is made. Never shown, logged or stored anywhere else.
    static func read(_ p: Provider) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "local.bubble.app.apikey",
                                    kSecAttrAccount as String: p.rawValue,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else { return nil }
        return key
    }
}
