import Foundation
import CoreGraphics

// What the parts of Bubble agree on. Change this file only through the lead.

/// Something the AI can ask Bubble to do. Arguments are flat strings, for example ["element": "12"].
struct ToolCall: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var arguments: [String: String]
}

struct ToolResult: Equatable, Sendable {
    var id: String
    var text: String
    var isError = false
    /// JPEG, only when text wasn't enough and the user allows pictures.
    var picture: Data?
}

struct ToolSpec: Sendable {
    var name: String
    var description: String
    /// Argument name to description. All are strings.
    var arguments: [String: String]
    var required: [String]
}

enum BrainInput: Sendable {
    /// What the user said, plus the screen as text when it is relevant.
    case user(text: String, screen: String?)
    case results([ToolResult])
}

enum BrainEvent: Sendable {
    case text(String)          // a new piece of the reply
    case tool(ToolCall)        // complete call, ready to run
    case finished              // this turn is over; if tools were called, results are expected next
}

/// One connection to an AI: API or CLI. It keeps the conversation between calls.
protocol Brain: AnyObject, Sendable {
    /// Get ready early (start the process, open the connection), so the first reply is quick.
    func warmUp() async throws
    /// Start or switch to a conversation. `history` is used when the AI doesn't know it yet.
    func begin(chat: UUID, history: [(fromUser: Bool, text: String)], instructions: String, tools: [ToolSpec]) async throws
    func send(_ input: BrainInput) -> AsyncThrowingStream<BrainEvent, Error>
    /// Stop the current reply at once, keeping the connection.
    func interrupt() async
    /// Whether the AI may give its closing words together with its last steps (the tool `done`).
    var closesEarly: Bool { get }
    /// The turn is over with these results and the closing words it already gave. It learns the results, but isn't asked to say more.
    func close(_ results: [ToolResult], said: String) async
    /// End everything. No process may survive this.
    func shutDown() async
}

extension Brain {
    var closesEarly: Bool { false }
    func close(_ results: [ToolResult], said: String) async { await interrupt() }
}

/// Errors with words made for the user.
struct BrainError: LocalizedError, Sendable {
    /// What helps: trying once more, waiting for the internet, or only the user (sign in, limit, billing).
    enum Kind: Sendable { case passing, network, user }
    var message: String
    var kind: Kind
    var errorDescription: String? { message }
    init(_ message: String, _ kind: Kind = .passing) { self.message = message; self.kind = kind }
}

enum Risk: Equatable, Sendable {
    case safe
    /// Must be approved first: sending, buying, deleting, posting, submitting, installing.
    /// Asked every time, also with "Always allow".
    case ask(String)
    /// Odd, but easy to undo. Covered by the permission to control the Mac; `Control.settle` turns it into another case,
    /// so `Hands.risk` never returns it.
    case minor(String)
    /// The user hasn't said yet that Bubble may control the Mac.
    case control
    /// Never done: passwords, card numbers, moving money, security settings.
    case never(String)
}

/// Eyes and hands: reads the screen as text and acts on it.
@MainActor protocol Hands: AnyObject {
    var tools: [ToolSpec] { get }
    /// The screen as compact text, or only what changed since the last call.
    func screenText(changesOnly: Bool) async -> String?
    /// Looks closer at what an action would press, where that has no name. Comes before `risk`, so the question is there on the first try.
    func prepare(_ call: ToolCall) async
    /// Judged by Bubble's own rules, never by what the AI claims.
    func risk(of call: ToolCall) -> Risk
    /// A short line for the user, such as "Clicking “Save”".
    func describe(_ call: ToolCall) -> String
    /// The call that is already waiting behind the one about to run, so the hands needn't look around in between.
    var next: ToolCall? { get set }
    func run(_ call: ToolCall) async -> ToolResult
    func stopEverything()
    /// Something harmless the request is surely about, such as today's calendar, read while the AI is still starting.
    /// Only what needs no question and no permission of macOS. Nil when there is nothing.
    func readAhead(_ calls: [ToolCall]) async -> String?
}

extension Hands {
    var next: ToolCall? { get { nil } set {} }
    func prepare(_ call: ToolCall) async {}
    func readAhead(_ calls: [ToolCall]) async -> String? { nil }
}

/// One line in the live list of what Bubble is doing.
struct Step: Codable, Identifiable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case running, done, failed, stopped }
    var id: String
    var text: String
    var state: State
}

/// A question that must be answered before a risky action.
struct ConfirmRequest: Identifiable, Equatable, Sendable {
    var id: String
    var title: String     // "Send this message?"
    var detail: String    // exactly what will happen, and where
    /// The question whether Bubble may control the Mac: No / Just this time / Always allow.
    var forControl = false
}
