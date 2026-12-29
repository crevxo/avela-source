import CoreGraphics
import Foundation

/// One thing the AI wants done. Positions run from 0 to 1000 across the screen
/// it was shown, from the top left.
struct Step: Equatable, Sendable {
    enum Action: String, CaseIterable, Sendable {
        case open, move, click, doubleClick = "double_click", rightClick = "right_click", drag
        case scroll, press, type, wait
        /// Moves the window in use, such as to the left half.
        case window
        /// Looks at another screen from now on.
        case screen
        /// The person signs in. Avela waits and never sees the password.
        case password
        case note, sketch, arrow, clear
        var draws: Bool { [.note, .sketch, .arrow, .clear].contains(self) }
        var acts: Bool { !draws && self != .wait && self != .move && self != .password && self != .screen }
    }
    /// What the step itself causes. Anything but `none` needs the person's yes.
    enum Effect: String, CaseIterable, Sendable { case none, send, pay, delete, move, run, agree }

    var action: Action
    var effect = Effect.none
    var x: Double?, y: Double?
    /// The number of a control from the list, instead of a place.
    var control: Int?
    /// Where a drag or an arrow ends.
    var tx: Double?, ty: Double?
    var w: Double?, h: Double?
    /// Text to type, a shortcut such as "cmd+t", an app's name or a note.
    var text: String?
    /// Scroll distance in points. Down is positive.
    var dy: Int?
    var id: String?
    var background: String?, color: String?
    var size: Double?
    var paths: [Drawing.Stroke] = []
    /// What is going on, in a few words, for the pill.
    var doing: String?
}

/// A picture of one screen, without Avela's own windows in it.
struct Shot: Sendable {
    let jpeg: Data
    /// The screen in global points with the origin at the top left, as events use it.
    let area: CGRect
    let display: CGDirectDisplayID
    /// Equal for two pictures that look the same.
    let look: Int
    /// What can be clicked on it.
    var controls: [Control] = []
}

/// Says in plain words what went wrong. People read it.
struct Trouble: LocalizedError, Equatable {
    let words: String
    init(_ words: String) { self.words = words }
    var errorDescription: String? { words }
}
