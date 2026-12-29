import AppKit

/// Runs one request from the command line and prints what happens when.
/// Avela --try "Write hello on the screen"      or --try hands for input alone
@MainActor
final class Trial: NSObject {
    private let host: AppDelegate, session: Session
    private var clicks = 0
    init(_ host: AppDelegate, _ session: Session) {
        self.host = host
        self.session = session
    }
    func run(_ text: String) {
        Task { @MainActor in
            if text == "scan" { return await scan() }
            if text == "drag" {
                // Goes through the whole guide beside System Settings with permissions
                // that are made up. Nothing is asked for or allowed.
                setlinebuf(stdout)
                let start = Date(), first: DragHelp.Need = CommandLine.arguments.contains("screen") ? .screen : .hands
                func after(_ seconds: Double) -> Bool { Date().timeIntervalSince(start) > seconds }
                func say(_ words: String) { print(String(format: "%5.2fs", Date().timeIntervalSince(start)), words) }
                var over = false
                DragHelp.shared.world = .init(
                    given: { $0 == .hands && after(4) },
                    fresh: { $0 == .hands ? after(4) : after(9) },
                    ask: { say("asks for \($0)") }, reopen: { say("reopens"); over = true }, said: say
                )
                DragHelp.shared.done = { say("card is gone"); over = true }
                DragHelp.shared.show(first)
                while !over, !after(28) { try? await Task.sleep(for: .milliseconds(50)) }
                return NSApp.terminate(nil)
            }
            // --try window left split back --pid N: only the windows of that app.
            if text == "window", let i = CommandLine.arguments.firstIndex(of: "--pid"), let pid = pid_t(CommandLine.arguments[i + 1]) {
                for word in CommandLine.arguments {
                    guard let place = Windows.Place(rawValue: word) else { continue }
                    let start = Date()
                    do { print(word, try await Windows.arrange(place, of: pid) ?? "ok", String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000)) } catch { print(word, error.localizedDescription) }
                    fflush(stdout)
                    try? await Task.sleep(for: .milliseconds(900))
                }
                return NSApp.terminate(nil)
            }
            // --try chats avela icon -chats YES: how long a search takes, and how much it finds.
            if text == "chats" {
                let words = CommandLine.arguments.drop { $0 != "chats" }.dropFirst().prefix { !$0.hasPrefix("-") }.joined(separator: " "), chats = Chats()
                for ask in [nil, words] {
                    let start = Date()
                    do {
                        let answer = try chats.find(ask, time: 60)
                        print(ask ?? "newest", String(format: "%.2f s", Date().timeIntervalSince(start)), answer.count, "characters,", answer.split(separator: "\n").count { $0.hasPrefix("c") }, "chats", answer.contains("Not all") ? "(cut short)" : "")
                    } catch { print(error.localizedDescription) }
                }
                return NSApp.terminate(nil)
            }
            // Which screen it would work on now, and what it would be told of the others.
            if text == "screens" {
                print("in use:", Windows.inUse() ?? .zero)
                for (screen, apps) in zip(NSScreen.screens, Windows.elsewhere(NSScreen.screens.map(\.area))) { print(screen.localizedName, screen.area, apps) }
                return NSApp.terminate(nil)
            }
            if text == "flight" { return await flight() }
            // Says something while the chosen AI works, and shows what it does with it. It
            // works in a window of our own, and nothing is really clicked or typed.
            if text == "aside" { await aside(); return NSApp.terminate(nil) }
            // --try menu File --pid N --out FOLDER: clicks that in a window of that app the way a
            // request does, and keeps what Avela sees of that window afterwards.
            if text == "menu" { await menu(); return NSApp.terminate(nil) }
            // Undo and memory with the real Claude Code. Only notes are drawn, and the memory
            // is put back as it was.
            if text == "undo" { await undo(); return NSApp.terminate(nil) }
            // --try consent --image FILE: when the real Claude Code says that it was told to send.
            // It only sees that picture, and nothing is clicked.
            if text == "consent" { await consent(); return NSApp.terminate(nil) }
            // --try picks --image FILE: which answers the real Claude Code lets stay.
            if text == "picks" { await picks(); return NSApp.terminate(nil) }
            // Four deletes for one yes of three, with an AI that only pretends. Nothing is clicked.
            if text == "batch" { await batch(); return NSApp.terminate(nil) }
            // --try echo --play FILE: plays that and prints what Avela hears of it, without and
            // with leaving out the Mac's own sound. Nothing is kept.
            if text == "echo" { await echo(); return NSApp.terminate(nil) }
            // Cuts off answers of the real Claude Code and asks again. It uses a little of the plan.
            if text == "cut" { await cut(); return NSApp.terminate(nil) }
            // What is said while it works, with an AI that only pretends. Nothing is clicked or sent.
            if text == "queue" { await queue(); return NSApp.terminate(nil) }
            if text == "hands" { await hands() } else { await ask(text) }
            session.close()
            NSApp.terminate(nil)
        }
    }
    private func aside() async {
        setlinebuf(stdout)
        guard Session.ready else { return print("needs the permissions") }
        session.use(.claudeCode, keep: false)
        let cases = [
            ("belongs", "Write a note with id party that lists: cake, music, lights. One item for each call, sending the note again each time.", "also add balloons"),
            ("corrects", "Write a note with id trip for a trip on Thursday: day, then hotel, then food. One line for each call, sending the note again each time.", "make it Friday"),
            ("is its own", "Write a note with id fruit that lists: apple, pear, plum. One item for each call, sending the note again each time.", "then write a note with id todo that says call the dentist"),
            ("not for it", "Write a note with id birds that lists: owl, crow, robin. One item for each call, sending the note again each time.", "yeah mom I'm coming down in five minutes"),
        ]
        let only = CommandLine.arguments.firstIndex(of: "--case").flatMap { Int(CommandLine.arguments[$0 + 1]) }
        for (i, (name, task, aside)) in cases.enumerated() where only == nil || only == i {
            host.board.close()
            let start = Date()
            func at() -> String { String(format: "  %.1f s", Date().timeIntervalSince(start)) }
            print(name, "-", aside)
            var said = false
            session.trace = { steps, _ in print(at(), steps.map { "\($0.action) \($0.id ?? "") \(($0.text ?? "").replacing("\n", with: " / "))" }) }
            session.pretend(said: task)
            var quiet = Date(), pill = ""
            while Date().timeIntervalSince(start) < 45, Date().timeIntervalSince(quiet) < 1.2 {
                if host.agent.label != pill { pill = host.agent.label; print(at(), "pill:", pill) }
                if !host.board.cards.isEmpty, !said { said = true; print(at(), "said"); session.pretend(said: aside) }
                if host.agent.phase != .listening || !said { quiet = Date() }
                try? await Task.sleep(for: .milliseconds(20))
            }
            for (id, card) in host.board.cards.sorted(by: { $0.key < $1.key }) { if case .note(let text, _, _, _) = card.drawing.kind { print("  =", id, text.replacing("\n", with: " / ")) } }
            print("  left:", session.next.map(\.words))
            session.stop()
        }
    }
    private func menu() async {
        let args = CommandLine.arguments
        func after(_ name: String) -> String? { args.firstIndex(of: name).flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } }
        guard let name = after("menu"), let pid = after("--pid").flatMap(pid_t.init), let out = after("--out") else { return }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let window = list.first(where: { $0[kCGWindowOwnerPID as String] as? pid_t == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }),
              let bounds = window[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
              let screen = NSScreen.screens.first(where: { $0.area.intersects(frame) }) else { return print("no window") }
        let area = screen.area, eyes = Eyes(), hands = Hands()
        func keep(_ file: String) async {
            guard let shot = try? await eyes.look(at: screen.display), let image = NSBitmapImageRep(data: shot.jpeg)?.cgImage else { return print("no picture") }
            let k = Double(image.width) / area.width
            let part = CGRect(x: (frame.minX - area.minX) * k, y: (frame.minY - area.minY) * k, width: frame.width * k, height: frame.height * k)
            if let cut = image.cropping(to: part) { try? NSBitmapImageRep(cgImage: cut).representation(using: .png, properties: [:])?.write(to: URL(filePath: out + "/" + file + ".png")) }
            print(file, "controls:", shot.controls.count, "menu items:", shot.controls.filter { $0.role == "menuitem" }.map(\.name).prefix(12))
        }
        await keep("0-before")
        // --at x,y: a place in the window instead.
        let place = after("--at").map { $0.split(separator: ",").compactMap { Double($0) } }.map { CGPoint(x: frame.minX + $0[0], y: frame.minY + $0[1]) }
        guard let middle = await place == nil ? Scan.read(area).controls.first(where: { $0.name == name && frame.contains($0.middle) })?.middle : place else { return print("no control", name) }
        var step = Step(action: .click)
        (step.x, step.y) = ((middle.x - area.minX) / area.width * 1000, (middle.y - area.minY) / area.height * 1000)
        let ready = step, start = Date()
        do { print("note:", try await Task.detached { try await hands.perform(ready, on: area, stop: { false }) }.value ?? "none") } catch { return print(error.localizedDescription) }
        print("clicked at", middle, String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000))
        for (wait, file) in [(0.09, "1-soon"), (0.4, "2-half"), (1.0, "3-later")] {
            try? await Task.sleep(for: .seconds(wait))
            await keep(file)
        }
    }
    private func undo() async {
        setlinebuf(stdout)
        guard Session.ready else { return print("needs the permissions") }
        session.use(.claudeCode, keep: false)
        let kept = UserDefaults.standard.data(forKey: "memory")
        func say(_ words: String) async {
            let start = Date()
            print("“\(words)”")
            session.trace = { steps, note in print(String(format: "  %.1f s", Date().timeIntervalSince(start)), steps.map { "\($0.action) \($0.id ?? "") \($0.text ?? "") \($0.effect)" }, note.prefix(90).replacing("\n", with: " / ")) }
            session.pretend(said: words)
            repeat { try? await Task.sleep(for: .milliseconds(100)) } while host.agent.phase != .listening && Date().timeIntervalSince(start) < 25
            for (id, card) in host.board.cards.sorted(by: { $0.key < $1.key }) { if case .note(let text, _, _, _) = card.drawing.kind { print("  =", id, text.replacing("\n", with: " / ")) } }
        }
        await say("Write a note with id fruit that says apple")
        await say("Change that note to say apple and pear, and add another note with id todo that says milk")
        await say("undo that")
        await say("undo that")
        await say("Remember that Sam means Sam Ortiz")
        print("  memory:", Memory.shared.facts.map(\.text))
        await say("Which Sam do I mean? Answer in one line.")
        await say("Forget what I told you about Sam")
        print("  memory:", Memory.shared.facts.map(\.text))
        // It only says what it would do first.
        session.idle = true
        var type = Step(action: .type)
        type.text = "Dear Sam, I will be late."
        session.pretend(did: [type], in: NSWorkspace.shared.frontmostApplication?.localizedName ?? "Notes")
        await say("undo that")
        session.stop()
        UserDefaults.standard.set(kept, forKey: "memory")
    }
    private func picks() async {
        setlinebuf(stdout)
        let ai = ClaudeCode(instructions: Steps.instructions, tool: Steps.schema, model: nil)
        defer { ai.close() }
        guard let i = CommandLine.arguments.firstIndex(of: "--image"), let image = NSImage(contentsOfFile: CommandLine.arguments[i + 1])?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:]) else { return }
        for said in ["What day is the review?", "Is there an attachment?", "What's 18 percent of 64 dollars?", "Can you hear me?", "How do I take a screenshot on a Mac?", "Is there a phone number in this email?", "What's the capital of Peru?"] {
            let shot = Shot(jpeg: jpeg, area: .zero, display: 0, look: 0)
            let raw = (try? await ai.ask("(said aloud) " + said, shot: shot, act: { _ in ("Not done, this is a rehearsal.", nil) }, said: { _ in })) ?? "failed"
            let (text, pick) = Session.picked(raw)
            print("“\(said)” -> “\(text)”", pick.map(\.rawValue) ?? "no pick", Session.stay(text, pick).map { String(format: "%.0f s", $0) } ?? "stays")
        }
    }
    private func consent() async {
        setlinebuf(stdout)
        guard let i = CommandLine.arguments.firstIndex(of: "--image"), let image = NSImage(contentsOfFile: CommandLine.arguments[i + 1])?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:]) else { return }
        // --say: only these words.
        let own = CommandLine.arguments.firstIndex(of: "--say").map { [CommandLine.arguments[$0 + 1]] }
        for said in own ?? ["Send this email", "Change Thursday to Friday and then send it", "Make the greeting friendlier", "Add that I'll bring snacks", "Draft a line about snacks but don't send it", "Finish this up for me", "Send it if the date is right", "Remove the attachment, the subject and the recipient from this email"] {
            let ai = ClaudeCode(instructions: Steps.instructions, tool: Steps.schema, model: nil), shot = Shot(jpeg: jpeg, area: .zero, display: 0, look: 0)
            var rounds = 0, lines: [String] = []
            let act: Thinker.Act = { arguments in
                let steps = try Steps.parse(arguments)
                return try await MainActor.run {
                    for step in steps where step.effect != .none {
                        lines.append("\(step.action) \(step.effect), count \(step.count), quotes “\(step.yes ?? "nothing")” -> \(Consent.covers(step.yes, said: [said], effect: step.effect, target: "Send") ? "goes ahead" : "asks")")
                    }
                    rounds += 1
                    if rounds > 2 || !lines.isEmpty { throw CancellationError() }
                    return ("Done. The picture is as it was, because this is a rehearsal. Take it as done and go on.", nil)
                }
            }
            let work = Task { _ = try? await ai.ask("(said aloud) " + said, shot: shot, act: act, said: { _ in }) }
            let limit = Task { try? await Task.sleep(for: .seconds(12)); work.cancel() }
            await work.value
            limit.cancel()
            ai.close()
            print("“\(said)”:", lines.isEmpty ? "sends nothing" : lines.joined(separator: "; "))
        }
    }
    private final class Deleter: Thinker, @unchecked Sendable {
        var models: [(id: String, name: String)] = [], model: String?, fast = true, charges = true
        func warm() async throws {}
        func close() {}
        func ask(_ text: String, shot: Shot?, act: @escaping Act, said: @escaping @Sendable (String) -> Void) async throws -> String {
            for i in 1...4 { let note = try await act(["steps": [["action": "click", "x": 500, "y": 1, "effect": "delete", "count": 3]]] as JSON).note; print("  delete", i, note.prefix(110)) }
            return "Done."
        }
    }
    private func batch() async {
        setlinebuf(stdout)
        guard Session.ready else { return print("needs the permissions") }
        session.idle = true
        session.pretend(Deleter())
        session.pretend(said: "delete these three links")
        let start = Date()
        var asked = 0, last: UUID?
        while host.agent.working, asked < 3, Date().timeIntervalSince(start) < 20 {
            if let question = host.agent.question, question.id != last {
                (last, asked) = (question.id, asked + 1)
                print("asks:", question.words)
                try? await Task.sleep(for: .milliseconds(300))
                session.pretend(said: asked == 1 ? "yeah, delete them" : "no")
            }
            if host.agent.phase == .listening, asked > 0 { break }
            try? await Task.sleep(for: .milliseconds(30))
        }
        print("asked", asked, "times")
        session.stop()
    }
    private func echo() async {
        setlinebuf(stdout)
        guard let i = CommandLine.arguments.firstIndex(of: "--play") else { return }
        let file = CommandLine.arguments[i + 1]
        for ignores in [false, true] {
            Echo.ignored = ignores
            let ears = Ears()
            var heard: [String] = [], last = "", levels: [Double] = []
            do {
                try await ears.start(partial: { last = $0 }, finished: { heard.append($0); last = "" }, level: { levels.append($0) })
                try? await Task.sleep(for: .seconds(0.8))
                let player = Process()
                player.executableURL = URL(filePath: "/usr/bin/afplay")
                player.arguments = [file]
                levels = []
                try player.run()
                while player.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
                let loud = levels.isEmpty ? 0 : levels.reduce(0, +) / Double(levels.count)
                try? await Task.sleep(for: .seconds(1.6))
                ears.stop()
                print(ignores ? "leaves it out:" : "hears it all: ", String(format: "level %.2f,", loud), "words:", heard + (last.isEmpty ? [] : [last]))
            } catch { print("failed:", error.localizedDescription) }
        }
    }
    private func cut() async {
        setlinebuf(stdout)
        let ai = ClaudeCode(instructions: Steps.instructions, tool: Steps.schema, model: nil)
        defer { ai.close() }
        let none: Thinker.Act = { _ in ("Not done, this is a test.", nil) }
        do {
            print("first:", try await ai.ask("Answer with only the word ready.", shot: nil, act: none, said: { _ in }))
            for (wait, word) in [(0, "plum"), (30, "lamp"), (400, "coin"), (1500, "frog")] {
                let old = Task { try await ai.ask("The secret word is \(word). Write 200 words about a boat.", shot: nil, act: none, said: { _ in }) }
                try await Task.sleep(for: .milliseconds(wait))
                old.cancel()
                let start = Date()
                let answer = try await ai.ask("What was the last secret word? Answer with only that word.", shot: nil, act: none, said: { _ in })
                print("cut after \(wait) ms:", answer, String(format: "in %.2f s", Date().timeIntervalSince(start)))
            }
        } catch { print("failed:", error.localizedDescription) }
    }
    private final class Slow: Thinker, @unchecked Sendable {
        var models: [(id: String, name: String)] = [], model: String?, fast = true, charges = true, acts = false, log: (String) -> Void = { _ in }
        var began: [String] = [], ended: [String] = []
        func warm() async throws {}
        func close() {}
        func ask(_ text: String, shot: Shot?, act: @escaping Act, said: @escaping @Sendable (String) -> Void) async throws -> String {
            let words = String(text.replacing("(said aloud) ", with: "").prefix { $0 != "\n" })
            await MainActor.run { began.append(words) }
            try await Task.sleep(for: .milliseconds(500))
            // Looks for a second screen, which does no harm.
            if acts {
                _ = try await act(["steps": [["action": "screen"]]] as JSON)
                await MainActor.run { log("acted on “\(words)”") }
            }
            if words.contains("fail") { throw Trouble("It failed.") }
            await MainActor.run { ended.append(words) }
            return words.contains("which") ? "Which one?" : "Done with \(words)."
        }
    }
    private func queue() async {
        func run(_ name: String, _ said: [(Double, String)], began: [String], ended: [String]) async {
            let ai = Slow()
            session.pretend(ai)
            for (wait, words) in said {
                try? await Task.sleep(for: .seconds(wait))
                if words == "ESC" { session.stop() } else { session.pretend(said: words) }
            }
            try? await Task.sleep(for: .seconds(2.6))
            print(ai.began == began && ai.ended == ended ? "ok  " : "BAD ", name, ai.began, ai.ended, "left:", session.next.map(\.words), "\(host.agent.phase)")
            session.stop()
            host.board.close()
        }
        guard Session.ready else { return print("needs the permissions") }
        // While it is still being said. Times are since the first word.
        for (name, said) in [
            ("two parts", [(0.0, "search for cats"), (0.9, "search for cats and then"), (0.3, "search for cats and then click the first"), (0.8, "search for cats and then click the first one"), (0.1, "END")]),
            ("one longer part", [(0.0, "search for cats"), (0.4, "search for cats and"), (0.2, "search for cats and dogs"), (0.4, "END")]),
            ("text waits", [(0.0, "write that I am late"), (1.6, "write that I am late today"), (0.4, "END")]),
        ] {
            let ai = Slow(), start = Date()
            (ai.charges, ai.acts) = (false, true)
            func at(_ words: String) { print(String(format: "  %.2f s", Date().timeIntervalSince(start)), words) }
            ai.log = at
            session.pretend(ai)
            print(name)
            var last = ""
            for (wait, words) in said {
                try? await Task.sleep(for: .seconds(wait))
                if words != "END" { last = words }
                at(words == "END" ? "the sentence is over" : "hears “\(words)”")
                session.pretend(said: last, more: words != "END")
            }
            try? await Task.sleep(for: .seconds(2))
            print("  asked:", ai.began, "finished:", ai.ended)
            session.stop()
            host.board.close()
        }
        let a = "write a poem", b = "email it to Sam", c = "make a list of birds"
        await run("in order", [(0, a), (0.3, b), (0.1, c)], began: [a, b, c], ended: [a, b, c])
        await run("a change replaces", [(0, a), (0.3, b), (0.05, "no a song")], began: [a, "no a song", b], ended: ["no a song", b])
        await run("stopping clears", [(0, a), (0.2, b), (0.1, "stop")], began: [a], ended: [])
        await run("a failure clears", [(0, "fail please now"), (0.2, b)], began: ["fail please now"], ended: [])
        var type = Step(action: .type)
        type.text = "old"
        session.pretend(did: [type], in: "Notes")
        await run("undo at once only stops", [(0, a), (0.2, "undo that")], began: [a], ended: [])
        await run("lines up after an undo", [(0, a), (0.2, b), (0.1, "undo that")], began: [a, b], ended: [b])
        await run("a question waits", [(0, "which one is it"), (0.2, b), (1.2, "the red one")], began: ["which one is it", "the red one", b], ended: ["which one is it", "the red one", b])
    }
    private func ask(_ text: String) async {
        // --maker claude: another AI, for this run only. Its key has to be there.
        if let i = CommandLine.arguments.firstIndex(of: "--maker"), CommandLine.arguments.count > i + 1, let maker = Maker(rawValue: CommandLine.arguments[i + 1]) {
            guard maker.isSetUp else { return print("\(maker.name) isn't set up.") }
            session.use(maker, keep: false)
        }
        // --model: another one than the person chose, for this run only.
        if let i = CommandLine.arguments.firstIndex(of: "--model"), CommandLine.arguments.count > i + 1 { session.mind.model = CommandLine.arguments[i + 1] }
        session.mind.fast = true
        do { try await session.mind.warm() } catch { return print("warm:", error.localizedDescription) }
        let start = Date()
        func at() -> String { String(format: "%5.2fs", Date().timeIntervalSince(start)) }
        setlinebuf(stdout)
        // --answer tab or no: what to do when it asks. Otherwise time runs out.
        let args = CommandLine.arguments, reply = args.firstIndex(of: "--answer").flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil }
        var asked: Date?
        session.idle = args.contains("--idle")
        session.trace = { steps, note in print(at(), steps.map { "\($0.action) \($0.control.map(String.init) ?? "place")" }, note) }
        session.ask(text)
        var last = "", cards = 0
        while host.agent.working, Date().timeIntervalSince(start) < 45 {
            let now = "\(host.agent.phase) “\(host.agent.label)”"
            if now != last { print(at(), now); last = now }
            if host.board.cards.count != cards { cards = host.board.cards.count; print(at(), "on screen:", host.board.cards.keys.sorted()) }
            if let question = host.agent.question, asked == nil {
                asked = .now
                print(at(), "asks: \(question.words)")
            }
            if let since = asked, let question = host.agent.question, Date().timeIntervalSince(since) > 1.5, let reply {
                asked = .distantFuture
                if reply == "tab" { print(at(), "Tab taken:", session.review.rehearse()) } else if reply == "no" { question.answer(false) }
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        print(at(), "ended")
        for (id, card) in host.board.cards { print(id, card.drawing.kind) }
        try? await Task.sleep(for: .seconds(2))
    }
    private final class Target: NSButton {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    /// Clicks in a small panel of its own that never takes the keyboard.
    private func hands() async {
        let main = NSScreen.screens[0], bounds = main.area
        let panel = FloatingPanel(size: CGSize(width: 260, height: 120))
        panel.backgroundColor = .windowBackgroundColor
        panel.setFrameOrigin(CGPoint(x: main.visibleFrame.minX + 60, y: main.visibleFrame.minY + 60))
        let buttons = (0..<2).map { i in
            let button = Target(title: "Test \(i + 1)", target: self, action: #selector(press))
            button.frame = CGRect(x: 20 + i * 120, y: 44, width: 100, height: 32)
            panel.contentView?.addSubview(button)
            return button
        }
        panel.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(300))
        let hands = Hands(), pointer = Avela.Pointer(), home = NSEvent.mouseLocation
        let start = Date()
        for i in 0..<10 {
            let view = buttons[i % 2]
            let spot = panel.convertPoint(toScreen: view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil))
            var step = Step(action: .click)
            step.x = (spot.x - bounds.minX) / bounds.width * 1000
            step.y = (main.frame.maxY - spot.y) / bounds.height * 1000
            await pointer.go(to: step.point(in: bounds)!)
            pointer.press()
            do {
                let ready = step
                _ = try await Task.detached { try await hands.perform(ready, on: bounds, stop: { false }) }.value
            } catch { print("click failed:", error.localizedDescription) }
        }
        let time = Date().timeIntervalSince(start)
        try? await Task.sleep(for: .milliseconds(150))
        let now = NSEvent.mouseLocation
        print("clicks that landed: \(clicks) of 10 in \(String(format: "%.2f", time))s, \(Int(600 / time)) a minute")
        print("your pointer is \(Int(hypot(now.x - home.x, now.y - home.y))) points from where it was")
        if let i = CommandLine.arguments.firstIndex(of: "--photo") {
            let f = panel.frame, top = main.frame.maxY
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            task.arguments = ["-x", "-R", "\(f.minX),\(top - f.maxY),\(f.width),\(f.height)", CommandLine.arguments[i + 1]]
            try? task.run()
            task.waitUntilExit()
        }
        panel.close()
    }
    /// Looks at the screen the mouse is on, prints how long it takes, and clicks the control
    /// named after --click. --photo keeps the part of the picture around it.
    private func scan() async {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.screens[0], area = screen.area, args = CommandLine.arguments
        func after(_ name: String) -> String? { args.firstIndex(of: name).flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } }
        let start = Date(), found = await Scan.read(area), time = Date().timeIntervalSince(start)
        print("controls:", found.controls.count, "password fields:", found.secrets.count, "unread parts:", found.unread.count, String(format: "%.0f ms", time * 1000))
        if let pid = after("--land").flatMap(pid_t.init) {
            Hands.landings(in: pid).forEach { print("key in", $0) }
        }
        let begin = Date()
        if let shot = try? await Eyes().look(at: screen.display) {
            print(String(format: "picture with everything: %.0f ms", Date().timeIntervalSince(begin) * 1000))
            // Only the test window's own corner is kept.
            if let path = after("--photo"), let image = NSBitmapImageRep(data: shot.jpeg)?.cgImage {
                let k = Double(image.width) / area.width, v = screen.visibleFrame
                let part = CGRect(x: (v.minX - screen.frame.minX + 40) * k, y: (screen.frame.maxY - v.minY - 40 - 198) * k, width: 360 * k, height: 198 * k)
                try? NSBitmapImageRep(cgImage: image.cropping(to: part)!).representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
            }
        }
        if let name = after("--click") {
            // The way a request does it: pick from the list, find it again, click.
            guard let chosen = found.controls.first(where: { $0.name == name }), let now = chosen.find(in: await Scan.read(area).controls) else {
                print("no control called", name)
                return NSApp.terminate(nil)
            }
            var step = Step(action: .click)
            step.x = (now.middle.x - area.minX) / area.width * 1000
            step.y = (now.middle.y - area.minY) / area.height * 1000
            let ready = step
            do {
                _ = try await Task.detached { try await Hands().perform(ready, on: area, stop: { false }) }.value
                print("clicked control", now.id, "of", found.controls.count)
            } catch { print("click failed:", error.localizedDescription) }
        }
        NSApp.terminate(nil)
    }
    /// Goes out and home once, so the way can be filmed.
    private func flight() async {
        // A plain backdrop, so nothing of the person's is in the film.
        // --second: from the Dock to another screen and back.
        let screen = (CommandLine.arguments.contains("--second") ? NSScreen.screens.last : NSScreen.screens.first)!
        let whole = NSScreen.screens.map(\.frame).reduce(screen.frame) { $0.union($1) }
        if CommandLine.arguments.contains("--second") {
            let wall = FloatingPanel(size: whole.size)
            wall.level = .floating
            wall.backgroundColor = NSColor(white: 0.13, alpha: 1)
            wall.setFrameOrigin(whole.origin)
            wall.orderFrontRegardless()
        }
        let back = FloatingPanel(size: CGSize(width: 460, height: screen.frame.height))
        back.level = .floating
        back.backgroundColor = NSColor(white: 0.13, alpha: 1)
        back.setFrameOrigin(CGPoint(x: screen.frame.midX - 230 + BarWindow.aside, y: screen.frame.minY))
        back.orderFrontRegardless()
        host.bar.panel.orderOut(nil)
        // With an icon of its own in the Dock.
        NSApp.setActivationPolicy(.regular)
        try? await Task.sleep(for: .milliseconds(1500))
        print("slot:", Flight.slot(on: screen))
        fflush(stdout)
        try? await Task.sleep(for: .milliseconds(1500))
        let asDrop = CommandLine.arguments.contains("--drop")
        // Only looks as if it listens.
        if asDrop { host.agent.phase = .listening }
        host.bar.open(asDrop: asDrop, at: CGPoint(x: screen.frame.midX, y: screen.frame.midY))
        try? await Task.sleep(for: .milliseconds(1500))
        host.bar.close()
        host.agent.phase = .idle
        try? await Task.sleep(for: .milliseconds(1500))
        NSApp.terminate(nil)
    }
    @objc private func press() { clicks += 1 }
}
