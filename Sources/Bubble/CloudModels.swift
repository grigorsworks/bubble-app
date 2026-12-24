import Foundation
import Observation

// The models and the plan usage of the CLI apps. Everything is asked from the company's own program over its own
// commands and protocol; Bubble never reads a token or a sign-in file for it.

struct CloudModel: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
}

/// How much of the plan is used. No lines means this app can't say.
struct PlanUsage: Codable, Equatable, Sendable {
    struct Line: Codable, Equatable, Sendable {
        var label: String
        var percent: Double
        var resets: Date?
    }
    var lines: [Line]
    var at = Date()
}

/// What is chosen and cached, per app. Plain UserDefaults, so it can be read from any thread.
enum CloudChoice {
    private static var store: UserDefaults { .standard }

    static func list(_ agent: String) -> [CloudModel] {
        store.data(forKey: "cloudModels." + agent).flatMap { try? JSONDecoder().decode([CloudModel].self, from: $0) } ?? []
    }

    /// An empty answer keeps the old list: it usually means "couldn't ask".
    static func save(_ models: [CloudModel], for agent: String) {
        var seen = Set<String>()
        let clean = models.filter { sound($0.id) && seen.insert($0.id).inserted }
        guard !clean.isEmpty, clean != list(agent) else { return }
        store.set(try? JSONEncoder().encode(clean), forKey: "cloudModels." + agent)
    }

    /// An id goes onto a command line, so it may not look like a switch or hold odd characters.
    static func sound(_ id: String) -> Bool {
        id.count <= 120 && id.range(of: "^[A-Za-z0-9][A-Za-z0-9._:/@=\\[\\]-]*$", options: .regularExpression) != nil
    }

    /// Only what the user chose themself. This is part of `Engine.choice`.
    static func picked(_ agent: String) -> String? {
        store.string(forKey: "cloudModel." + agent).flatMap { sound($0) ? $0 : nil }
    }

    static func pick(_ model: String?, for agent: String) {
        store.set(model, forKey: "cloudModel." + agent)
        store.removeObject(forKey: "cloudRefused." + agent)
    }

    /// Bubble's own pick from the app's list. Nil leaves it to the app.
    static func automatic(_ agent: String) -> String? {
        guard let id = rule(agent, list(agent).map(\.id)), id != store.string(forKey: "cloudRefused." + agent) else { return nil }
        return id
    }

    static func refused(_ model: String, for agent: String) { store.set(model, forKey: "cloudRefused." + agent) }

    static func effective(_ agent: String) -> String? { picked(agent) ?? automatic(agent) }

    static func rule(_ agent: String, _ ids: [String]) -> String? {
        switch agent {
        // Decided by the user: Sonnet 5.5, not Haiku and not Opus.
        // Once that one is gone, the newest Sonnet: the CLI's own choice would be Opus.
        case "claude": ids.first { $0 == "claude-sonnet-5-5" } ?? fast(ids.filter { $0.hasPrefix("claude-") }, ["sonnet"])
        case "amp": nil
        case "codex": fast(ids, ["mini|terra", "flash", "fast|spark"])
        case "gemini": fast(ids, ["flash"])
        // These offer several companies' models, where Sonnet is a middle one too.
        default: fast(ids, ["mini|terra", "flash", "fast", "sonnet"])
        }
    }

    /// The newest of the first kind there is. Words count only on their own: "gemini" is not a "mini".
    static func fast(_ ids: [String], _ kinds: [String]) -> String? {
        func has(_ id: String, _ words: String) -> Bool {
            id.range(of: "(^|[-_./: \\[])(\(words))($|[-_./: \\[\\]=0-9])", options: [.regularExpression, .caseInsensitive]) != nil
        }
        let usable = ids.filter { !has($0, "nano|lite|luna|thinking|image|audio|tts|max|xhigh|embedding|live") }
        for kind in kinds {
            let hits = usable.filter { has($0, kind) }
            // `max` keeps the last of equals, so reversed: the company's own order breaks a tie.
            if let best = hits.reversed().max(by: { version($0).lexicographicallyPrecedes(version($1)) }) { return best }
        }
        return nil
    }

    /// "claude-sonnet-5-5-20261001" is [5, 5]; dates don't count.
    static func version(_ id: String) -> [Int] {
        let plain = id.replacingOccurrences(of: "20\\d\\d-?\\d\\d-?\\d\\d", with: "", options: .regularExpression)
        guard let hit = plain.range(of: "\\d+([.-]\\d{1,2}(?!\\d))*", options: .regularExpression) else { return [] }
        return plain[hit].split { $0 == "." || $0 == "-" }.compactMap { Int($0) }
    }

    static func usage(_ agent: String) -> PlanUsage? {
        store.data(forKey: "cloudUsage." + agent).flatMap { try? JSONDecoder().decode(PlanUsage.self, from: $0) }
    }

    static func save(_ usage: PlanUsage?, for agent: String) {
        store.set(usage.flatMap { try? JSONEncoder().encode($0) }, forKey: "cloudUsage." + agent)
    }

    /// Another account may follow: what belonged to this one goes. The user's choice of model stays.
    static func forget(_ agent: String) {
        for key in ["cloudModels.", "cloudRefused.", "cloudUsage."] { store.removeObject(forKey: key + agent) }
    }

    /// Does the app's complaint say that it won't use this model?
    static func isRefusal(_ words: String) -> Bool {
        let pattern = "model_not_found|cannot use this model|(unknown|invalid|unsupported) model|"
            + "model.{0,80}(not (found|supported|available|exist)|does not exist|unknown|invalid|do(es)? not have access)"
        return words.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// What Settings shows. Asking happens in the background and never holds up a connection.
@MainActor @Observable final class CloudInfo {
    static let shared = CloudInfo()

    private(set) var models: [String: [CloudModel]] = [:]
    private(set) var usage: [String: PlanUsage] = [:]
    /// The model each app will be asked for (nil leaves it to the app), and whether the user chose it.
    private(set) var current: [String: String] = [:]
    private(set) var chosen: Set<String> = []
    private(set) var asking: Set<String> = []
    @ObservationIgnored private var asked: [String: Date] = [:]

    func look(_ agent: String) {
        models[agent] = CloudChoice.list(agent)
        usage[agent] = CloudChoice.usage(agent)
        current[agent] = CloudChoice.effective(agent)
        if CloudChoice.picked(agent) == nil { chosen.remove(agent) } else { chosen.insert(agent) }
    }

    /// Nil goes back to Bubble's own pick.
    func pick(_ model: String?, for agent: String) {
        CloudChoice.pick(model, for: agent)
        look(agent)
    }

    /// Only for an app that is signed in: an app that isn't might open a browser by itself.
    func refresh(_ agent: CloudAgent, force: Bool = false) {
        look(agent.id)
        guard !asking.contains(agent.id), force || Date().timeIntervalSince(asked[agent.id] ?? .distantPast) > 60,
              let path = agent.path else { return }
        asked[agent.id] = Date()
        asking.insert(agent.id)
        Task {
            let answer = await CloudProbe.ask(agent, path: path)
            CloudChoice.save(answer.models, for: agent.id)
            // Nil means it couldn't be asked: the old numbers stay, and say how old they are.
            if let usage = answer.usage { CloudChoice.save(usage, for: agent.id) }
            asking.remove(agent.id)
            look(agent.id)
        }
    }

    func forget(_ agent: String) {
        CloudChoice.forget(agent)
        asked[agent] = nil
        look(agent)
    }
}

// MARK: - Asking the apps

enum CloudProbe {
    struct Answer: Sendable { var models: [CloudModel] = []; var usage: PlanUsage? }
    private typealias JSON = [String: Any]

    static func ask(_ agent: CloudAgent, path: String, limit: TimeInterval = 20) async -> Answer {
        let none = PlanUsage(lines: [])
        var environment = CloudAgent.environment(for: path)
        switch agent.id {
        case "claude": return await claude(path, limit)
        case "codex": return await codex(path, environment, limit)
        case "gemini":
            environment["GOOGLE_GENAI_USE_GCA"] = "true"
            return Answer(models: await gemini(path, environment, limit), usage: none)
        case "cursor":
            var models = cursor(await text(path, ["models"], environment, limit))
            if models.isEmpty { models = cursor(await text(path, ["--list-models"], environment, limit)) }
            return Answer(models: models, usage: none)
        case "augment": return Answer(models: auggie(await text(path, ["model", "list", "--json"], environment, limit)), usage: none)
        case "copilot": return Answer(models: copilot(await text(path, ["--help"], environment, limit)), usage: none)
        default: return Answer(usage: none)
        }
    }

    // MARK: Claude

    private static func claude(_ path: String, _ limit: TimeInterval) async -> Answer {
        var environment = ClaudeCLI.environment(for: path)
        // It would keep the usage from being fetched.
        environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = nil
        func control(_ id: String, _ subtype: String) -> JSON {
            ["type": "control_request", "request_id": id, "request": ["subtype": subtype]]
        }
        var answer = Answer(), left = 2
        await talk(path, ClaudeCLI.baseArguments, environment, limit, [control("list", "initialize"), control("usage", "get_usage")]) { message, _ in
            guard message["type"] as? String == "control_response", let outer = message["response"] as? JSON else { return false }
            let body = outer["response"] as? JSON ?? [:]
            switch outer["request_id"] as? String {
            case "list": answer.models = claudeModels(body["models"])
            case "usage":
                // An older version doesn't know the question.
                answer.usage = outer["subtype"] as? String == "success" ? claudeUsage(body) : PlanUsage(lines: [])
            default: return false
            }
            left -= 1
            return left == 0
        }
        return answer
    }

    /// The list in Claude Code's answer to `initialize`, in its own order.
    static func claudeModels(_ any: Any?) -> [CloudModel] {
        (any as? [[String: Any]] ?? []).compactMap { row in
            // "default" is one of the others under another name.
            guard let value = row["value"] as? String, value != "default" else { return nil }
            let about = (row["description"] as? String ?? "").components(separatedBy: " \u{00B7} ")
            let name = about.count > 1 && about[0].count < 30 ? about[0] : row["displayName"] as? String ?? value
            return CloudModel(id: row["resolvedModel"] as? String ?? value, name: name)
        }
    }

    static func claudeUsage(_ body: [String: Any]) -> PlanUsage? {
        guard body["rate_limits_available"] as? Bool != false else { return PlanUsage(lines: []) }
        guard let limits = body["rate_limits"] as? JSON else { return nil }
        func line(_ label: String, _ any: Any?) -> PlanUsage.Line? {
            guard let window = any as? JSON, let used = window["utilization"] as? NSNumber else { return nil }
            return .init(label: label, percent: used.doubleValue, resets: date(window["resets_at"]))
        }
        var lines = [line("5 hours", limits["five_hour"]), line("Week", limits["seven_day"])].compactMap { $0 }
        for scoped in limits["model_scoped"] as? [JSON] ?? [] {
            if let name = scoped["display_name"] as? String, let one = line("Week, \(name)", scoped) { lines.append(one) }
        }
        return lines.isEmpty ? nil : PlanUsage(lines: lines)
    }

    private static func date(_ any: Any?) -> Date? {
        if let seconds = any as? NSNumber { return Date(timeIntervalSince1970: seconds.doubleValue) }
        guard let text = any as? String else { return nil }
        // Fractions of a second are dropped: the plain reader doesn't take them.
        return ISO8601DateFormatter().date(from: text.replacingOccurrences(of: "\\.\\d+", with: "", options: .regularExpression))
    }

    // MARK: Codex

    private static func codex(_ path: String, _ environment: [String: String], _ limit: TimeInterval) async -> Answer {
        var answer = Answer(), waiting: Set<Int> = [2, 3], pages = 0
        let hello: JSON = ["id": 1, "method": "initialize", "params": ["clientInfo": ["name": "bubble", "title": "Bubble", "version": "1"]]]
        await talk(path, ["app-server"], environment, limit, [hello]) { message, send in
            guard let id = (message["id"] as? NSNumber)?.intValue, message["method"] == nil else { return false }
            let result = message["result"] as? JSON
            switch id {
            case 1:
                send(["method": "initialized"])
                send(["id": 2, "method": "model/list", "params": JSON()])
                send(["id": 3, "method": "account/rateLimits/read"])
            case 2:
                answer.models += codexModels(result?["data"])
                pages += 1
                if let next = result?["nextCursor"] as? String, pages < 10 {
                    send(["id": 2, "method": "model/list", "params": ["cursor": next]])
                } else { waiting.remove(2) }
            case 3:
                // An error here is an app without plan limits, such as one signed in with an API key.
                answer.usage = result.flatMap(codexUsage) ?? PlanUsage(lines: [])
                waiting.remove(3)
            default: break
            }
            return waiting.isEmpty
        }
        return answer
    }

    static func codexModels(_ any: Any?) -> [CloudModel] {
        (any as? [[String: Any]] ?? []).compactMap { row in
            guard row["hidden"] as? Bool != true, let id = row["model"] as? String ?? row["id"] as? String else { return nil }
            return CloudModel(id: id, name: row["displayName"] as? String ?? id)
        }
    }

    static func codexUsage(_ result: [String: Any]) -> PlanUsage? {
        guard let limits = result["rateLimits"] as? JSON else { return nil }
        let lines: [PlanUsage.Line] = ["primary", "secondary"].compactMap { key in
            guard let window = limits[key] as? JSON, let used = window["usedPercent"] as? NSNumber else { return nil }
            let minutes = (window["windowDurationMins"] as? NSNumber)?.intValue ?? 0
            let label = minutes == 10_080 ? "Week" : minutes >= 2_880 ? "\(minutes / 1_440) days"
                : minutes >= 60 ? "\(minutes / 60) hours" : key == "primary" ? "Short term" : "Long term"
            return .init(label: label, percent: used.doubleValue, resets: date(window["resetsAt"]))
        }
        return lines.isEmpty ? nil : PlanUsage(lines: lines)
    }

    // MARK: The others

    /// Gemini has no command for its list; an editor gets it when it opens a session (ACP).
    private static func gemini(_ path: String, _ environment: [String: String], _ limit: TimeInterval) async -> [CloudModel] {
        let folder = NSTemporaryDirectory() + "bubble-list-" + UUID().uuidString.prefix(8)
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let hello: JSON = ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                           "params": ["protocolVersion": 1, "clientCapabilities": JSON()]]
        var models: [CloudModel] = []
        // Older versions know only the longer name of the switch.
        for flag in ["--acp", "--experimental-acp"] where models.isEmpty {
            await talk(path, [flag], environment, limit, [hello]) { message, send in
                guard let id = (message["id"] as? NSNumber)?.intValue, message["method"] == nil else { return false }
                guard id == 1 else {
                    models = acpModels(message["result"] as? JSON)
                    return true
                }
                send(["jsonrpc": "2.0", "id": 2, "method": "session/new", "params": ["cwd": folder, "mcpServers": [Any]()] as JSON])
                return false
            }
        }
        return models
    }

    static func acpModels(_ result: [String: Any]?) -> [CloudModel] {
        ((result?["models"] as? JSON)?["availableModels"] as? [JSON] ?? []).compactMap { row in
            (row["modelId"] as? String).map { CloudModel(id: $0, name: row["name"] as? String ?? $0) }
        }
    }

    /// Lines of "id - Name".
    static func cursor(_ output: String) -> [CloudModel] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.trimmingCharacters(in: .whitespaces).components(separatedBy: " - ")
            guard parts.count >= 2, parts[0] != "auto", CloudChoice.sound(parts[0]) else { return nil }
            let name = parts.dropFirst().joined(separator: " - ")
                .replacingOccurrences(of: "\\s*\\((current|default)[^)]*\\)\\s*$", with: "", options: [.regularExpression, .caseInsensitive])
            return CloudModel(id: parts[0], name: name)
        }
    }

    static func auggie(_ output: String) -> [CloudModel] {
        guard let start = output.firstIndex(where: { $0 == "{" || $0 == "[" }),
              let any = try? JSONSerialization.jsonObject(with: Data(output[start...].utf8)) else { return [] }
        let rows = any as? [JSON] ?? (any as? JSON)?["models"] as? [JSON] ?? (any as? JSON)?["data"] as? [JSON] ?? []
        return rows.compactMap { row in
            guard let id = row["id"] as? String ?? row["shortName"] as? String ?? row["name"] as? String else { return nil }
            return CloudModel(id: id, name: row["displayName"] as? String ?? row["name"] as? String ?? id)
        }
    }

    /// `copilot --help` names every model it takes after --model: (choices: "…", "…").
    static func copilot(_ output: String) -> [CloudModel] {
        guard let start = output.range(of: "--model"),
              let open = output.range(of: "(choices:", range: start.upperBound..<output.endIndex),
              output.distance(from: start.upperBound, to: open.lowerBound) < 600,
              let close = output.range(of: ")", range: open.upperBound..<output.endIndex) else { return [] }
        let quoted = output[open.upperBound..<close.lowerBound].split(separator: "\"", omittingEmptySubsequences: false)
        return quoted.enumerated().compactMap { index, part in
            index % 2 == 1 ? CloudModel(id: String(part), name: String(part)) : nil
        }
    }

    // MARK: Running

    /// Starts it, says `first`, and hands each line of JSON it says to `heard` until that returns true or time is up.
    private static func talk(_ path: String, _ arguments: [String], _ environment: [String: String], _ limit: TimeInterval,
                             _ first: [[String: Any]],
                             _ heard: @escaping ([String: Any], @escaping ([String: Any]) -> Void) -> Bool) async {
        let link = Link(), queue = DispatchQueue(label: "bubble.probe")
        func send(_ message: [String: Any]) {
            guard var data = try? JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes) else { return }
            data.append(10)
            link.write(data)
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var over = false
            // Always on `queue`.
            func finish() {
                guard !over else { return }
                over = true
                link.stop()
                done.resume()
            }
            link.onLine = { line in
                queue.async {
                    if !over, let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], heard(message, send) { finish() }
                }
            }
            link.onExit = { queue.async { finish() } }
            queue.async {
                do { try link.start(path: path, arguments: arguments, environment: environment) } catch { return finish() }
                first.forEach(send)
                queue.asyncAfter(deadline: .now() + limit) { finish() }
            }
        }
        link.onLine = { _ in }
        link.onExit = {}
    }

    /// What a command prints. Into a file, so that no amount of it can block.
    private static func text(_ path: String, _ arguments: [String], _ environment: [String: String], _ limit: TimeInterval) async -> String {
        let file = URL(fileURLWithPath: NSTemporaryDirectory() + "bubble-list-" + UUID().uuidString.prefix(8))
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]),
              let out = try? FileHandle(forWritingTo: file) else { return "" }
        defer { try? FileManager.default.removeItem(at: file) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = out
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in done.resume() }
            do { try process.run() } catch {
                process.terminationHandler = nil
                return done.resume()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        try? out.close()
        let data = (try? Data(contentsOf: file)) ?? Data()
        return String(decoding: data.prefix(1 << 20), as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
    }
}
