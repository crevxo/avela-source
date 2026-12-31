import CoreGraphics
import Foundation

/// One thing the AI wants done. Positions run from 0 to 1000 across the screen
/// it was shown, from the top left.
struct Step: Equatable, Sendable {
    enum Action: String, CaseIterable, Sendable {
        case open, move, click, doubleClick = "double_click", rightClick = "right_click", drag
        case scroll, press, type, wait, screenshot
        /// Moves the window in use, such as to the left half.
        case window
        /// The person's own Claude Code chats: find some, read one, copy from it, and wait
        /// for what comes back.
        case chats, chat, copy, reply
        /// Shows the pictures of a message.
        case picture
        /// Shows one of them in the Claude app, or a new one.
        case openChat = "open_chat"
        /// Looks at another screen from now on.
        case screen
        /// Takes what the person said meanwhile into the task at hand.
        case include
        /// Leaves it for afterwards, and tells the person so.
        case later
        /// Keeps something for later requests, or drops it again.
        case remember, forget
        /// The person signs in. Avela waits and never sees the password.
        case password
        case note, sketch, arrow, clear
        /// Only reads files, so nothing on the screen changes.
        var reads: Bool { [.chats, .chat, .copy, .reply, .picture].contains(self) }
        var draws: Bool { [.note, .sketch, .arrow, .clear].contains(self) }
        var acts: Bool { self != .screenshot && !draws && self != .wait && self != .move && self != .password && self != .screen && self != .include && self != .later && self != .remember && self != .forget && !reads }
    }
    /// What the step itself causes. Anything but `none` needs the person's yes.
    enum Effect: String, CaseIterable, Sendable { case none, send, pay, delete, move, run, agree }

    var action: Action
    var kind: Screenshot?
    var effect = Effect.none
    /// The person's own words that ask for exactly this.
    var yes: String?
    var group = "", item = "", site = "", purpose = "", audience = ""
    var progress = ""
    /// How many things this effect is for in the whole task, such as three links to delete.
    var count = 1
    var x: Double?, y: Double?
    /// The number of a control from the list, instead of a place.
    var control: Int?
    /// Where a drag or an arrow ends.
    var tx: Double?, ty: Double?
    var w: Double?, h: Double?
    /// Text to type, a shortcut such as "cmd+t", an app's name or a note.
    var text: String?
    /// The last words of what is copied. The first ones are in `text`.
    var until: String?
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
    /// Always send a fresh look after a clash. A yield costs no round.
    enum Retry: Sendable { case none, resume, yielded }
    var retry = Retry.none
}

/// Says in plain words what went wrong. People read it.
struct Trouble: LocalizedError, Equatable {
    let words: String
    init(_ words: String) { self.words = words }
    var errorDescription: String? { words }
}
