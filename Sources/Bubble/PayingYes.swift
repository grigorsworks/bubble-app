import Foundation

/// What counts as a yes to a question about money. A misheard or hasty word must not buy anything.
/// A no always counts, so it isn't asked about here.
enum PayingYes {
    /// true: only a click on the button is a yes. This one line changes it.
    static let onlyClick = false
    /// Nobody has read a question sooner than this.
    static let reading = Duration.seconds(0.6)
    /// Nor read it and typed an answer sooner than this. An “ok” may have been half typed before it came.
    static let typing = Duration.seconds(1.5)

    enum Way: Equatable, Sendable {
        case click, typed
        /// When the person began to speak. Nil when that isn't known.
        case spoken(ContinuousClock.Instant?)
    }

    /// `shown`: since when the question has been on the screen; nil when it isn't there now. `read`: when it had been read
    /// aloud to its last word; nil when it wasn't, or was cut off.
    static func counts(_ way: Way, now: ContinuousClock.Instant, shown: ContinuousClock.Instant?, read: ContinuousClock.Instant?,
                       onlyClick: Bool = onlyClick) -> Bool {
        switch way {
        case .click: return true   // The card itself makes sure that it was no hasty click.
        case .typed: return !onlyClick && shown.map { now - $0 >= typing } ?? false
        case .spoken(let began):
            guard !onlyClick, let began else { return false }
            return shown.map { began - $0 >= reading } ?? false || read.map { began >= $0 } ?? false
        }
    }
}
