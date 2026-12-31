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
        #expect(Session.isOff("Hang up.") && !Session.isOff("hang up the picture"))
    }
    @Test func onlyAChangeDoesNotWaitItsTurn() {
        for now in ["No, the other tab", "Actually, make it blue", "Wait", "Use Safari instead", "Hold on.", "I meant Sam"] { #expect(Session.isChange(now), "\(now)") }
        for later in ["Then open my calendar", "Note that down", "Open Notes", "also email Sam", "Now scroll down"] { #expect(!Session.isChange(later), "\(later)") }
    }
    @Test func aPartIsDoneWhenTheNextOneBegins() {
        func rest(_ first: String, _ all: String) -> String? { Hearing.done(first, in: all).map { Hearing.drop($0, of: all) } }
        #expect(rest("Search for cats", "Search for cats and then click the first one") == "click the first one")
        #expect(rest("Search for cats.", "search for cats, and open the first") == "open the first")
        #expect(rest("Open my mail", "Open my mail then go to drafts") == "go to drafts")
        // Still the same thing, or not clear yet.
        #expect(rest("Search for cats", "Search for cats and dogs") == nil && rest("Search for cats", "Search for cats and") == nil && rest("Search for cats", "Search for cats in hats") == nil)
        #expect(rest("Search for the", "Search for the then") == nil && rest("Search for cats", "Search for bats and then click") == nil)
        // It can belong to the text.
        #expect(rest("Write that I am late", "Write that I am late and then go home") == nil)
    }
    @Test func whatIsTakenInNeedsItsId() throws {
        let steps = try Steps.parse(["steps": [["action": "include", "id": "S2"], ["action": "press", "text": "esc"]]])
        #expect(steps.first?.id == "s2" && steps.first?.action.acts == false)
        for bad in [["action": "include"], ["action": "include", "id": "c1"]] { #expect(throws: (any Error).self) { try Steps.parse(["steps": [bad]]) } }
    }
    @Test func thePillSaysWhatItMakesOfAnAside() {
        let agent = Agent()
        agent.phase = .acting
        agent.name("Party list")
        agent.mention("adding balloons")
        #expect(agent.label == "Adding balloons")
        agent.mention("doing dentist note", next: true)
        #expect(agent.label == "Doing dentist note next")
        agent.mention("Doing dentist note next", next: true)
        #expect(agent.label == "Doing dentist note next")
        // A sentence doesn't belong there.
        agent.mention("I'll add the balloons to it")
        #expect(agent.label == "Party list")
    }
    @Test func aMenuThatAClickClosedIsNoSurprise() async {
        func note(_ before: Hands.Menu?, _ after: Hands.Menu?, stopped: Bool = false) async -> String? { await Hands.menuNote(before, { stopped }) { after } }
        let shut = Hands.Menu(name: "File", open: false), open = Hands.Menu(name: "File", open: true)
        #expect(await note(shut, open)?.contains("is open now") == true)
        #expect(await note(open, shut)?.contains("this click closed it") == true)
        #expect(await note(shut, shut)?.contains("didn't open") == true)
        #expect(await note(nil, open) == nil)
        // Interrupted, but the click was done.
        #expect(await note(shut, shut, stopped: true) == nil)
        #expect(await note(shut, nil) == nil)
    }
    @Test func onlyThePersonsOwnWordsAreAYes() {
        func yes(_ quote: String?, _ said: String, _ effect: Step.Effect = .send, on target: String = "Send") -> Bool { Consent.covers(quote, said: [said], effect: effect, target: target) }
        for (quote, said) in [("text Mom", "Text Mom that I'm running late."), ("send it", "write Sam a note about Friday and send it"), ("reply to Sam", "can you reply to Sam and say thanks"), ("let Ana know", "let Ana know I'm outside"), ("email Sam", "I want to email Sam the budget")] {
            #expect(yes(quote, said), "\(said)")
        }
        #expect(yes("move those", "move those to Work", .move, on: ""))
        // Not said, or not about sending.
        for (quote, said) in [("send it", "open the page"), ("send", "send"), ("email from Sam", "read the email from Sam"), ("email Sam", "read the last email Sam wrote"), ("reply to Sam", "write a reply to Sam"), ("tell me", "tell me the time")] {
            #expect(!yes(quote, said), "\(said)")
        }
        #expect(!yes(nil, "send it"))
        // Not now, or not for sure.
        for later in ["draft an email to Sam", "text Mom if she calls", "write to Sam but don't send it", "email Sam tomorrow", "email Sam but let me see it"] {
            for quote in ["email Sam", "text Mom", "send it", "email to Sam"] { #expect(!yes(quote, later), "\(later)") }
        }
        // The message can be about any time, and the yes can come at the end of the quote.
        for (quote, said) in [("text Mom", "text Mom that I'll be home later"), ("tell Ana", "tell Ana I can come tomorrow if she wants"), ("ask Sam", "ask Sam if he is free tonight"), ("write Sam a reply and send it", "write Sam a reply and send it")] {
            #expect(yes(quote, said), "\(said)")
        }
        for (quote, said) in [("send me the total", "find the invoice and send me the total"), ("text Mom", "text Mom that I'm home but only if she calls"), ("text Mom", "tomorrow text Mom that I'm home"), ("send it", "send it to Sam after lunch")] {
            #expect(!yes(quote, said), "\(said)")
        }
        // Taken back, or made sure of, afterwards.
        #expect(!Consent.covers("send it", said: ["write to Sam and send it", "oh and don't send it yet"], effect: .send, target: "Send"))
        #expect(Consent.covers("send it", said: ["draft a note to Sam", "looks good, send it"], effect: .send, target: "Send"))
        // Too much hangs on it.
        for effect in [Step.Effect.pay, .delete, .agree, .run] { #expect(!yes("send it", "send it", effect)) }
        #expect(!yes("send it", "send it", on: "Submit Application") && !yes("submit my application and send it", "submit my application and send it"))
    }
    @Test func onlyShortAnswersCloseThemselves() {
        #expect(Session.stay("Done.") == 6 && (Session.stay(String(repeating: "a", count: 100)) ?? 0) == 10)
        #expect(Session.stay("Which Sam?") == nil && Session.stay("Milk\nEggs") == nil && Session.stay(String(repeating: "a", count: 141)) == nil)
    }
    @Test func theAIPicksWhatStays() {
        #expect(Session.picked("The code is 4821. [keep]").text == "The code is 4821." && Session.picked("The code is 4821. [keep]").pick == .keep)
        // While it is still being written.
        for part in ["Done. [", "Done. [br", "Done. [brief", "Done. [brief]\n"] { #expect(Session.picked(part).text == "Done.", "\(part)") }
        #expect(Session.picked("See note [1]").text == "See note [1]" && Session.picked("Done.").pick == nil && Session.picked("- [brief]").text.isEmpty)
        #expect(Session.stay("4821", .keep) == nil && Session.stay("Done.", .brief) == 6 && Session.stay("Which one?", .brief) == nil)
        #expect(Session.stay(String(repeating: "a", count: 200), .brief) == 16)
    }
    @Test func theDropSwingsBackAndNeverFliesApart() {
        var stretch = Stretch()
        let goal = Stretch.reach(CGSize(width: -200, height: 80))
        #expect(goal.x < -0.7 && goal.x > -1 && goal.y > 0 && goal.y < 0.6 && Stretch.reach(.zero) == .zero)
        for _ in 0..<30 { stretch.go(to: goal, held: true, for: 1 / 60) }
        #expect(abs(stretch.at.x - goal.x) < 0.02)
        var far: Float = 0, over = false
        for _ in 0..<180 { stretch.go(to: .zero, held: false, for: 1 / 60); far = max(far, abs(stretch.at.x)); over = over || stretch.at.x > 0.05 }
        // It swings past the middle once or more, and then rests exactly there.
        #expect(over && far <= 1 && stretch.at == .zero)
        for _ in 0..<10 { stretch.go(to: goal, held: true, for: 5) }
        #expect(abs(stretch.at.x) <= 1.3)
    }
    @Test func turningOffIsUnderstoodWhenMisheard() {
        for off in ["Show yourself off.", "uh yeah shut your self off", "should yourself off", "shot yourself off"] { #expect(Session.isOff(off), "\(off)") }
        for no in ["show yourself", "show off", "shut the door", "cut it off"] { #expect(!Session.isOff(no), "\(no)") }
    }
    @Test func aYesToDeletingCanBeSaidInMoreWays() {
        for yes in ["Yes, delete them.", "delete them all", "yeah that's fine", "go for it", "yes all three"] { #expect(Session.answer(yes) == true, "\(yes)") }
        for not in ["yes but not the first", "delete the other one", "delete these and the photos", "all of them"] { #expect(Session.answer(not) == nil, "\(not)") }
        #expect(Session.answer("delete it", to: "Tab to send") == nil && Session.answer("yes delete them", to: "Tab to delete all 3") == true && Session.answer("yes send it", to: "Tab to delete") == nil)
        for not in ["yes, two of them", "yes 2 of them", "yes both", "okay, that's all"] { #expect(Session.answer(not, to: "Tab to delete all 3") == nil, "\(not)") }
        #expect(Session.answer("yes all three", to: "Tab to delete all 3") == true && Session.answer("yes both", to: "Tab to delete both") == true && Session.answer("yes all 3", to: "Tab to delete all 3") == true)
        #expect(Session.answer("yes", to: "Tab to delete") == true && Session.answer("yes, two of them", to: "Tab to delete") == nil)
        #expect(Session.all(.delete, 3) == "delete all 3" && Session.all(.send, 2) == "send both")
    }
    @Test func erasingTextIsNoDeleting() throws {
        func step(_ json: JSON) throws -> Step { try #require(try Steps.parse(["steps": [json]]).first) }
        for key in ["delete", "alt+delete", "cmd+delete", "cmd+x", "backspace"] {
            let press = try step(["action": "press", "text": key])
            #expect(Hands.erases(press), "\(key)")
        }
        let back = try step(["action": "press", "text": "return"]), click = try step(["action": "click", "x": 1, "y": 1])
        #expect(!Hands.erases(back) && !Hands.erases(click))
        let three = try step(["action": "click", "x": 1, "y": 1, "effect": "delete", "count": 3])
        #expect(three.count == 3)
        for count in [0, -1, 1] {
            let some = try step(["action": "click", "x": 1, "y": 1, "effect": "delete", "count": count]), none = try step(["action": "click", "x": 1, "y": 1, "effect": "none", "count": count * 100])
            #expect(some.count == 1 && none.count == 1)
        }
        #expect(throws: (any Error).self) { try step(["action": "click", "x": 1, "y": 1, "effect": "delete", "count": 51]) }
    }
    @Test func aFlightCrossesEveryScreenOnItsWay() {
        let main = CGRect(x: 0, y: 0, width: 1710, height: 1107), above = CGRect(x: 402, y: 1107, width: 1920, height: 1080), far = CGRect(x: -2500, y: 0, width: 1920, height: 1080)
        let dock = CGRect(x: 900, y: 20, width: 33, height: 33), near = CGRect(x: 735, y: 1040, width: 240, height: 35), second = CGRect(x: 1242, y: 2140, width: 240, height: 35)
        #expect(Flight.crossed([main, above, far], from: dock, to: second) == [main, above] && Flight.crossed([main, far], from: dock, to: near) == [main])
        #expect(Flight.pace(from: dock, to: near) == 1)
        let pace = Flight.pace(from: dock, to: second)
        #expect(pace > 1.1 && pace <= 1.5)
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
        let (wide, tall) = DragHelp.sizes(.init(.hands))
        #expect(wide.width > tall.width && tall.height > wide.height && wide.height > 100 && tall.height < 320)
        let screen = CGRect(x: 0, y: 80, width: 1700, height: 1000)
        let windows: [(CGRect, DragHelp.Side)] = [
            (CGRect(x: 400, y: 400, width: 720, height: 600), .below),
            (CGRect(x: 155, y: 85, width: 740, height: 988), .right),
            (CGRect(x: 960, y: 90, width: 740, height: 980), .left),
            (CGRect(x: 1500, y: 300, width: 740, height: 700), .below),
            (CGRect(x: 0, y: 80, width: 1700, height: 810), .above),
        ]
        for (window, side) in windows {
            let (card, found) = DragHelp.place(beside: window, in: screen, wide: wide, tall: tall)
            #expect(found == side && screen.contains(card))
            let both = card.intersection(window)
            #expect(both.isNull || both.width * both.height == 0, "\(window)")
        }
        // One that fills the screen leaves no place, but the card has to stay in reach.
        #expect(screen.contains(DragHelp.place(beside: screen, in: screen, wide: wide, tall: tall).0))
    }
    /// What System Settings gets to see of the drag, on a pasteboard of our own.
    @Test func theCardCarriesTheAppsFile() throws {
        let tile = AppTileView(DragHelp.State()), item = NSPasteboardItem(), board = NSPasteboard(name: .init("com.avela.test"))
        defer { board.releaseGlobally() }
        item.setDataProvider(tile, forTypes: [.fileURL])
        board.clearContents()
        #expect(board.writeObjects([item]))
        let read = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(read?.first?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL)
    }
    @Test func aWindowIsAsLargeAsWhatIsInItAndInTheMiddle() throws {
        _ = NSApplication.shared
        let window = AppDelegate().glassWindow(Color.red.frame(width: 440, height: 390), show: false)
        #expect(window.frame.size == CGSize(width: 440, height: 390))
        let screen = try #require(window.screen ?? NSScreen.main).visibleFrame
        #expect(abs(window.frame.midX - screen.midX) < 2 && screen.contains(window.frame))
    }
    /// The real bar, with a click where the drop is.
    @Test func theDropTakesClicksAndOnlyClicks() throws {
        _ = NSApplication.shared
        let agent = Agent()
        agent.phase = .listening
        let window = FloatingPanel(size: CGSize(width: 460, height: 300)), view = NSHostingView(rootView: Bar(agent: agent))
        view.sizingOptions = []
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: .now + 0.1)
        let middle = CGPoint(x: 230, y: 300 - Bar.top - Presence.size / 2)
        let drop = try #require(view.hitTest(view.superview!.convert(middle, from: nil)) as? TouchView)
        // Its corners are outside the circle, and the pill below has its own button.
        #expect(!(view.hitTest(view.superview!.convert(CGPoint(x: middle.x + 21, y: middle.y + 21), from: nil)) is TouchView))
        // A right click offers what the Dock does.
        let host = AppDelegate()
        agent.menu = { host.dropMenu() }
        drop.offer = agent.menu
        let names = drop.menu(for: NSEvent())?.items.filter { !$0.isSeparatorItem }.map(\.title)
        #expect(names == ["What You Can Say", "Settings", "Quit Avela"] && host.applicationDockMenu(NSApp)?.items.filter { !$0.isSeparatorItem }.map(\.title) == ["What You Can Say", "Settings"])
        var taps = 0
        drop.tap = { taps += 1 }
        func mouse(_ kind: NSEvent.EventType, _ x: Double) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: CGPoint(x: middle.x + x, y: middle.y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        drop.mouseDown(with: mouse(.leftMouseDown, 0)); drop.mouseDragged(with: mouse(.leftMouseDragged, 2)); drop.mouseUp(with: mouse(.leftMouseUp, 2))
        #expect(taps == 1)
        // Pulled at, it only gives.
        drop.mouseDown(with: mouse(.leftMouseDown, 0)); drop.mouseDragged(with: mouse(.leftMouseDragged, 30)); drop.mouseUp(with: mouse(.leftMouseUp, 1))
        #expect(taps == 1)
    }
    @Test func itTurnsOffHoweverItIsSaid() {
        let yes = [
            "Uh yeah, shut yourself off.", "turn yourself off", "Okay, you can turn off now", "go away", "Avela, go to sleep please",
            "avela off", "close yourself bro", "can you just turn yourself off", "show yourself off", "turn your self off",
            "shut yourself of", "switch yourself off", "switch Avela off", "switch off Avela", "turn Avela off",
            "turn off Avela", "shut Avela off", "shut off Avela", "could you stop listening now", "quit",
            "bye", "that's all", "you’re done", "please go away now", "okay, bye Avela",
            "close Avela", "please shut yourself down", "stop listening", "you are done", "that’s all thanks",
        ]
        let no = [
            "turn off the wifi", "shut down", "shut the Mac down", "turn it off", "turn the sound off",
            "go away message", "take a day off", "", "so", "close the window", "write turn yourself off",
            "turn off the lights", "close the tab", "quit Safari", "turn off Wi-Fi", "bye mom", "stop",
            "please stop", "stop listening to music", "type bye", "don't turn yourself off", "shut it off",
            "switch it off", "quit the app", "that's all for today’s meeting", "you’re done typing",
            "go to sleep mode", "turn off Avela sounds", "stop the task", "tell him to go away",
        ]
        for words in yes { #expect(Session.isOff(words), "\(words)") }
        for words in no {
            #expect(!Session.isOff(words), "\(words)")
            #expect(!Session.isOff(words, fallback: true), "\(words)")
        }
        for words in ["turn it off", "please shut it off", "okay switch it off now"] {
            #expect(Session.isOff(words, fresh: true))
            #expect(!Session.isOff(words, fresh: false))
        }
    }
    @Test func offStepAndRefusal() throws {
        let steps = try Steps.parse(#"{"steps":[{"action":"open","text":"Avela off"},{"action":"open","text":"Avela settings"},{"action":"type","text":"Avela off"}]}"#)
        #expect(steps.map(Steps.turnsOff) == [true, false, false])
        #expect(Session.isOff("Would you mind turning yourself off?", fallback: true))
        #expect(Session.refusesOff("I can't turn myself off from here."))
        #expect(Session.refusesOff("Sorry, I can’t shut myself down."))
        #expect(!Session.refusesOff("I can't turn off Wi-Fi."))
        #expect(Session.refusesOff("I can’t turn off Avela from here."))
        #expect(Session.isOff("Would you mind turning off?", fallback: true))
        #expect(!Session.isOff("“turn off”"))
        #expect(!Session.isOff("show yourself up"))
    }
    @Test func thePillNeverRepeatsThePerson() {
        #expect(Quick.step("uh scroll down").map(Session.name(of:)) ?? "Scrolling" == "Scrolling")
        #expect(["scroll down", "new tab", "open notes", "type hello", "click", "other screen"].compactMap { Quick.step($0).map(Session.name(of:)) } == ["Scrolling", "Working", "Opening Notes", "Typing", "Clicking", "Moving the window"])
    }
    /// Everything the guide promises is understood the way it says.
    @Test func theGuideIsTrue() {
        for words in Guide.parts[0].say where words != "Again" { #expect(Quick.step(words) != nil, "\(words)") }
        for part in Guide.parts[1...2] { for words in part.say { #expect(Quick.step(words) == nil && !Session.isOff(words) && !Settings.wanted(words), "\(words)") } }
        #expect(Settings.wanted("Open your settings") && Session.isStop("Stop") && Session.isOff("Turn yourself off"))
        #expect(Guide.wanted("Avela, what can you do?") && Guide.wanted("Help") && !Guide.wanted("help me with this email") && !Guide.wanted("what can you do about this error"))
    }
    @Test func messagesNeverGoInThePill() {
        let agent = Agent()
        agent.phase = .acting
        for words in ["I can't click that", "You need to sign in", "Which one?", "It's open.", "Done", "I’m on it"] {
            agent.name(words)
            #expect(agent.label == "Working", "\(words)")
        }
        agent.name("opening the school profile")
        #expect(agent.label == "Opening the school profile")
    }
    @Test func aWindowKeepsItsSpotOnTheOtherScreen() {
        let a = CGRect(x: 0, y: 34, width: 1710, height: 988), b = CGRect(x: 402, y: -1080, width: 1920, height: 1080)
        // As far across as before, a whole one stays whole, and nothing sticks out.
        #expect(Windows.carried(a, from: a, to: b) == b && Windows.carried(b, from: b, to: a) == a)
        let small = Windows.carried(CGRect(x: 1210, y: 34, width: 500, height: 400), from: a, to: b)
        #expect(small == CGRect(x: b.maxX - 500, y: b.minY, width: 500, height: 400))
        let large = Windows.carried(CGRect(x: 420, y: -1070, width: 1800, height: 1040), from: b, to: a)
        #expect(a.contains(large) && large.width == 1710)
        #expect(Quick.step("move this to the other monitor")?.text == "next" && (try? Steps.parse(["steps": [["action": "screen"]]]))?.first?.action == .screen)
    }
    @Test func flightOpensIntoTheBarBeforeItSettles() {
        let slot = CGPoint(x: 500, y: 900), bar = CGPoint(x: 100, y: 100)
        let target = CGSize(width: 240, height: 35)
        func pose(_ t: Double) -> FlightPose {
            FlightPose(seconds: t, up: true, slot: slot, hole: 33, bar: bar, target: target, drop: false)
        }
        let first = pose(0), early = pose(0.05), middle = pose(0.10)
        #expect(first.at == slot && first.size == CGSize(width: 33, height: 33) && first.glass == 0)
        #expect(abs(early.at.x - 367) < 2 && abs(early.at.y - 736) < 2)
        #expect(abs(middle.at.y - 505) < 2 && abs(middle.size.width - 72) < 2)
        #expect(middle.blur > 8 && middle.opacity < 0.4 && middle.shear > 0)
        #expect(pose(0.16).ink == 0 && pose(0.2).ink > 0.45 && pose(0.24).ink > 0.9)
        #expect(pose(0.24).at.y > bar.y && pose(0.24).glass == 1)
        #expect(pose(0.33).size.width > 246 && pose(0.33).size.width < 249)
        #expect(pose(0.4).at.y < bar.y - 3 && pose(0.4).at.y > bar.y - 5)
        let end = pose(FlightPose.duration(true))
        #expect(end.at == bar && end.size == target && end.ink == 1 && end.opacity == 1)
        #expect(end.blur == 0 && end.shear == 0)
        #expect(pose(FlightPose.duration(true) - 0.025).at == bar)
    }
    @Test func flightReturnsToTheIcon() {
        let slot = CGPoint(x: -500, y: 900), bar = CGPoint(x: -100, y: 100)
        func pose(_ t: Double) -> FlightPose {
            FlightPose(seconds: t, up: false, slot: slot, hole: 33, bar: bar,
                       target: CGSize(width: 240, height: 35), drop: false)
        }
        #expect(pose(0).at == bar && pose(0).ink == 1 && pose(0).size.width == 240)
        #expect(pose(0.033).ink > 0 && pose(0.05).ink == 0)
        let middle = pose(0.10)
        #expect(abs(middle.at.x + 303) < 2 && abs(middle.at.y - 590) < 2)
        #expect(middle.shear < 0 && middle.blur > 8 && abs(middle.size.width - 102) < 3)
        #expect(pose(0.2).at.y < 850 && pose(0.3).at.y > 893 && pose(0.3).glass == 0)
        let end = pose(FlightPose.duration(false))
        #expect(end.at == slot && end.size == CGSize(width: 33, height: 33))
        #expect(end.opacity == 1 && end.shear == 0 && end.blur == 0)
        #expect(pose(FlightPose.duration(false) - 0.025).at == slot)
    }
    @Test func flightFitsTheDropAndLongDrafts() {
        let agent = Agent()
        #expect(Bar.width(of: agent) == 240)
        agent.draft = String(repeating: "long words ", count: 12)
        #expect(Bar.width(of: agent) == 440)
        agent.draft = "Hello"
        #expect(Bar.width(of: agent) == 240)
        let drop = CGSize(width: Presence.size, height: Presence.size)
        for up in [false, true] {
            for t in stride(from: 0.0, through: 0.7, by: 1.0 / 120) {
                let pose = FlightPose(seconds: t, up: up, slot: CGPoint(x: 72, y: 300), hole: 20,
                                      bar: CGPoint(x: 72, y: 20), target: drop, drop: true)
                #expect(pose.at.x == 72 && pose.shear == 0 && pose.size.width == pose.size.height)
                if t >= FlightPose.duration(up) {
                    #expect(pose.size.width == (up ? Presence.size : 20))
                    #expect(pose.ink == (up ? 1 : 0))
                }
            }
        }
    }
    @Test func aTaskIsOverUnlessItAsksSomething() {
        #expect(Session.isOver("", acted: true) && Session.isOver("It is 4 pm.", acted: false))
        // Its own question, or words that weren't meant for it.
        #expect(!Session.isOver("Which Sam do you mean?\n", acted: true) && !Session.isOver(" ", acted: false))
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
    @Test func againAndMoreGoBackToTheLastOne() {
        let down = Quick.step("scroll down"), up = Quick.step("scroll up a lot"), tab = Quick.step("next tab")
        #expect(Quick.step("Again.", after: down) == down && Quick.step("one more time", after: tab) == tab)
        #expect(Quick.step("a little more", after: down)?.dy == 260 && Quick.step("more", after: up)?.dy == -260)
        #expect(Quick.step("too far", after: down)?.dy == -260 && Quick.step("a little more", after: tab) == nil)
        // With nothing before it, it could mean anything.
        #expect(Quick.step("again") == nil && Quick.step("more") == nil)
    }
    @Test func keysClicksAndShortTextNeedNoAI() {
        #expect(Quick.step("Press command T.")?.text == "cmd+t" && Quick.step("press command shift t")?.text == "shift+cmd+t")
        #expect(Quick.step("Hit enter")?.text == "return" && Quick.step("press page down")?.text == "pagedown" && Quick.step("press the escape key")?.text == "esc")
        #expect(Quick.step("Click.")?.action == .click && Quick.step("double click this")?.action == .doubleClick)
        // As it was said, without the period that speech adds.
        #expect(Quick.step("Type hello.")?.text == "hello" && Quick.step("Type San Francisco")?.text == "San Francisco")
    }
    @Test func windowsGoWhereTheyAreTold() throws {
        #expect(Quick.step("type hello please")?.text == "hello" && Quick.step("click it") == nil && Quick.step("click that") == nil)
        #expect(["type faster", "type slower", "type it again here", "type everything"].allSatisfy { Quick.step($0) == nil })
        #expect(Quick.step("Left half.")?.text == "left" && Quick.step("split screen")?.text == "split" && Quick.step("Split left to right")?.text == "split")
        #expect(Quick.step("maximize")?.text == "full" && Quick.step("put it back")?.text == "back")
        // One word stays an arrow key, and names are for the AI.
        #expect(Quick.moves("left")?.count == 1 && Quick.step("left") == nil && Quick.step("put Notes on the left and Safari on the right") == nil)
        // An odd width leaves no gap and no overlap, also on a second screen.
        let area = CGRect(x: -1441, y: 25, width: 1441, height: 900)
        let left = try #require(Windows.frame(.left, in: area)), right = try #require(Windows.frame(.right, in: area))
        #expect(left.maxX == right.minX && left.minX == area.minX && right.maxX == area.maxX && left.union(right) == area)
        #expect(try Steps.parse(["steps": [["action": "window", "text": "Left"]]])[0].text == "left")
        #expect(throws: Trouble.self) { try Steps.parse(["steps": [["action": "window", "text": "sideways"]]]) }
    }
    @Test func whatOnlySoundsQuickGoesToTheAI() {
        for text in ["type a reply to Sam", "type my name", "type hello and press enter", "type it", "type", "press send", "press the button", "press", "click the blue button", "click on Notes", "type in the search bar"] {
            #expect(Quick.step(text) == nil, "\(text)")
        }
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
