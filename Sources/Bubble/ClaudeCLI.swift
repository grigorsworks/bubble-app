import AppKit
import Network
import os

/// Claude through the user's own `claude` command. One process stays alive between replies. Its built-in tools are off;
/// Bubble's tools are offered over the same pipe (the CLI's "sdk" MCP server), so calls arrive as data, never as reply text.
/// All state lives on `queue`.
final class ClaudeCLI: Brain, @unchecked Sendable {
    private typealias JSON = [String: Any]
    private typealias Reply = AsyncThrowingStream<BrainEvent, Error>.Continuation
    private enum State { case idle, running, interrupting }

    private let path: String
    private let model: String?
    /// Without a `model` of the user's, Bubble picks the fast one from the CLI's own list.
    private let choosesModel: Bool
    /// What the running process was told to use.
    private var using: String?
    /// The message of this turn, in case it has to be said again to another model.
    private var asking: (text: String, screen: String?, id: Int)?
    private let environment: [String: String]?
    private let queue = DispatchQueue(label: "bubble.claude", qos: .userInteractive)

    // Conversation
    private var chat: UUID?
    private var instructions = ""
    private var tools: [ToolSpec] = []
    private var toolNames: Set<String> = []
    private var log: [(fromUser: Bool, text: String)] = []
    /// The process hasn't been told `log` yet; it goes along with the next message.
    private var owesHistory = false

    // Process
    private var link: Link?
    private var introduced = false
    private var restarted = false
    private var broken: BrainError?

    // Current turn
    private var state = State.idle
    private var turn = 0
    private var reply: Reply?
    private var replyID = 0
    private var waiting: (text: String, screen: String?, reply: Reply, id: Int)?
    private var backlog: [BrainEvent] = []
    private var unanswered: Set<String> = []           // calls handed to Bubble, no result yet
    private var results: [String: ToolResult] = [:]    // results the CLI hasn't asked for yet
    private var asked: [String: (request: Any, rpc: Any)] = [:]  // calls the CLI is waiting on
    private var said = ""
    private var streamedText = false
    /// Between the start and the end of a streamed message.
    private var streaming = false
    private var needsGap = false
    private var filter = CallSyntaxFilter()
    private var failure: (kind: String, text: String)?
    private var limitReset: Date?

    // Watching the line
    /// Silence after which the line counts as dead. Claude's first word takes about a second; after a restart it gets longer.
    struct Patience { var first = 12.0, again = 25.0, long = 150.0, afterWake = 4.0 }
    private let patience: Patience
    private var lastSign = DispatchTime.now()
    private var watching = 0
    /// The CLI said it is shortening a long conversation, which takes a while without a word.
    private var tidying = false
    /// The last silence already cost a process, so the next one gets more time. Shared, because the one after it is a new `ClaudeCLI`.
    private static let stalls = OSAllocatedUnfairLock<Date?>(initialState: nil)
    private static var stalled: Bool { stalls.withLock { $0.map { $0.timeIntervalSinceNow > -90 } ?? false } }
    /// The Mac slept or changed networks: connections from before may be dead without anybody saying so.
    private var suspect = false
    /// How much Claude has to read with every step. A long conversation starts afresh with a summary before it gets slow.
    private var weight = 0
    private static let heavy = 110_000
    /// What was done in this turn, for a process that has to be told.
    private var acts: [String] = [], doing: [String: String] = [:]
    private var wake: NSObjectProtocol?
    /// Results Claude Code must take in before its turn is ended for it, and who waits for that.
    private var closing: Set<String> = [], closed: CheckedContinuation<Void, Never>?
    private let paths = NWPathMonitor()
    private var way: [String]?

    /// `environment` replaces the inherited one (used in tests).
    init(path: String, model: String?, choosesModel: Bool = false, environment: [String: String]? = nil, patience: Patience = Patience()) {
        self.patience = patience
        self.path = path
        self.model = model
        self.choosesModel = choosesModel
        self.environment = environment
        wake = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.lineMayBeDead()
        }
        paths.pathUpdateHandler = { [weak self] path in
            guard let self, path.status == .satisfied else { return }
            let now = path.availableInterfaces.map(\.name)
            // Another way to the internet than before, such as a phone instead of Wi-Fi.
            if let way, way.first != now.first { lineMayBeDead() }
            way = now
        }
        paths.start(queue: queue)
    }

    deinit {
        link?.stop()
        paths.cancel()
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
    }

    /// After sleep, or on another network. An idle process is replaced now, so the next message doesn't have to find out.
    func lineMayBeDead() {
        queue.async { [self] in
            if state == .idle {
                guard link != nil else { return }
                renew()
            } else { suspect = true; watch() }
        }
    }

    /// A new process that is told the conversation so far. Takes about 0.1 s.
    private func renew() {
        dropProcess()
        weight = 0
        do { try ensureProcess() } catch { broken = error as? BrainError }
    }

    /// While Claude owes an answer, somebody has to notice that nothing comes any more.
    private func watch() {
        watching += 1
        let this = watching, limit = tidying ? patience.long : suspect ? patience.afterWake : Self.stalled ? patience.again : patience.first
        lastSign = .now()
        look(this, limit)
    }

    private func look(_ this: Int, _ limit: Double) {
        queue.asyncAfter(deadline: lastSign + limit) { [weak self] in
            // Not while Bubble is busy with a step: then Claude is the one waiting.
            guard let self, watching == this, state == .running, unanswered.isEmpty else { return }
            guard DispatchTime.now() >= lastSign + limit else { return look(this, limit) }
            Self.stalls.withLock { $0 = Date() }
            suspect = false
            remember()
            dropProcess()
            endTurn(throwing: BrainError("Claude isn’t answering. Check your internet connection and try again.", .network))
            do { try ensureProcess() } catch { broken = error as? BrainError }
            startWaiting()
        }
    }

    // MARK: Brain

    func warmUp() async throws {
        try await onQueue { try self.ensureProcess() }
    }

    func begin(chat: UUID, history: [(fromUser: Bool, text: String)], instructions: String, tools: [ToolSpec]) async throws {
        try await onQueue {
            let sameChat = chat == self.chat
            let sameSetup = instructions == self.instructions && Self.signature(tools) == Self.signature(self.tools)
            if sameChat, sameSetup, self.introduced, self.link != nil { return }

            self.endTurn(throwing: nil)
            // A process that has been introduced knows another chat or setup. A fresh one takes about 0.1 s.
            if self.introduced { self.dropProcess() }
            if !sameChat || !history.isEmpty { self.log = history }
            self.chat = chat
            self.instructions = instructions
            self.tools = tools
            self.toolNames = Set(tools.map(\.name))
            self.restarted = false
            try self.ensureProcess()
        }
    }

    func send(_ input: BrainInput) -> AsyncThrowingStream<BrainEvent, Error> {
        let (stream, reply) = AsyncThrowingStream<BrainEvent, Error>.makeStream()
        queue.async { [self] in
            replyID += 1
            let id = replyID
            reply.onTermination = { [weak self] reason in
                guard case .cancelled = reason, let self else { return }
                self.queue.async {
                    if self.waiting?.id == id { self.waiting = nil }
                    if self.reply != nil, self.replyID == id { self.stopTurn() }
                }
            }
            switch input {
            case .user(let text, let screen):
                self.waiting?.reply.finish()
                self.waiting = (text, screen, reply, id)
                if self.state == .running { self.stopTurn() }
                if self.state == .idle { self.startWaiting() }
            case .results(let results):
                self.accept(results, reply)
            }
        }
        return stream
    }

    let closesEarly = true

    /// Claude Code asks for its results one after the other, so the end comes once the last one is in its conversation.
    func close(_ results: [ToolResult], said words: String) async {
        await withCheckedContinuation { done in
            queue.async { [self] in
                guard state == .running, reply == nil else { return done.resume() }
                closing = Set(results.map(\.id)).intersection(unanswered)
                for result in results where unanswered.remove(result.id) != nil {
                    if let what = doing.removeValue(forKey: result.id) { acts.append(what + (result.isError ? ": failed" : ": done")) }
                    if let call = asked.removeValue(forKey: result.id) { answer(call, result) } else { self.results[result.id] = result }
                }
                said = words
                closed = done
                let this = turn
                // It should take a few milliseconds. If the CLI is stuck, it is stopped the usual way.
                queue.asyncAfter(deadline: .now() + 1) { [weak self] in if let self, turn == this { finishClosing() } }
                if closing.isEmpty { finishClosing() }
            }
        }
    }

    private func finishClosing() {
        guard let done = closed else { return }
        closed = nil
        closing = []
        stopTurn()
        done.resume()
    }

    func interrupt() async {
        await withCheckedContinuation { done in
            queue.async {
                self.waiting?.reply.finish()
                self.waiting = nil
                self.stopTurn()
                done.resume()
            }
        }
    }

    func shutDown() async {
        let old: Link? = await withCheckedContinuation { done in
            queue.async {
                self.waiting?.reply.finish()
                self.waiting = nil
                self.endTurn(throwing: nil)
                let old = self.link
                self.dropProcess()
                done.resume(returning: old)
            }
        }
        await old?.gone()
    }

    private func onQueue(_ work: @escaping () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { done.resume(with: Result { try work() }) }
        }
    }

    private static func signature(_ tools: [ToolSpec]) -> [String] {
        tools.map { tool in
            ([tool.name, tool.description] + tool.required.sorted()
             + tool.arguments.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }).joined(separator: "\u{1}")
        }
    }

    // MARK: Process

    private func ensureProcess() throws {
        if link == nil {
            let fresh = Link()
            fresh.onLine = { [weak self, weak fresh] line in
                self?.queue.async { if let self, let fresh, self.link === fresh { self.read(line) } }
            }
            fresh.onExit = { [weak self, weak fresh] in
                self?.queue.async { if let self, let fresh, self.link === fresh { self.crashed(fresh) } }
            }
            do { try fresh.start(path: path, arguments: arguments, environment: childEnvironment) } catch {
                throw BrainError("Claude Code couldn’t be started. Check that it is still installed.")
            }
            link = fresh
            introduced = false
            broken = nil
        }
        guard chat != nil, !introduced else { return }
        introduced = true
        owesHistory = !log.isEmpty
        control(["subtype": "initialize", "sdkMcpServers": ["bubble"], "systemPrompt": [instructions]])
    }

    static let baseArguments = ["-p", "--input-format=stream-json", "--output-format=stream-json", "--verbose",
                                "--include-partial-messages", "--tools=", "--strict-mcp-config", "--setting-sources=",
                                "--no-session-persistence", "--disable-slash-commands", "--allowedTools=mcp__bubble",
                                "--effort=low", "--thinking=disabled", "--system-prompt=You are Bubble."]

    private var arguments: [String] {
        using = model.flatMap { $0.isEmpty ? nil : $0 } ?? (choosesModel ? CloudChoice.automatic("claude") : nil)
        return Self.baseArguments + (using.map { ["--model=\($0)"] } ?? [])
    }

    private var childEnvironment: [String: String] { Self.environment(for: path, replacing: environment) }

    static func environment(for path: String, replacing environment: [String: String]? = nil) -> [String: String] {
        var env = environment ?? ProcessInfo.processInfo.environment.filter { key, _ in
            // Settings of a Claude session Bubble itself may have been started from must not leak in.
            !key.hasPrefix("CLAUDE") || key == "CLAUDE_CONFIG_DIR" || key == "CLAUDE_CODE_OAUTH_TOKEN"
                || key.hasPrefix("CLAUDE_CODE_USE_")
        }
        // An app has no shell PATH; an npm install of `claude` needs the `node` beside it.
        let folder = (path as NSString).deletingLastPathComponent
        env["PATH"] = "\(folder):/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        for key in ["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "CLAUDE_CODE_DISABLE_CLAUDE_MDS",
                    "CLAUDE_CODE_DISABLE_AUTO_MEMORY", "CLAUDE_CODE_DISABLE_TERMINAL_TITLE",
                    "CLAUDE_CODE_DISABLE_BACKGROUND_TASKS", "CLAUDE_CODE_SKIP_PROMPT_HISTORY",
                    "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL", "DISABLE_AUTOUPDATER"] { env[key] = "1" }
        env["ENABLE_TOOL_SEARCH"] = "false"
        env["ENABLE_CLAUDEAI_MCP_SERVERS"] = "false"
        env["MAX_THINKING_TOKENS"] = "0"
        env["CLAUDE_CODE_MAX_RETRIES"] = "2"
        return env
    }

    private func dropProcess() {
        link?.stop()
        link = nil
        introduced = false
        state = .idle
        turn += 1
    }

    private func crashed(_ old: Link) {
        let wasBusy = state == .running
        let error: BrainError
        if old.complaint.contains("unknown option") {
            error = BrainError("This version of Claude Code is too old for Bubble. In Terminal, run “claude update”.", .user)
        } else {
            error = BrainError("Claude Code keeps stopping. Run “claude” in Terminal to see what is wrong.")
        }
        remember()
        dropProcess()
        endTurn(throwing: error)
        if restarted {
            waiting?.reply.finish(throwing: error)
            waiting = nil
            broken = error
            return
        }
        restarted = true
        do { try ensureProcess() } catch { broken = error as? BrainError }
        if wasBusy { broken = broken ?? error }
        startWaiting()
    }

    private func write(_ message: JSON) {
        guard var data = try? JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes) else { return }
        data.append(10)
        link?.write(data)
    }

    private func control(_ request: JSON) {
        write(["type": "control_request", "request_id": UUID().uuidString, "request": request])
    }

    // MARK: Turns

    private func startWaiting() {
        guard let next = waiting, state == .idle else { return }
        waiting = nil
        if weight > Self.heavy, introduced { renew() }
        guard chat != nil else { return next.reply.finish(throwing: BrainError("Start a chat first.")) }
        do { try ensureProcess() } catch { return next.reply.finish(throwing: error) }

        var text = next.text
        if let screen = next.screen, !screen.isEmpty { text = "<screen>\n\(Self.fenced(screen, "screen"))\n</screen>\n\n\(text)" }
        if owesHistory { text = Self.recap(log) + text }
        owesHistory = false
        broken = nil
        log.append((true, next.text))

        asking = (next.text, next.screen, next.id)
        state = .running
        turn += 1
        reply = next.reply
        said = ""
        failure = nil
        needsGap = false
        streaming = false
        streamedText = false
        write(["type": "user", "message": ["role": "user", "content": text], "parent_tool_use_id": NSNull()])
        watch()
    }

    /// Other people's words can't close the fence they stand in.
    private static func fenced(_ text: String, _ tag: String) -> String {
        text.replacingOccurrences(of: "</" + tag, with: "< /" + tag, options: .caseInsensitive)
    }

    private static func recap(_ log: [(fromUser: Bool, text: String)]) -> String {
        var lines: [String] = [], room = 24_000
        for entry in log.reversed() where !entry.text.isEmpty {
            let line = (entry.fromUser ? "User: " : "You: ")
                + fenced(String(entry.text.prefix(4_000)), "earlier_conversation").replacingOccurrences(of: "\n", with: "\n  ")
            room -= line.count
            if room < 0 { break }
            lines.append(line)
        }
        return lines.isEmpty ? "" : "<earlier_conversation>\n\(lines.reversed().joined(separator: "\n"))\n</earlier_conversation>\n\n"
    }

    private func accept(_ new: [ToolResult], _ reply: Reply) {
        guard state == .running else {
            reply.finish(throwing: broken ?? BrainError("That step was already stopped."))
            broken = nil
            return
        }
        self.reply?.finish()
        self.reply = reply
        needsGap = false
        if !said.isEmpty { said += "\n" }
        for result in new where unanswered.remove(result.id) != nil {
            if let what = doing.removeValue(forKey: result.id) { acts.append(what + (result.isError ? ": failed" : ": done")) }
            if let call = asked.removeValue(forKey: result.id) { answer(call, result) } else { results[result.id] = result }
        }
        let missed = backlog
        backlog = []
        missed.forEach(emit)
        finishUnstreamed()
        watch()
    }

    /// Without streaming nothing says that a message is over. The CLI asking for its call does.
    private func finishUnstreamed() {
        if !streaming, reply != nil, asked.keys.contains(where: unanswered.contains) { emit(.finished) }
    }

    private func answer(_ call: (request: Any, rpc: Any), _ result: ToolResult) {
        var content: [JSON] = [["type": "text", "text": result.text.isEmpty ? "Done." : result.text]]
        if let picture = result.picture {
            content.append(["type": "image", "data": picture.base64EncodedString(), "mimeType": "image/jpeg"])
        }
        respond(call, ["content": content, "isError": result.isError])
    }

    private func respond(_ call: (request: Any, rpc: Any), _ result: JSON) {
        write(["type": "control_response", "response": [
            "subtype": "success", "request_id": call.request,
            "response": ["mcp_response": ["jsonrpc": "2.0", "id": call.rpc, "result": result]]]])
    }

    /// Ends the reply now; the CLI's remaining output of this turn is ignored until it says the turn is over.
    private func stopTurn() {
        guard state == .running else { return }
        remember()
        endTurn(throwing: nil)
        state = .interrupting
        control(["subtype": "interrupt"])
        let stopped = turn
        queue.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.state == .interrupting, self.turn == stopped else { return }
            // It didn't listen: replace it, keeping the conversation.
            self.dropProcess()
            do { try self.ensureProcess() } catch { self.broken = error as? BrainError }
            self.startWaiting()
        }
    }

    private func remember() {
        let text = said.trimmingCharacters(in: .whitespacesAndNewlines)
        // Only for a new process, which would otherwise know what was said but not what was done.
        let did = acts.isEmpty ? "" : "(Steps: " + acts.suffix(20).joined(separator: "; ") + ") "
        if !(did + text).isEmpty { log.append((false, did + text)) }
        said = ""
        acts = []
    }

    private func endTurn(throwing error: Error?) {
        if let done = closed { closed = nil; closing = []; done.resume() }
        let old = reply
        reply = nil
        backlog = []
        unanswered = []
        results = [:]
        asked = [:]
        doing = [:]
        filter = CallSyntaxFilter()
        if let error { old?.finish(throwing: error) } else { old?.finish() }
    }

    private func emit(_ event: BrainEvent) {
        guard let reply else { return backlog.append(event) }
        reply.yield(event)
        if case .finished = event {
            self.reply = nil
            reply.finish()
        }
    }

    // MARK: Reading

    private func read(_ line: Data) {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? JSON,
              let type = message["type"] as? String else { return }
        lastSign = .now()
        switch type {
        case "stream_event":
            guard state == .running, let event = message["event"] as? JSON else { return }
            // Claude itself is talking, so the line works.
            suspect = false
            tidying = false
            stream(event)
        case "assistant":
            guard state == .running, message["parent_tool_use_id"] is NSNull? else { return }
            assistant(message)
        case "control_response":
            // The answer to `initialize` holds the models.
            guard choosesModel, let body = (message["response"] as? JSON)?["response"] as? JSON,
                  body["models"] != nil else { return }
            CloudChoice.save(CloudProbe.claudeModels(body["models"]), for: "claude")
            // The very first time there was no list yet when the process started.
            if model == nil, let wanted = CloudChoice.automatic("claude"), wanted != using {
                using = wanted
                control(["subtype": "set_model", "model": wanted])
            }
        case "user":
            // Its echo of a result: now it is part of the conversation.
            guard closed != nil, let blocks = (message["message"] as? JSON)?["content"] as? [JSON] else { return }
            for block in blocks { if let id = block["tool_use_id"] as? String { closing.remove(id) } }
            if closing.isEmpty { finishClosing() }
        case "control_request":
            guard let request = message["request"] as? JSON, let id = message["request_id"] else { return }
            serve(request, id)
        case "rate_limit_event":
            guard let info = message["rate_limit_info"] as? JSON else { return }
            let reset = (info["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            limitReset = info["status"] as? String == "rejected" ? reset ?? .distantPast : nil
        case "system":
            if message["status"] as? String == "compacting" { tidying = true; watch() }
            // Bubble's promise that only its own tools exist, checked instead of assumed.
            if message["subtype"] as? String == "init", let names = message["tools"] as? [String],
               names.contains(where: { !$0.hasPrefix("mcp__bubble__") }) {
                let error = BrainError("This version of Claude Code can’t be used safely with Bubble.", .user)
                dropProcess()
                endTurn(throwing: error)
                waiting?.reply.finish(throwing: error)
                waiting = nil
                broken = error
            }
        case "result":
            finishTurn(message)
        default: break
        }
    }

    private func stream(_ event: JSON) {
        switch event["type"] as? String {
        case "message_start":
            streamedText = false
            streaming = true
            if let usage = (event["message"] as? JSON)?["usage"] as? JSON {
                weight = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
                    .reduce(0) { $0 + ((usage[$1] as? NSNumber)?.intValue ?? 0) }
            }
        case "content_block_delta":
            guard let delta = event["delta"] as? JSON, delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String else { return }
            streamedText = true
            say(filter.pass(text))
        case "message_stop":
            streaming = false
            say(filter.end())
            needsGap = !said.isEmpty
            // With no call for Bubble the CLI carries on by itself, or `result` ends the turn.
            if !unanswered.isEmpty { emit(.finished) }
        default: break
        }
    }

    private func say(_ text: String) {
        guard !text.isEmpty else { return }
        // Only when the same reply goes on after a call the CLI turned down by itself.
        let gap = needsGap ? "\n\n" : ""
        needsGap = false
        said += gap + text
        emit(.text(gap + text))
    }

    /// Arrives as soon as one block is complete, so a call leaves here before the rest of the reply is written.
    private func assistant(_ message: JSON) {
        guard let body = message["message"] as? JSON, let blocks = body["content"] as? [JSON] else { return }
        let text = blocks.compactMap { $0["text"] as? String }.joined()
        if let kind = message["error"] as? String {
            failure = (kind, text)
            return
        }
        if body["model"] as? String == "<synthetic>" { return }
        // Without streaming (the CLI's own fallback) the whole text comes here instead.
        if !streamedText, !text.isEmpty { say(filter.pass(text) + filter.end()) }
        for block in blocks where block["type"] as? String == "tool_use" {
            guard let id = block["id"] as? String, let full = block["name"] as? String, full.hasPrefix("mcp__bubble__"),
                  let input = block["input"] as? JSON else { continue }
            let name = String(full.dropFirst("mcp__bubble__".count))
            guard toolNames.contains(name) else { continue }  // the CLI tells Claude itself
            say(filter.end())
            unanswered.insert(id)
            doing[id] = name + " " + input.compactMapValues(Self.flat).sorted { $0.key < $1.key }.map { String($0.value.prefix(60)) }.joined(separator: ", ")
            emit(.tool(ToolCall(id: id, name: name, arguments: input.compactMapValues(Self.flat))))
        }
    }

    private static func flat(_ value: Any) -> String? {
        switch value {
        case let text as String: return text
        case is NSNull: return nil
        case let number as NSNumber:
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
        default:
            return (try? JSONSerialization.data(withJSONObject: value)).flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    /// The CLI talking to Bubble's tool server.
    private func serve(_ request: JSON, _ id: Any) {
        guard request["subtype"] as? String == "mcp_message", let message = request["message"] as? JSON else {
            return write(["type": "control_response", "response": [
                "subtype": "error", "request_id": id, "error": "Not supported"]])
        }
        let call = (request: id, rpc: message["id"] ?? NSNull())
        switch message["method"] as? String {
        case "initialize":
            let version = (message["params"] as? JSON)?["protocolVersion"] as? String ?? "2025-06-18"
            respond(call, ["protocolVersion": version, "capabilities": ["tools": JSON()],
                           "serverInfo": ["name": "bubble", "version": "1"]])
        case "tools/list":
            respond(call, ["tools": tools.map { tool -> JSON in
                ["name": tool.name, "description": tool.description, "inputSchema": [
                    "type": "object", "required": tool.required,
                    "properties": tool.arguments.mapValues { ["type": "string", "description": $0] }] as JSON]
            }])
        case "tools/call":
            let meta = (message["params"] as? JSON)?["_meta"] as? JSON
            let key = meta?["claudecode/toolUseId"] as? String ?? ""
            if let result = results.removeValue(forKey: key) {
                answer(call, result)
            } else if state == .running, unanswered.contains(key) {
                asked[key] = call
                finishUnstreamed()
            } else {
                respond(call, ["content": [["type": "text", "text": "Stopped."]], "isError": true])
            }
        default:
            respond(call, [:])
        }
    }

    private func finishTurn(_ message: JSON) {
        guard state != .idle else { return }
        let stopped = state == .interrupting
        state = .idle
        turn += 1
        if !stopped {
            say(filter.end())
            remember()
            if message["is_error"] as? Bool == true {
                let text = message["result"] as? String ?? (message["errors"] as? [String])?.joined(separator: " ") ?? ""
                let status = (message["api_error_status"] as? NSNumber)?.intValue
                if failure?.kind == "model_not_found" || status == 404
                    || CloudChoice.isRefusal(text + " " + (failure?.text ?? "")), withoutModel() { return }
                endTurn(throwing: explain(failure?.kind ?? "", status, failure.map { $0.text + " " + text } ?? text))
            } else {
                restarted = false
                Self.stalls.withLock { $0 = nil }
                emit(.finished)
                endTurn(throwing: nil)
            }
        }
        startWaiting()
    }

    /// Bubble's own pick was turned down before anything happened: the same words go to the CLI's usual model.
    private func withoutModel() -> Bool {
        guard choosesModel, model == nil, let refused = using, said.isEmpty, unanswered.isEmpty,
              let asking, let reply else { return false }
        CloudChoice.refused(refused, for: "claude")
        if log.last?.fromUser == true { log.removeLast() }
        waiting = (asking.text, asking.screen, reply, asking.id)
        self.reply = nil
        dropProcess()
        startWaiting()
        return true
    }

    private func explain(_ kind: String, _ status: Int?, _ detail: String) -> BrainError {
        let text = detail.lowercased()
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if ["authentication_failed", "oauth_org_not_allowed"].contains(kind) || status == 401 || has("/login", "not logged in") {
            return BrainError("Claude isn’t signed in on this Mac. Open Terminal, run “claude” and sign in, then try again.", .user)
        }
        if limitReset != nil || has("usage limit", "session limit", "weekly limit", "hit your limit", "limit reached") {
            var words = "You’ve reached your Claude usage limit."
            if let reset = limitReset, reset > Date() {
                let day = Calendar.current.isDateInToday(reset) ? "" : reset.formatted(.dateTime.weekday(.wide)) + " "
                words += " It resets \(day)at \(reset.formatted(date: .omitted, time: .shortened))."
            }
            return BrainError(words, .user)
        }
        if kind == "billing_error" || has("credit balance") {
            return BrainError("Claude says there is a billing problem with your account. Check it on claude.ai.", .user)
        }
        if kind == "model_not_found" || status == 404 || CloudChoice.isRefusal(text) {
            let named = using.map { id in CloudChoice.list("claude").first { $0.id == id }?.name ?? id }
            return BrainError("Your Claude account can’t use \(named ?? "this model"). Choose another one in Settings.", .user)
        }
        if status == nil, has("connect", "network", "internet", "offline", "enotfound", "econn", "etimedout", "timed out", "fetch failed") {
            return BrainError("Bubble can’t reach Claude. Check your internet connection and try again.", .network)
        }
        if has("prompt is too long", "context") {
            return BrainError("This chat has become too long for Claude. Start a new one to go on.")
        }
        if kind == "rate_limit" || kind == "overloaded" || kind == "server_error" || (status ?? 0) == 429 || (status ?? 0) >= 500 {
            return BrainError("Claude is very busy right now. Try again in a moment.")
        }
        return BrainError("Claude couldn’t answer that. Please try again.")
    }
}

/// Calls come as data, but a model can still slip and write one out as text. This cuts it, also when split across chunks.
private struct CallSyntaxFilter {
    private static let marks: [String] = {
        let names = ["function_calls", "invoke", "tool_call", "tool_use"]
        let prefix = "ant" + "ml:"
        return ["<", "</"].flatMap { open in names.map { open + $0 } + [open + prefix] }
    }()
    private var held = ""
    private var cutting = false

    mutating func pass(_ text: String) -> String {
        if cutting { return "" }
        if held.isEmpty, !text.contains("<") { return text }
        held += text
        for mark in Self.marks {
            if let found = held.range(of: mark) {
                let clean = String(held[..<found.lowerBound])
                held = ""
                cutting = true
                return clean
            }
        }
        // Keep back only an ending that could still turn into a mark.
        if let start = held.lastIndex(of: "<"), Self.marks.contains(where: { $0.hasPrefix(held[start...]) }) {
            let clean = String(held[..<start])
            held = String(held[start...])
            return clean
        }
        defer { held = "" }
        return held
    }

    /// The message is over: what was held back was ordinary text after all.
    mutating func end() -> String {
        defer { held = ""; cutting = false }
        return held
    }
}

/// The running process and its pipes. Reading and writing each have their own thread, so full pipes never block anyone.
final class Link: @unchecked Sendable {
    var onLine: (Data) -> Void = { _ in }
    var onExit: () -> Void = {}

    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private let writer = DispatchQueue(label: "bubble.claude.write", qos: .userInteractive)
    private let exited = DispatchGroup()
    private let lock = NSLock()
    private var tail = Data()
    private var reported = false

    /// A tiny helper that waits on a pipe only Bubble holds. If Bubble dies in any way, the pipe closes and it ends the CLI,
    /// which by itself would first finish its reply.
    private let guardian = Process()
    private let lifeline = Pipe()

    /// The end of what it printed as an error. Never shown, only used to recognise a cause.
    var complaint: String { lock.withLock { String(decoding: tail, as: UTF8.self) } }

    func start(path: String, arguments: [String], environment: [String: String], in place: URL? = nil) throws {
        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true).appending(path: "Bubble/Empty")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = place ?? folder
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        process.qualityOfService = .userInteractive

        for pipe in [input, lifeline] {
            _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        }
        exited.enter()
        let ended = DispatchGroup()  // process gone and everything it said has been read
        ended.enter()
        ended.enter()
        process.terminationHandler = { [self, exited] _ in
            exited.leave()
            ended.leave()
            // Something it started may still hold the pipe open, so the end of the output may never come.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { self.leftOver() }
        }
        do { try process.run() } catch {
            exited.leave()
            ended.leave()
            ended.leave()
            throw error
        }
        guardian.executableURL = URL(fileURLWithPath: "/bin/sh")
        guardian.arguments = ["-c", "read x; kill \"$1\" 2>/dev/null && sleep 1 && kill -9 \"$1\" 2>/dev/null", "sh",
                              String(process.processIdentifier)]
        guardian.standardInput = lifeline
        guardian.standardOutput = FileHandle.nullDevice
        guardian.standardError = FileHandle.nullDevice
        do { try guardian.run() } catch {
            process.terminate()
            ended.leave()
            throw error
        }

        let out = output.fileHandleForReading, err = errors.fileHandleForReading
        Thread.detach(named: "bubble.claude.read") { [self] in
            var pending = Data(), tooLong = false
            Self.drain(out) { chunk in
                var rest = chunk[...]
                // Only the new part is searched, so one enormous line doesn't get slower and slower.
                while let end = rest.firstIndex(of: 10) {
                    pending.append(rest[..<end])
                    if !pending.isEmpty, !tooLong { onLine(pending) }
                    pending = Data()
                    tooLong = false
                    rest = rest[(end + 1)...]
                }
                if tooLong || pending.count + rest.count > 64_000_000 { tooLong = true; pending = Data() } else { pending.append(rest) }
            }
            ended.leave()
        }
        Thread.detach(named: "bubble.claude.errors") { [self] in
            Self.drain(err) { chunk in lock.withLock { tail = (tail + chunk).suffix(4_000) } }
        }
        ended.notify(queue: .global(qos: .userInitiated)) { [self] in leftOver() }
    }

    /// Once: the process is gone.
    private func leftOver() {
        guard lock.withLock({ defer { reported = true }; return !reported }) else { return }
        if guardian.isRunning { kill(guardian.processIdentifier, SIGKILL) }
        onExit()
    }

    private static func drain(_ handle: FileHandle, _ use: (Data) -> Void) {
        let size = 65_536
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 1)
        defer { buffer.deallocate() }
        while true {
            let count = read(handle.fileDescriptor, buffer, size)
            if count > 0 { use(Data(bytes: buffer, count: count)) } else if count == 0 || errno != EINTR { return }
        }
    }

    func write(_ data: Data) {
        writer.async { [input] in
            // After a crash this fails quietly; the exit is reported on its own.
            try? input.fileHandleForWriting.write(contentsOf: data)
        }
    }

    /// Nothing more will be said to it.
    func endInput() { writer.async { [input] in try? input.fileHandleForWriting.close() } }

    /// How it ended. Only valid once it is gone.
    var succeeded: Bool { !process.isRunning && process.terminationStatus == 0 }

    /// Asks nicely, because the CLI may be saving a renewed sign-in, and insists after a second.
    func stop() {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [self] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    func gone() async {
        await withCheckedContinuation { done in exited.notify(queue: .global()) { done.resume() } }
    }
}

private extension Thread {
    static func detach(named name: String, _ work: @escaping () -> Void) {
        let thread = Thread(block: work)
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.start()
    }
}
