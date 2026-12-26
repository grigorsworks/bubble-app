import Foundation

/// Whether someone is in the middle of typing to Bubble. Bringing another app forward or handing it the keyboard at that
/// moment would put their next letters, perhaps Enter, into that app. So everything that does either asks here first.
@MainActor final class Typing {
    static let shared = Typing()
    /// Without a key for so long, a message counts as paused. Letters are up to half a second apart; thinking takes longer.
    static let pause = 2.0

    /// Bubble's own window has the keyboard. Set at the start.
    var here: () -> Bool = { false }
    /// A mouse button is held, such as while selecting text.
    var held: () -> Bool = { false }
    private var last: Double?
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// A key in Bubble's window. After the one that sends the message nobody is in the middle of it any more.
    func key(sent: Bool) { last = sent ? nil : now }

    var busy: Bool { here() && (held() || last.map { now < $0 + Self.pause } ?? false) }

    static let why = "The user is writing to Bubble right now, so nothing was done. Wait for their message."

    /// Lets the person finish. Nil when it may go on, else why not. Call it right before, with no other waiting in between.
    func finish(patience: Double = 10, _ stopped: () -> Bool = { false }) async -> String? {
        let end = now + patience
        while busy {
            if Task.isCancelled || stopped() { return "Stopped." }
            if now >= end { return Self.why }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return Task.isCancelled || stopped() ? "Stopped." : nil
    }
}
