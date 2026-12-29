import AppKit
import SwiftUI
import Testing
@testable import Avela

@MainActor struct SessionTests {
    @Test func wordsThatStopOrAnswerAreExact() {
        #expect(Session.isStop("Stop!"))
        #expect(Session.isStop("Please stop."))
        #expect(!Session.isStop("stop the music"))
        #expect(Session.isClear("Clear the notes."))
        #expect(!Session.isClear("clear my notes about Sam"))
        #expect(Session.answer("Yes, send it.") == true)
        #expect(Session.answer("Don’t") == false)
        #expect(Session.answer("yes and tell Sam") == nil)
        #expect(Session.answer("Okay, yeah, go ahead and send it.") == true)
        #expect(Session.answer("send that to Sam") == nil && Session.answer("now") == nil)
        #expect(Session.isEnd("Hang up.") && !Session.isEnd("hang up the picture"))
    }
    @Test func numbersCountWhenWordsAreCompared() {
        #expect(Session.bare("Set a timer for 15 minutes.") != Session.bare("set a timer for 50 minutes"))
        #expect(Session.bare("Send 1.5 to Sam") != Session.bare("send 15 to Sam"))
        #expect(Session.bare("Open  Notes, please!") == "open notes please")
    }
    @Test func aNotesColorsStayWithIt() throws {
        let screen = try #require(NSScreen.screens.first)
        let board = Board()
        func note(_ paper: String?, centered: Bool) -> Drawing {
            .init(kind: .note(text: "Hi", background: paper, color: nil, size: nil), at: CGPoint(x: screen.frame.midX, y: screen.frame.midY), centered: centered)
        }
        func paper(_ id: String) -> String? {
            if case .note(_, let paper, _, _)? = board.cards[id]?.drawing.kind { paper } else { nil }
        }
        board.show(note("#ffee00", centered: false), id: "list", on: screen)
        board.show(note(nil, centered: true), id: "answer", on: screen)
        #expect(paper("answer") == nil)
        // Colors asked for on an answer go for the next one too.
        board.restyle("answer", text: "Hi", background: "#ffffff", color: "#ff0000", size: 40, on: screen)
        board.show(note(nil, centered: true), id: "answer", on: screen)
        #expect(paper("answer") == "#ffffff" && paper("list") == "#ffee00")
        board.close()
    }
    @Test func onlyAWholeGoAheadSkipsTheQuestion() {
        for yes in ["Press send.", "Okay, yeah, go ahead and send it.", "Submit it", "send that email now"] { #expect(Session.isGo(yes), "\(yes)") }
        for no in ["Write to Andrew and send it", "Don't send it", "send it to Sam", "yes", "go ahead", "send and submit", "should I send it", "send it later", ""] {
            #expect(!Session.isGo(no), "\(no)")
        }
    }
    @Test func theQuestionNamesTheButton() {
        #expect(Session.verb(.send, "Submit Application") == "submit Application")
        #expect(Session.verb(.pay, "Place order") == "place order")
        #expect(Session.verb(.delete, "OK") == "delete" && Session.verb(.run, "") == "run it")
    }
    @MainActor @Test func theQuestionCanBeSeenAndStaysOnTheScreen() throws {
        _ = NSApplication.shared
        let area = try #require(NSScreen.screens.first).visibleFrame, review = Review()
        defer { review.close() }
        for spot in [CGPoint(x: area.midX, y: area.midY), CGPoint(x: area.maxX - 2, y: area.maxY - 2), CGPoint(x: area.minX + 2, y: area.minY + 2)] {
            review.show(.init(words: "Tab to submit", keyOnly: false) { _ in }, at: spot, below: .zero)
            #expect(review.frame.width > 120 && review.frame.height > 40 && area.contains(review.frame))
            #expect(!review.frame.contains(spot), "covers its button")
        }
    }
    @Test func theDragCardNeverCoversTheWindow() {
        let screen = CGRect(x: 0, y: 80, width: 1700, height: 1000)
        let windows: [(CGRect, DragHelp.Side)] = [
            (CGRect(x: 400, y: 400, width: 720, height: 600), .below),
            (CGRect(x: 155, y: 85, width: 740, height: 988), .right),
            (CGRect(x: 960, y: 90, width: 740, height: 980), .left),
            (CGRect(x: 1500, y: 300, width: 740, height: 700), .below),
            (CGRect(x: 0, y: 80, width: 1700, height: 860), .above),
        ]
        for (window, side) in windows {
            let (card, found) = DragHelp.place(beside: window, in: screen)
            #expect(found == side && screen.contains(card))
            let both = card.intersection(window)
            #expect(both.isNull || both.width * both.height == 0, "\(window)")
        }
        // One that fills the screen leaves no place, but the card has to stay in reach.
        #expect(screen.contains(DragHelp.place(beside: screen, in: screen).0))
        #expect(AppTileView.file.isFileURL && AppTileView.file.writableTypes(for: .general).contains(.fileURL))
    }
    @Test func plainSettingsAreTheMacs() {
        #expect(Settings.isOwn("Avela settings") && Settings.isOwn("Avela’s settings"))
        #expect(!Settings.isOwn("settings") && !Settings.isOwn("System Settings") && !Settings.isOwn("your settings"))
        #expect(Quick.step("open settings")?.text == "settings")
        // It may go on with “settings”, and opening Avela again would put it away.
        #expect(Quick.step("open avela") == nil && Quick.step("open avela settings") == nil)
    }
    @Test func settingsOpenWhenAskedForByName() {
        for yes in ["Open your settings.", "settings", "Avela settings", "Hey Avela, open your settings please", "show me your settings", "Can you open Avela’s settings?"] { #expect(Settings.wanted(yes), "\(yes)") }
        // Those are the Mac's, or a request about something else.
        for no in ["open settings", "open system settings", "open the settings for wifi", "change your settings to dark mode", "go to settings", ""] { #expect(!Settings.wanted(no), "\(no)") }
    }
    @Test func aTabInTheMiddleOfTypingIsNoYes() {
        #expect(Review.meant(shown: 2, typed: 60))
        #expect(!Review.meant(shown: 0.2, typed: 60) && !Review.meant(shown: 2, typed: 0.4))
    }
    @Test func answersLoseTheirMarks() {
        #expect(Session.plain("## Two\n- **Groceries** by 142\n- `Eating out`") == "Two\n• Groceries by 142\n• Eating out")
        #expect(Session.plain("2 * 3 * 4") == "2 * 3 * 4")
    }
    @Test func thePillShowsTheRequestInOneLine() {
        let agent = Agent()
        agent.name("  close unrelated\n tabs ")
        agent.phase = .thinking
        #expect(agent.label == "Close unrelated tabs")
        // A whole sentence doesn't belong in there.
        agent.name("find the flight confirmation from last Tuesday and check the seat")
        #expect(agent.label == "Working")
        agent.phase = .listening
        #expect(agent.label == "Listening")
    }
    @Test func notesStayUntilClosedAndUpdateInPlace() throws {
        let screen = try #require(NSScreen.screens.first)
        let board = Board()
        func note(_ text: String) -> Drawing {
            .init(kind: .note(text: text, background: nil, color: nil, size: nil), at: CGPoint(x: screen.frame.minX + 200, y: screen.frame.midY))
        }
        board.show(note("One"), id: "a", on: screen)
        board.show(note("Two"), id: "b", on: screen)
        let a = try #require(board.cards["a"]), b = try #require(board.cards["b"])
        let m = Board.margin
        #expect(!a.panel.frame.insetBy(dx: m, dy: m).intersects(b.panel.frame.insetBy(dx: m, dy: m)))
        board.show(note("One, more"), id: "a", on: screen)
        #expect(board.cards.count == 2)
        #expect(a.panel.ignoresMouseEvents)
        board.point(CGPoint(x: a.panel.frame.midX, y: a.panel.frame.midY))
        #expect(a.over && a.panel.ignoresMouseEvents)
        board.point(a.knob)
        #expect(!a.panel.ignoresMouseEvents)
        board.close("a")
        #expect(board.cards.keys.sorted() == ["b"])
        board.close()
        #expect(board.cards.isEmpty)
    }
    @Test func pathsAreReadAndNonsenseIsRefused() {
        #expect(SVGPath.parse("M50 6A44 44 0 1 1 49.9 6Z")?.boundingRect.width.rounded() == 88)
        #expect(SVGPath.parse("m0 0 10 0l0-10z") != nil)
        // Sizes that no drawing has must not end the app.
        #expect(SVGPath.parse("M0 0A1e-200 1 0 0 1 10 10") != nil && SVGPath.parse("M0 0A1e5 1e-5 0 0 1 10 10") != nil)
        #expect(SVGPath.parse("M0 0L1e300 1") == nil)
        for bad in ["", "10 10", "L5 5", "M0 0 url(x)", "M0 0L1"] { #expect(SVGPath.parse(bad) == nil) }
    }
    @Test func textOnANoteStaysReadable() {
        #expect(Ink.on("#ffffff", wanted: nil) == "#1d1d1f")
        #expect(Ink.on("#ffffff", wanted: "#fffff0") == "#1d1d1f")
        #expect(Ink.on("#050507", wanted: "#ff304b") == "#ff304b")
    }
}

struct QuickTests {
    @Test func directionsAreAQueue() {
        #expect(Quick.moves("Left, down, left. Up!")?.map(\.text) == ["left", "down", "left", "up"])
        #expect(Quick.moves("left side") == nil && Quick.moves("") == nil)
    }
    @Test func commonRequestsNeedNoAI() {
        #expect(Quick.step("Scroll down.")?.dy == 520)
        #expect(Quick.step("Can you open a new tab, please?")?.text == "cmd+t")
        #expect(Quick.step("Open Notes")?.text == "notes")
        #expect(Quick.step("open Google Chrome")?.text == "google chrome")
    }
    @Test func anythingElseGoesToTheAI() {
        for text in ["open the email from Sam", "scroll down and click reply", "open my photos", "new tab with the news", "copy the first line"] {
            #expect(Quick.step(text) == nil, "\(text)")
        }
    }
    @Test func everyShortcutIsOneTheHandsKnow() throws {
        for text in ["new tab", "reopen tab", "next tab", "previous tab", "go back", "go forward", "zoom in", "zoom out", "redo", "go to the top"] {
            let key = try #require(Quick.step(text)?.text)
            #expect(throws: Never.self) { try Steps.shortcut(key) }
        }
    }
}
