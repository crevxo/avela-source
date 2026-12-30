import AppKit

/// Runs a request from the first word to the answer.
@MainActor
final class Session {
    private let agent: Agent, board: Board
    private(set) var mind = Session.thinker(.chosen)
    /// Always the one that was chosen. If its key is gone it says so, and nothing goes
    /// to another company instead.
    static func thinker(_ maker: Maker) -> any Thinker {
        if maker == .claudeCode {
            let claude = ClaudeCode(instructions: Steps.instructions, tool: Steps.schema, model: maker.savedModel)
            claude.restoreFallback(from: .standard)
            return claude
        }
        if maker != .chatGPT { return Keyed(maker, instructions: Steps.instructions, tool: Steps.schema) }
        let mind = Mind(instructions: Steps.instructions, tool: Steps.schema)
        mind.model = Maker.chatGPT.savedModel
        return mind
    }
    /// Another AI from now on.
    func use(_ maker: Maker, keep: Bool = true) {
        stop()
        let fast = mind.fast
        mind.close()
        if keep { Maker.chosen = maker }
        mind = Self.thinker(maker)
        mind.fast = fast
        warm()
    }
    let live = Live(instructions: Steps.instructions, tool: Steps.schema, key: LiveKey.live.read)
    private let eyes = Eyes(), hands = Hands(), ears = Ears()
    private var takeover: Takeover { hands.takeover }
    private var task: Task<Void, Never>?
    private var turn = 0
    private var voice = false
    /// Counts starts, so that an old one can't touch a newer one.
    private var listens = 0
    private var acted = false
    /// The last picture the AI got.
    private var seen: Int?
    private var picture: Picture?
    /// The list the AI chooses from by number.
    private var controls: [Control] = []
    /// The person used the Mac since that picture, so it may be out of date.
    private var touched: Takeover.Act?
    private var refused = 0
    /// Why a quick command gave way to the person's mouse.
    private var gaveWay: String?
    /// Something on the screen moves by itself, such as a video.
    private var moving = false
    /// The AI restyled or rewrote the answer itself in this request.
    private var restyled = false
    private var typing = false
    private var signedIn = false
    private var clicked: CGPoint?
    /// Where a menu was just opened. A key that the person presses can close it again.
    private var menuAt: CGPoint?
    /// The person's last words, until they have been used as a go-ahead.
    private var asked = ""
    /// What the person said for this request, and how often a yes in it was used.
    private var spoken: [String] = [], used: [String: Int] = [:]
    /// The yes that the next step goes by. It's used up once that is done.
    private var using: String?
    /// One yes for all: “delete these three links”. How many are left, and in which app.
    private struct Grant { let effect: Step.Effect, app: String; var left: Int }
    private var grant: Grant?, granted = false
    /// This step only makes sure of the one before, in a dialog.
    private var confirming = false
    /// The last of these steps that was done. The dialog that makes sure of it isn't new.
    private var sealed: (effect: Step.Effect, app: String, at: Date)?
    /// What was said while it worked. The AI gets to see it and takes in what belongs to
    /// its task. Everything else comes after that, in this order.
    struct Said { let id: Int, words: String; var told = false }
    private(set) var next: [Said] = []
    private var saids = 0
    /// The person said something the AI doesn't know of yet.
    private var hasNews: Bool { next.contains { !$0.told } }
    /// When Avela last asked them something. Short words are the answer to that.
    private var wondered: ContinuousClock.Instant?
    private var wondering: Bool { wondered.map { $0.duration(to: .now) < .seconds(90) } ?? false }
    private let chats = Chats()
    /// What was done, for “undo that”, and the request it belongs to.
    private var trail = Trail(), errand = 0
    /// Taking something back isn't written down, or saying it twice would do it again.
    private var undoing = false
    /// The AI does this one, and not a quick command.
    private var thinks = false
    /// The person's last requests. Only what they said themselves is remembered.
    private var saidLately: [String] = []
    var showMemory: () -> Void = {}
    /// When this request began. A reply in a chat only counts after that.
    private var askedAt = Date.now
    let review = Review()
    /// For trials: the steps and what came of them.
    var trace: (([Step], String) -> Void)?
    /// For trials: say what would be done, but do nothing.
    var idle = false
    /// The last question ran out of time.
    private var late = false
    let pointer = Pointer()
    /// A request that began before the sentence was over. Nothing it wants to do
    /// happens until the person has finished and really said that.
    private var early: String?
    /// A phrase that already ran from its partial words.
    private var spent: String?
    private var guess: Task<Void, Never>?
    /// The words of the sentence that is being said that are taken care of. While there
    /// are some, the person still talks.
    private var settled: [String] = []
    private var changed = ContinuousClock.now
    /// Directions said in a row, how many of this phrase are done, and who does them.
    private var queue: [Step] = [], moved = 0
    private var pumping: Task<Void, Never>?
    /// The screen a request started on. It stays the same until it ends.
    private var screen: NSScreen
    var currentScreen: () -> NSScreen? = { nil }
    var needsSetup: () -> Void = {}
    var showGuide: () -> Void = {}
    var showSettings: () -> Void = {}
    /// Asked to turn off. It happens once the work is done.
    private var offWait = false
    private var settingsWait = false
    /// While Avela clicks, its own bar must not be in the way.
    var stepAside: (Bool) -> Void = { _ in }
    var letGo: () -> Void = {}
    private var answered = Date.distantPast

    init(_ agent: Agent, _ board: Board) {
        self.agent = agent
        self.board = board
        screen = NSScreen.main ?? NSScreen.screens[0]
        agent.submit = { [weak self] in self?.ask($0) }
        agent.listen = { [weak self] in self?.listen() }
        agent.stop = { [weak self] in self?.stop() }
        agent.tap = { [weak self] in self?.tapped() }
        // Only Tab or a click on the question ends the mouse wait.
        review.onApproval = { [takeover] in takeover.answer() }
        takeover.onPerson = { [weak self] act in
            let when = Date.now
            Task { @MainActor in self?.interrupted(act, at: when) }
        }
        ClaudeCode.switched = { [weak self] in self?.say("Claude’s limit is reached. Using ChatGPT now") }
        live.spent = { Budget.add($0) }
        live.mayGoOn = { Budget.left }
        takeover.onEscapeTwice = { [weak self] in
            Task { @MainActor in self?.stop() }
        }
    }
    /// When it stops listening by itself. Whatever it hears can become a request,
    /// and every request uses some of the plan.
    enum Rest: String, CaseIterable {
        case never = "When I stop it", task = "After a task", quiet = "After a quiet minute"
        static var chosen: Rest {
            get { UserDefaults.standard.string(forKey: "rest").flatMap(Rest.init) ?? .quiet }
            set { UserDefaults.standard.set(newValue.rawValue, forKey: "rest") }
        }
    }
    /// The last time something was said or done.
    private var stirred = ContinuousClock.now
    private var resting: Task<Void, Never>?
    /// A task is over when something was done or answered. A question back to the
    /// person needs their answer, and words that weren't meant for it are no task.
    nonisolated static func isOver(_ reply: String, acted: Bool) -> Bool {
        let reply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        return (acted || !reply.isEmpty) && !reply.hasSuffix("?")
    }
    private func restWhenQuiet() {
        resting?.cancel()
        resting = Task {
            while !Task.isCancelled, voice {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
                if task != nil || agent.question != nil || agent.signingIn { stirred = .now }
                // Also when no task ever came.
                if Rest.chosen != .never, stirred.duration(to: .now) > .seconds(60) { return stop() }
            }
        }
    }
    /// Leaves a moment to go on talking.
    private func restAfterTask() {
        let since = ContinuousClock.now
        stirred = since
        guard voice, Rest.chosen == .task else { return }
        Task {
            try? await Task.sleep(for: .seconds(3))
            if voice, task == nil, stirred == since { stop() }
        }
    }
    /// Live is on, has a key, and hasn't used up this month's money.
    static var wantsLive: Bool {
        get { UserDefaults.standard.bool(forKey: "live") }
        set { UserDefaults.standard.set(newValue, forKey: "live") }
    }
    private var usesLive: Bool { Self.wantsLive && Budget.left && LiveKey.live.exists }
    /// Settled when listening starts, so that it can't change in the middle.
    private var isLive = false
    static var ready: Bool { Eyes.allowed && Hands.allowed }

    /// Connects ahead of time, so the first request doesn't wait for it.
    func warm() {
        Task { try? await mind.warm() }
    }

    func listen() {
        guard !voice else { return }
        guard Self.ready else { return needsSetup() }
        voice = true
        stirred = .now
        restWhenQuiet()
        listens += 1
        let mine = listens
        agent.heard = ""
        // It can also start to listen while it works on something that was typed.
        if task == nil { agent.phase = .connecting }
        takeover.start()
        // Live would replace what another AI is doing.
        isLive = usesLive && task == nil
        if Self.wantsLive, !Budget.left { say("Live reached this month’s limit") }
        let live = live
        // The main queue keeps the pieces in order. Tasks wouldn't promise that.
        let pass: @Sendable (Data) -> Void = { piece in
            DispatchQueue.main.async { MainActor.assumeIsolated { live.hear(piece) } }
        }
        ears.raw = isLive ? pass : nil
        ears.lost = { [weak self] in
            self?.deafen()
            self?.say("I can’t hear you any more. Try again.")
        }
        warm()
        Task {
            guard await Ears.ask() else {
                guard mine == listens, voice else { return }
                deafen()
                return say("Turn on the microphone in System Settings")
            }
            guard mine == listens, voice else { return }
            do {
                try await ears.start(
                    partial: { [weak self] in self?.hear($0) },
                    finished: { [weak self] in self?.heard($0) },
                    level: { [weak self] in self?.agent.level = $0 }
                )
                guard mine == listens, voice else { return }
                if agent.phase == .connecting { agent.phase = .listening }
                Sounds.shared.play(.start)
            } catch {
                // Stopped by the person while it was starting. That's no problem.
                guard mine == listens, voice, !(error is CancellationError) else { return }
                deafen()
                say(error.localizedDescription)
            }
        }
    }
    /// The first part of a sentence is settled once the person goes on to the next.
    private func claim(_ words: String) {
        guard !isLive, let first = early ?? spent, let count = Hearing.done(first, in: words) else { return }
        settled += Hearing.first(count, of: words)
        (early, spent) = (nil, nil)
    }
    private func rest(_ all: String) -> String {
        if let rest = Hearing.rest(of: all, after: settled) { return rest }
        // Something else is being said by now.
        settled = []
        return all
    }
    private func hear(_ all: String) {
        guard voice else { return }
        (stirred, changed) = (.now, .now)
        claim(rest(all))
        let words = rest(all)
        guard !words.isEmpty else { return }
        // “Stop” doesn't wait for the end of the sentence.
        if task != nil, Self.isStop(words) { return halt() }
        guess?.cancel()
        // The next part waits for the first one.
        if !settled.isEmpty, task != nil { return }
        if task == nil, agent.question == nil, !wondering, let moves = Quick.moves(words) { return move(moves, over: false) }
        if isLive, task == nil, !Budget.left { leaveLive() }
        if isLive, Self.bare(words) != spent {
            // The line opens with the first words, so it's there by the end of the clause.
            do { try live.wake() } catch {
                isLive = false
                say(error.localizedDescription)
            }
        }
        // Live takes the next clause while it still works on the one before.
        guard !Settings.wanted(words), !Guide.wanted(words), !Memory.wanted(words), !Trail.wanted(words), task == nil || isLive, agent.question == nil, !agent.signingIn, Self.bare(words) != spent, Hearing.pause(after: words) < 1 else { return }
        guess = Task {
            // Once the words hold still, they are probably all of them.
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, voice, task == nil || isLive else { return }
            if isLive, quick(words) == nil {
                spent = Self.bare(words)
                ask(words)
                // “Send it” could still become “send it tomorrow”.
                asked = ""
                return
            }
            // There may be more to come, so only what does no harm runs now.
            if let step = quick(words) {
                guard step.action == .scroll || step.action == .open else { return }
                spent = Self.bare(words)
                run(step, words)
            } else if !mind.charges, words.split(separator: " ").count > 2 {
                // A guess that turns out wrong would cost money there.
                ask(words, early: true)
            }
        }
    }
    private func heard(_ all: String) {
        guard voice else { return }
        agent.heard = ""
        guess?.cancel()
        claim(rest(all))
        let words = rest(all), goesOn = !settled.isEmpty
        defer { settled = [] }
        if words.isEmpty { return }
        if task == nil, agent.question == nil, !wondering, let moves = Quick.moves(words) { return move(moves, over: true) }
        moved = 0
        let said = Self.bare(words)
        defer { spent = nil }
        if said == spent {
            // Not once it is over, or it would count for the next request.
            if task != nil { asked = words }
            return
        }
        // A request that runs without Live leaves its sound behind.
        if isLive, quick(words) != nil || Settings.wanted(words) || Guide.wanted(words) || Memory.wanted(words) || Trail.wanted(words) || Self.isStop(words) || agent.question.map({ Self.answer(words, to: $0.words) != nil }) == true { live.forget() }
        if let early, Self.bare(early) == said { return confirm(words) }
        if Self.isOff(words) || Self.isEnd(words) { return stop() }
        if agent.signingIn {
            if ["done", "go on", "continue", "i'm done", "im done", "okay", "ok", "i'm in"].contains(said) { signedIn = true }
            if !Self.isStop(words) { return }
        }
        if Self.isStop(words) { return task == nil ? stop() : halt() }
        if let question = agent.question {
            switch Self.answer(words, to: question.words) {
            case true? where !question.keyOnly: return question.answer(true)
            case false?: return question.answer(false)
            // Said yes to paying or deleting, which takes the key.
            case true?: return
            // Anything else changes the request, so what was asked about is off.
            case nil: question.answer(false)
            }
        } else if waits(words) {
            saids += 1
            next.append(Said(id: saids, words: words))
            // The other half of one sentence is nothing to talk about.
            if goesOn { return }
            // The pill tells what comes of it, as soon as the AI knows.
            return Sounds.shared.play(.heard)
        }
        ask(words)
    }
    /// Whether this comes after what it does now. Live takes in what is said by itself.
    private func waits(_ words: String) -> Bool {
        task != nil && early == nil && spent == nil && !isLive && !Self.isChange(words)
            && !Settings.wanted(words) && !Guide.wanted(words) && !Memory.wanted(words) && !Trail.wanted(words) && !Self.isClear(words)
    }
    /// Said about what it does right now, so it can't wait.
    nonisolated static func isChange(_ words: String) -> Bool {
        let said = bare(words)
        return Trail.wanted(words) || ["no", "nope", "wait", "actually", "hold on", "hang on", "not", "i meant", "i mean", "i said", "forget", "never mind", "nevermind", "don't", "dont", "stop", "cancel", "instead"].contains { said == $0 || said.hasPrefix($0 + " ") }
            || said.hasSuffix(" instead")
    }
    /// Takes the next one, once the one before is over.
    private func goOn() {
        guard task == nil, !next.isEmpty else { return }
        let said = next.removeFirst()
        ask(said.words, told: said.told)
    }
    /// What was said since the last step, for the AI.
    private func news() -> String {
        let new = next.filter { !$0.told }
        for i in next.indices { next[i].told = true }
        return new.isEmpty ? "" : "\n\nWhile you worked, the person said:\n" + new.map { "s\($0.id): \($0.words)" }.joined(separator: "\n")
            + "\n(If it corrects or adds to this task, put include with its id first in your next call and work it in. If it is a task of its own, put later with its id first and go on.)"
    }
    /// Presses each direction once, as soon as it's certain. The last word can still
    /// change while it's being said, so it waits for a moment of quiet.
    private func move(_ moves: [Step], over: Bool) {
        // Fewer than before means that a new phrase began.
        if moves.count < moved { moved = 0 }
        let sure = over ? moves.count : moves.count - 1
        if sure > moved {
            queue += moves[moved..<sure]
            moved = sure
            pump()
        }
        if over { return moved = 0 }
        guess = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, voice, moves.count > moved else { return }
            queue += moves[moved...]
            moved = moves.count
            pump()
        }
    }
    private func pump() {
        guard pumping == nil, Self.ready else { return }
        letGo()
        let hands = hands, area = (currentScreen() ?? screen).area
        pumping = Task {
            // “Undo that” can't mean what was before those any more.
            trail.forget()
            while !queue.isEmpty, voice {
                let step = queue.removeFirst()
                lately = (step, .now)
                _ = try? await Task.detached { try await hands.perform(step, on: area, stop: { false }) }.value
                try? await Task.sleep(for: .milliseconds(40))
            }
            queue = []
            pumping = nil
        }
    }
    private func confirm(_ words: String) {
        saidLately = saidLately.suffix(5) + [words]
        spoken.append(words)
        asked = words
        early = nil
        // Never the person's own words. The AI finds a short name for it.
        agent.title = ""
        agent.phase = .thinking
        Sounds.shared.play(.heard)
    }

    func ask(_ text: String, early guessed: Bool = false, plain: Bool = false, told: Bool = false, undo: [Trail.Done] = []) {
        if !guessed, undo.isEmpty, Trail.wanted(text) { return takeBack(text) }
        if !guessed, Memory.wanted(text) {
            if early != nil || spent != nil { halt() }
            return showMemory()
        }
        if !guessed, Guide.wanted(text) {
            if early != nil || spent != nil { halt() }
            return showGuide()
        }
        if !guessed, Settings.wanted(text) || Self.isClear(text) {
            // The first words of it may have started a request of their own.
            if early != nil || spent != nil { halt() }
            return Self.isClear(text) ? board.close() : showSettings()
        }
        // The bar stays out. Only Put Away sends it to the Dock.
        if !guessed, Self.isOff(text) { return stop() }
        guard Self.ready else { return needsSetup() }
        if !guessed {
            if !plain, task == nil || early != nil, let step = quick(text) { return run(step, text) }
        }
        // It may have clicked already when the sentence turned out to be longer.
        let begun = early != nil && acted
        if !begun { errand += 1 }
        (undoing, thinks) = (!undo.isEmpty, true)
        task?.cancel()
        lately = nil
        wondered = nil
        agent.question?.answer(false)
        turn += 1
        let mine = turn
        Current.turn = mine
        askedAt = .now
        // A guess isn't what they said yet.
        asked = guessed ? "" : text
        (spoken, used, grant, sealed) = ([], [:], nil, nil)
        acted = false
        early = guessed ? text : nil
        if !guessed { confirm(text) }
        screen = currentScreen() ?? screen
        letGo()
        takeover.start()
        task = Task {
            do {
                await face()
                try check(mine)
                let shot = try await eyes.look(at: screen.display)
                seen = shot.look
                picture = Picture(shot)
                controls = shot.controls
                touched = nil
                refused = 0
                moving = false
                restyled = false
                let list = (undo.isEmpty ? "" : Trail.ask(undo)) + Memory.shared.ledger + others() + Control.list(shot.controls, on: shot.area)
                let act: Mind.Act = { [weak self] arguments in
                    guard let self else { throw CancellationError() }
                    // Opening an app is safe before the sentence is over. The rest is once it
                    // is clear what they want, unless it sends, pays or deletes.
                    let steps = try Steps.parse(arguments), harmless = steps.allSatisfy { $0.effect == .none }
                    if !harmless || !steps.allSatisfy({ $0.action == .open }) { try await self.certain(mine, harmless: harmless) }
                    let (note, shot) = try await self.act(arguments, mine)
                    return (note + (await self.news()), shot)
                }
                let said: @Sendable (String) -> Void = { [weak self] words in
                    Task { @MainActor in self?.write(words, mine) }
                }
                let words = (voice ? "(said aloud) \(text)" : text) + (begun ? "\n\n(You began before they had finished saying this. Part of it may be done already, so look first and only do what is missing. Not said by the user)" : "")
                    + (told ? "\n\n(They said this while you did the task before. If you did it as part of that already, answer with an empty message. Not said by the user)" : "")
                var reply: String
                do {
                    reply = voice && isLive
                        ? try await live.ask(text, spoken: true, more: board.ledger + list, shot: shot, act: act, said: said)
                        : try await mind.ask(words + board.ledger + list, shot: shot, act: act, said: said)
                } catch is Live.OverLimit {
                    // The rest goes on with the plan, from where it is now.
                    try check(mine)
                    leaveLive()
                    let now = try await settled()
                    let rest = "\n\n(Part of this may be done already. Look first, and only do what is missing.)"
                    reply = try await mind.ask(words + rest + board.ledger + (undo.isEmpty ? "" : Trail.ask(undo)) + Memory.shared.ledger + Control.list(now.controls, on: now.area), shot: now, act: act, said: said)
                }
                try await certain(mine)
                write(reply, mine, done: true)
                reply = Self.picked(reply).text
                end()
                if acted { Sounds.shared.play(.done) }
                if reply.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?") { wondered = .now }
                // A question comes first. What is said then is the answer to it.
                if !wondering, !next.isEmpty { goOn() } else if Self.isOver(reply, acted: acted) { restAfterTask() }
            } catch is CancellationError {
                if mine == turn { end() }
            } catch {
                guard mine == turn, (try? await certain(mine)) != nil else { return }
                end()
                Sounds.shared.play(.trouble)
                // They may build on this one.
                let left = next.isEmpty ? "" : "\n\nI haven’t started on what you asked for after that."
                next = []
                show(error.localizedDescription + left)
            }
        }
    }
    /// This month's money is used up. The other AI takes over.
    private func leaveLive() {
        isLive = false
        live.close()
        show("Live reached this month’s limit, so \(Maker.chosen.name) takes over.")
    }
    /// Waits until the person has finished the sentence this was guessed from.
    private func certain(_ mine: Int, harmless: Bool = false) async throws {
        while let words = early {
            // In a loud room the end comes late. Words that stay the same are enough.
            if harmless, Hearing.isWhole(words), changed.duration(to: .now) > .milliseconds(600) { break }
            try check(mine)
            try await Task.sleep(for: .milliseconds(15))
        }
        try check(mine)
    }
    /// What ran last without the AI. “Again” and “a little more” go back to it, for a
    /// while and until something else is asked.
    private var lately: (step: Step, at: ContinuousClock.Instant)?
    private func quick(_ words: String) -> Step? {
        if wondering { return nil }
        let step = Quick.step(words, after: lately.flatMap { $0.at.duration(to: .now) < .seconds(90) ? $0.step : nil })
        // “Put it back” can be about anything, unless a window has just moved.
        if step?.action == .window, step?.text == Windows.Place.back.rawValue, !Windows.justMoved { return nil }
        return step
    }
    /// What the pill says while one of those runs.
    nonisolated static func name(of step: Step) -> String {
        switch step.action {
        case .scroll: "Scrolling"
        case .click, .doubleClick, .rightClick: "Clicking"
        case .type: "Typing"
        case .open: "Opening \(step.text?.capitalized ?? "it")"
        case .window: "Moving the window"
        default: "Working"
        }
    }
    /// Does one thing at once, without asking the AI.
    private func run(_ said: Step, _ words: String, undo: Bool = false) {
        halt(keeps: true)
        errand += 1
        (undoing, thinks) = (undo, false)
        var step = said
        lately = (said, .now)
        touched = nil
        turn += 1
        let mine = turn
        Current.turn = mine
        screen = currentScreen() ?? screen
        // “Click” means where the person points.
        let quick = [.click, .doubleClick, .rightClick].contains(step.action) && step.x == nil
        if quick {
            let mouse = NSEvent.mouseLocation, frame = screen.frame
            step.x = (mouse.x - frame.minX) / frame.width * 1000
            step.y = (frame.maxY - mouse.y) / frame.height * 1000
        }
        letGo()
        agent.name(Self.name(of: said))
        agent.phase = .acting
        takeover.start()
        let ready = step
        gaveWay = nil
        task = Task {
            do {
                // A click means where the mouse is. Everything else goes to the window in use.
                if ready.x == nil { await face() }
                _ = try await perform([ready], mine, quick: quick || [.open, .window, .scroll].contains(ready.action))
                // Long enough to be read.
                try await Task.sleep(for: .milliseconds(350))
                if mine == turn {
                    end()
                    if let gaveWay { say(gaveWay) }
                    goOn()
                }
            } catch let trouble as Trouble where mine == turn {
                if undo {
                    // Trying again would take back something older.
                    end()
                    Sounds.shared.play(.trouble)
                    show(trouble.localizedDescription)
                    return goOn()
                }
                // No app of that name, for example. The AI can work it out.
                task = nil
                ask(words, plain: true)
            } catch {
                if mine == turn { end() }
            }
        }
    }
    /// Takes back what the last request did. What the person did is theirs.
    private func takeBack(_ words: String) {
        let idles = task != nil && !undoing && trail.requests.last?.id != errand
        halt(keeps: true)
        if idles {
            say("Stopped. Nothing had been done yet.")
            return goOn()
        }
        guard let last = trail.take() else {
            // Nothing of ours, so it's meant for the app.
            var step = Step(action: .press)
            step.text = "cmd+z"
            return run(step, words, undo: true)
        }
        if let old = last.cards {
            for id in board.cards.keys where old[id] == nil && id != "answer" { board.close(id) }
            for (id, drawing) in old where id != "answer" && board.cards[id]?.drawing != drawing { board.show(drawing, id: id, on: currentScreen() ?? screen) }
        }
        if let step = Trail.back(last.done, windowMoved: Windows.justMoved) { return run(step, words, undo: true) }
        if let facts = last.facts {
            Memory.shared.restore(facts)
            say("Your memory is as it was before")
        }
        if last.done.isEmpty {
            Sounds.shared.play(.done)
            return goOn()
        }
        ask(words, plain: true, undo: last.done)
    }
    private func note(_ step: Step, for job: Int) {
        guard !undoing, step.action.acts else { return }
        let target = step.control.flatMap { number in controls.first { $0.id == number }?.name } ?? ""
        trail.add(step, in: NSWorkspace.shared.frontmostApplication?.localizedName ?? "", on: target, for: job)
    }
    private func act(_ arguments: Any, _ mine: Int) async throws -> (note: String, shot: Shot?) {
        try check(mine)
        let steps = try Steps.parse(arguments)
        menuAt = nil
        var (notes, changed) = try await perform(steps, mine)
        let old = screen
        // What was opened can be on another screen. A look around stays where it is.
        if changed, steps.last?.action != .screen { await face() }
        let shot = changed ? try await settled() : nil
        if let spot = menuAt, await Task.detached(operation: { Hands.menu(at: spot) }).value?.open == false {
            notes.append("It has closed again since then, probably because the person used the keyboard or mouse. Click it once more.")
        }
        try check(mine)
        agent.phase = .thinking
        if screen != old || steps.contains(where: { $0.action == .screen }) { notes.append("This image is of the screen \(screen.localizedName)." + others()) }
        let note = notes.isEmpty ? "Done. Look at the picture before saying it worked." : notes.joined(separator: " ")
        trace?(steps, note)
        return (note + (shot.map { Control.list($0.controls, on: $0.area) } ?? ""), shot)
    }
    private func perform(_ steps: [Step], _ mine: Int, quick: Bool = false) async throws -> (notes: [String], changed: Bool) {
        // One that is too long doesn't replace a good one.
        if let doing = steps.first?.doing, doing.count <= Agent.longest { agent.name(doing) }
        agent.phase = .acting
        let area = screen.area
        var notes: [String] = [], changed = false
        for var step in steps {
            try check(mine)
            (using, granted, confirming) = (nil, false, false)
            if step.action.draws {
                if !undoing { trail.draws(over: board.cards.mapValues(\.drawing), for: errand) }
                draw(step)
                continue
            }
            if step.action == .open, Settings.isOwn(step.text ?? "") {
                // Not before the work is done. The window would take the keys and clicks.
                settingsWait = true
                notes.append("Your settings open for the person as soon as you are done. You can't see or click that window.")
                continue
            }
            if step.action == .open, Self.isOff(step.text ?? "") {
                offWait = true
                notes.append("You turn off as soon as you are done. End with an empty message.")
                continue
            }
            if step.action.reads {
                notes.append(try await look(in: step, mine))
                try check(mine)
                continue
            }
            if step.action == .later {
                if let name = step.text, next.contains(where: { "s\($0.id)" == step.id }) { agent.mention(name, next: true) }
                notes.append("\(step.id ?? "") comes after this task.")
                continue
            }
            if step.action == .remember {
                guard Memory.isTheirs(step.text ?? "", said: saidLately + [early ?? ""]) else { throw Trouble("Only what the person just said themselves can be remembered. Use their own words, or leave it.") }
                if !undoing { trail.remembers(over: Memory.shared.facts, for: errand) }
                let fact = try Memory.shared.add(step.text ?? "")
                notes.append("Kept as m\(fact.id). The person sees it.")
                say("I’ll remember: \(fact.text)")
                continue
            }
            if step.action == .forget {
                if !undoing { trail.remembers(over: Memory.shared.facts, for: errand) }
                if let old = Memory.shared.remove(Int(step.id?.dropFirst() ?? "") ?? 0) {
                    notes.append("Forgotten. The person sees it.")
                    say("I forgot: \(old.text)")
                } else { notes.append("There is no \(step.id ?? "") to forget.") }
                continue
            }
            if step.action == .include {
                if let i = next.firstIndex(where: { "s\($0.id)" == step.id }) {
                    // It counts like the request itself, also as a go-ahead.
                    asked = next.remove(at: i).words
                    saidLately = saidLately.suffix(5) + [asked]
                    spoken.append(asked)
                    // It may leave out some of what they said yes to.
                    (grant, sealed) = (nil, nil)
                    if let doing = step.text { agent.mention(doing) }
                    notes.append("\(step.id ?? "") belongs to this task now.")
                } else { notes.append("There is no \(step.id ?? "") to include any more.") }
                continue
            }
            if step.action == .screen {
                let all = NSScreen.screens
                if all.count < 2 { notes.append("There is only one screen.") } else {
                    screen = all[((all.firstIndex(of: screen) ?? 0) + 1) % all.count]
                    changed = true
                }
                break
            }
            // Without a place it would scroll whatever is under the person's mouse.
            if step.action == .scroll, step.x == nil, !NSMouseInRect(NSEvent.mouseLocation, screen.frame, false) {
                let window = await Task.detached { Windows.inUse() }.value.map { $0.intersection(area) }.flatMap { $0.isEmpty ? nil : $0 } ?? area
                (step.x, step.y) = ((window.midX - area.minX) / area.width * 1000, (window.midY - area.minY) / area.height * 1000)
            }
            if step.action == .password {
                notes.append(await signIn(area, mine) ? "The user is done signing in. Look at the picture to see whether it worked." : "No password field is open any more, or the user didn't sign in. Look at the picture.")
                try check(mine)
                changed = true
                break
            }
            // Every call costs a round. A fresh picture clears the click.
            if let touched, refused < (touched == .click ? 8 : 2), step.action != .wait {
                refused += 1
                let hands = hands
                // The next picture is only worth something once they are done, and every one
                // of them uses some of the plan.
                if touched == .click { await Task.detached { await hands.rest(stop: { Current.turn != mine }) }.value }
                try check(mine)
                gaveWay = "You were using the mouse, so I left it"
                notes.append("The person used the Mac in the meantime, so this and what came after it were not done. Look at the new picture and go on.")
                changed = true
                break
            }
            if step.action == .openChat {
                let url = try chats.link(step.id, step.text)
                guard try await hands.show(url, stop: { Current.turn != mine }) else { throw Trouble("The Claude app isn't on this Mac, or doesn't open chats.") }
                note(step, for: errand)
                notes.append("The Claude app is in front. Look whether the right chat is open.")
                changed = true
                continue
            }
            // A click was chosen on a picture from before that change.
            var control: Control?
            if let number = step.control {
                guard let now = await locate(number, area) else {
                    notes.append("Control \(number) isn't there any more, so that click and what came after it were not done. Choose from the new list or picture.")
                    changed = true
                    break
                }
                try check(mine)
                control = now
                step.x = (now.middle.x - area.minX) / area.width * 1000
                step.y = (now.middle.y - area.minY) / area.height * 1000
            }
            if changed, step.control == nil, [.click, .doubleClick, .rightClick, .drag].contains(step.action) {
                notes.append("The screen changed, so the click and what came after it were not done. Look at the new picture and choose again.")
                break
            }
            let hands = hands, step = step, wanted = control
            // This reads the screen and can wait for a slow app.
            let (aim, unsure) = await Task.detached {
                let aim = hands.danger(step, on: area)
                guard aim.effect == .none, [.click, .doubleClick].contains(step.action), let point = step.point(in: area), aim.unknown else { return (aim, false) }
                if hands.silent(at: point) { return (aim, true) }
                // It answers now, so what it is counts.
                return (hands.danger(step, on: area), false)
            }.value
            let effect = aim.effect
            if idle, let point = step.point(in: area) {
                let start = Date.now
                let target = await Task.detached { hands.target(at: point) }.value
                trace?([step], "at \(Int(step.x ?? -1)),\(Int(step.y ?? -1)) is \(target.map { "\($0.role) “\($0.name)”" } ?? "unknown"), said \(step.effect), found \(effect), \(Int(Date.now.timeIntervalSince(start) * 1000)) ms")
            }
            try check(mine)
            if effect != .none || unsure {
                // They may have just said “make it Friday”.
                if thinks, hasNews {
                    notes.append("That step and what came after it were not done yet, because the person has just said something. Read it first.")
                    break
                }
                // Never in the middle of a sentence. It could end with “but don’t send it”.
                while early != nil || !settled.isEmpty {
                    try check(mine)
                    try await Task.sleep(for: .milliseconds(15))
                }
                // They see what it is about before they are asked.
                if let point = step.point(in: area) { await pointer.go(to: point) }
                let before = await scene(step, area)
                guard await allowed(step, effect, area) else {
                    notes.append(late
                        ? "Nobody answered in time, so that step and the rest were not done. Don't try it again now. Say that it's ready and still needs their yes."
                        : "The person said no to that step. It and the rest were not done.")
                    break
                }
                try check(mine)
                // They said yes to what was there when they were asked.
                let now = await scene(step, area)
                try check(mine)
                // The same named button is enough. Without a name, the screen has to look the same.
                let looksOff = now.target.isEmpty && now.look != before.look && !moving
                if touched != nil || now.target != before.target || looksOff {
                    moving = now.look != before.look
                    notes.append("The screen changed while the person was asked, so that step was not done. Look at the new picture. If it's still right, do it again, and they will be asked again.")
                    changed = true
                    break
                }
            }
            if let point = step.point(in: area) {
                await pointer.go(to: point)
                try check(mine)
                if step.action != .move { pointer.press() }
            }
            let app = Self.front, job = errand
            func usedYes() {
                if let using { used[using, default: 0] += 1 }
                if granted { grant?.left -= 1 }
            }
            if effect != .none { sealed = nil }
            if idle {
                usedYes()
                notes.append("Rehearsal at \(Int(step.x ?? -1)),\(Int(step.y ?? -1)). Nothing was clicked. Stop here.")
                break
            }
            // Typing can stop halfway. A mouse step may still yield without doing anything.
            let typingNow = step.action == .type || step.action == .press
            let clicks = takeover.mouse.clicks
            if typingNow, touched == .click {
                gaveWay = "You were using the mouse, so I left it"
                notes.append("The person clicked before typing began. Nothing was typed. Look again.")
                changed = true
                break
            }
            if typingNow { note(step, for: job) }
            // It may be done by the time the person interrupts it.
            acted = acted || step.action.acts
            stepAside(true)
            typing = typingNow
            defer {
                stepAside(false)
                typing = false
            }
            // Another step may use the menu, and then it's no surprise that it closes.
            menuAt = nil
            let work = Task.detached {
                try await hands.perform(step, on: area, sure: effect != .none, quick: quick, aim: aim, control: wanted,
                                        clicks: clicks, stop: { Current.turn != mine })
            }
            let result: String?
            do {
                result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            } catch let shared as Hands.Shared {
                gaveWay = shared.began ? "You used the mouse, so I stopped partway" : "You were using the mouse, so I left it"
                if shared.began {
                    note(step, for: job)
                    usedYes()
                }
                try check(mine)
                notes.append(shared.localizedDescription)
                changed = true
                break
            }
            // Done, so “undo that” has to know of it, also when they have gone on by now.
            if !typingNow { note(step, for: job) }
            try check(mine)
            // Only a step that happened uses up a yes, or can have a confirmation dialog.
            usedYes()
            if effect != .none, !confirming { sealed = (effect, app, .now) }
            clicked = step.point(in: area) ?? clicked
            if step.action.acts, step.action != .window { Windows.justMoved = false }
            if let note = result {
                notes.append(note)
                if note.contains(Hands.isOpen) { menuAt = step.point(in: area) }
            }
            changed = changed || step.action != .move
        }
        try check(mine)
        return (notes, changed)
    }
    /// What the chats on this Mac say. Reading them takes a moment, so not on the main thread.
    private func look(in step: Step, _ mine: Int) async throws -> String {
        let chats = chats, since = askedAt, stop: @Sendable () -> Bool = { Current.turn != mine || Task.isCancelled }
        let (note, pictures) = try await Task.detached(priority: .userInitiated) { () -> (String, [URL]) in
            switch step.action {
            case .chats: return (try chats.find(step.text, stop: stop), [])
            case .chat: return (try chats.show(step.id, step.text), [])
            case .copy: return (try chats.copy(step.id, from: step.text, to: step.until), [])
            case .picture: return ("The person sees it now.", try chats.pictures(step.id))
            default:
                var pictures: [URL] = []
                let answer = try await chats.reply(step.id, since: since, seen: { pictures = $0 }, stop: stop)
                return (answer, pictures)
            }
        }.value
        try check(mine)
        preview(pictures)
        return note
    }
    /// In the top right corner of the screen the person looks at, below each other.
    private func preview(_ files: [URL]) {
        let screen = currentScreen() ?? screen, area = screen.visibleFrame
        var top = area.maxY - 16
        for (i, file) in files.suffix(3).enumerated() {
            guard let size = Picture.size(file, within: CGSize(width: 360, height: files.count > 1 ? 230 : 320)) else { continue }
            guard top - size.height > area.minY else { break }
            board.show(.init(kind: .picture(file, size), at: CGPoint(x: area.maxX - size.width - 16, y: top)), id: "picture-\(i + 1)", on: screen)
            top -= size.height + 14
        }
    }
    /// The screen after a step: once it has changed and then holds still. Some
    /// steps change nothing anyone can see, so don't wait long for that.
    private func settled() async throws -> Shot {
        let before = seen
        touched = nil
        var look = try await eyes.glance(at: screen.display)
        for round in 0..<9 {
            try await Task.sleep(for: .milliseconds(30))
            let next = try await eyes.glance(at: screen.display)
            let still = next == look
            look = next
            if still, next != before || round >= 2 { break }
        }
        let shot = try await eyes.look(at: screen.display)
        seen = shot.look
        picture = Picture(shot)
        controls = shot.controls
        return shot
    }
    /// Lets the person sign in, with Touch ID or by hand, and waits until the
    /// password field it was for is gone or they say so. The bar stays in reach.
    private func signIn(_ area: CGRect, _ mine: Int) async -> Bool {
        agent.signingIn = true
        agent.phase = .paused
        Sounds.shared.play(.ask)
        defer {
            agent.signingIn = false
            if mine == turn { agent.phase = .acting }
        }
        signedIn = false
        var field: Scan.Secret?, seen = false, gone = 0
        let start = ContinuousClock.now
        while mine == turn, !signedIn, start.duration(to: .now) < .seconds(180) {
            let scan = await Scan.read(area, covered: true)
            if field == nil { field = Self.meant(scan.secrets, clicked) }
            let there = field.map { field in
                scan.secrets.contains { $0.beside(field) } || scan.hidden.contains(field.pid) || scan.busy.contains(field.pid)
            } ?? !scan.hidden.isEmpty
            if there { (seen, gone) = (true, 0) } else { gone += 1 }
            // A page can take a moment to show the field, and to leave it.
            if gone >= (seen ? 2 : 8) { return seen }
            try? await Task.sleep(for: .milliseconds(400))
        }
        return signedIn
    }
    /// The field a sign-in is about: the one in use, the one just clicked, or the
    /// one closest to the front.
    nonisolated static func meant(_ fields: [Scan.Secret], _ clicked: CGPoint?) -> Scan.Secret? {
        fields.filter(\.focused).min { $0.rank < $1.rank }
            ?? clicked.flatMap { spot in fields.first { $0.frame.contains(spot) } }
            ?? fields.min { $0.rank < $1.rank }
    }
    /// Where a control from the list is now. It has to have the same name still.
    private func locate(_ number: Int, _ area: CGRect) async -> Control? {
        guard let wanted = controls.first(where: { $0.id == number }) else { return nil }
        return wanted.find(in: await Scan.read(area).controls)
    }
    /// What a step is about to hit, to compare before and after a question.
    private func scene(_ step: Step, _ area: CGRect) async -> (target: String, look: Int?) {
        let hands = hands, point = step.point(in: area), keys = [.press, .type].contains(step.action)
        let target = await Task.detached { (keys ? Hands.focused() : point.flatMap { hands.target(at: $0) }).map { $0.name.isEmpty ? "" : "\($0.role) \($0.name)" } ?? "" }.value
        return (target, try? await eyes.glance(at: screen.display))
    }
    private func check(_ mine: Int) throws {
        if mine != turn || Task.isCancelled { throw CancellationError() }
    }

    private func allowed(_ step: Step, _ effect: Step.Effect, _ area: CGRect) async -> Bool {
        let mine = turn
        let hands = hands, point = step.point(in: area)
        let keys = [.press, .type].contains(step.action)
        let target = await Task.detached {
            // The field a key goes to says nothing about what the key does.
            if keys { return Hands.focused().map { Hands.effect(named: $0.name) == effect ? $0.name : "" } ?? "" }
            return point.flatMap { hands.target(at: $0)?.name } ?? ""
        }.value
        guard mine == turn else { return false }
        // They have just said so, and nothing else.
        if effect == .send, Self.isGo(asked), target.isEmpty || Hands.effect(named: target) == .send {
            asked = ""
            return true
        }
        let app = Self.front, several = [Step.Effect.send, .delete, .move].contains(effect) && !Consent.isWeighty(target)
        if several, let sealed, sealed.effect == effect, sealed.app == app, Date.now.timeIntervalSince(sealed.at) < 30,
           await Task.detached(operation: { Hands.inDialog(keys ? nil : point) }).value {
            confirming = true
            return mine == turn
        }
        if several, let grant, grant.effect == effect, grant.app == app, grant.left > 0 {
            granted = true
            return mine == turn
        }
        // They said so in the request itself. “Text Mom and Dad” is a yes to both.
        if !undoing, Consent.covers(step.yes, said: spoken, effect: effect, target: target) {
            let yes = Self.bare(step.yes ?? ""), many = yes.split(separator: " ").contains { ["and", "all", "everyone", "both", "them", "each"].contains($0) }
            if used[yes, default: 0] < (many ? 5 : 1) {
                using = yes
                return true
            }
        }
        agent.phase = .paused
        Sounds.shared.play(.ask)
        late = false
        var limit: Task<Void, Never>?
        let answer = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            var open = true
            let question = Agent.Question(words: "Tab to " + (several && step.count > 1 ? Self.all(effect, step.count) : Self.verb(effect, target)), keyOnly: effect == .pay) { [weak self] in
                guard open else { return }
                open = false
                self?.answered = .now
                self?.agent.question = nil
                self?.review.close()
                done.resume(returning: $0)
            }
            agent.question = question
            limit = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Review.time))
                guard !Task.isCancelled, open else { return }
                self?.late = true
                question.answer(false)
            }
            let frame = screen.visibleFrame
            let spot = point.map { CGPoint(x: $0.x, y: NSScreen.screens[0].frame.maxY - $0.y) }
            review.show(question, at: spot, below: CGPoint(x: frame.midX, y: frame.maxY - Bar.below - agent.pillHeight))
        }
        limit?.cancel()
        if answer, several { (grant, granted) = (Grant(effect: effect, app: app, left: step.count), true) }
        if mine == turn { agent.phase = .acting }
        return answer && mine == turn
    }
    /// What it says on the button, if that fits, or what it does.
    private static var front: String { NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "" }
    nonisolated static func all(_ effect: Step.Effect, _ count: Int) -> String {
        (effect == .send ? "send" : effect == .delete ? "delete" : "move") + (count == 2 ? " both" : " all \(count)")
    }
    nonisolated static func verb(_ effect: Step.Effect, _ target: String) -> String {
        let name = target.split(separator: " ").joined(separator: " ")
        if !name.isEmpty, name.count <= 24, Hands.effect(named: name) == effect { return name.prefix(1).lowercased() + name.dropFirst() }
        return switch effect {
        case .send: "send"
        case .pay: "pay"
        case .delete: "delete"
        case .move: "move the files"
        case .run: "run it"
        case .agree: "agree"
        case .none: "click here"
        }
    }
    /// The whole request is the go-ahead: “press send”, “okay, go ahead and submit it”.
    nonisolated static func isGo(_ words: String) -> Bool {
        let parts = bare(words).split { !$0.isLetter && $0 != "'" }.map(String.init)
        let acts: Set<String> = ["send", "submit", "post", "publish"]
        let filler: Set<String> = ["yes", "yeah", "yep", "ok", "okay", "sure", "go", "ahead", "and", "press", "click", "hit", "it", "that", "the", "button", "now", "please", "just", "email", "message"]
        return parts.count <= 9 && parts.filter(acts.contains).count == 1 && parts.allSatisfy { acts.contains($0) || filler.contains($0) }
    }

    /// ink that reads well there. On a busy one it needs a card.
    private func surface(at step: Step) -> String? {
        guard let picture, let x = step.x, let y = step.y else { return nil }
        let text = step.text ?? "", size = step.size ?? 19
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let width = min(400, lines.map { Bar.width(String($0), size) }.max() ?? 100) + 30
        let height = Double(lines.count) * size * 1.4 + 20
        let area = screen.frame.size
        return picture.plain(CGRect(x: x / 1000, y: y / 1000, width: width / area.width, height: height / area.height)).map { "clear" + $0 }
    }
    private func draw(_ step: Step) {
        let area = screen.frame
        func at(_ x: Double?, _ y: Double?) -> CGPoint {
            CGPoint(x: area.minX + (x ?? 0) / 1000 * area.width, y: area.maxY - (y ?? 0) / 1000 * area.height)
        }
        let from = at(step.x, step.y)
        switch step.action {
        case .note where step.id == "answer" && board.cards["answer"] != nil:
            restyled = true
            fades += 1
            board.restyle("answer", text: step.text ?? "", background: step.background, color: step.color, size: step.size, on: screen)
        case .note:
            // Written as the answer, so the closing words must not replace it.
            if step.id == "answer" { restyled = true }
            let paper = step.background ?? surface(at: step)
            board.show(.init(kind: .note(text: step.text ?? "", background: paper, color: step.color, size: step.size), at: from), id: step.id == "answer" ? nil : step.id, on: screen)
        case .sketch:
            let size = CGSize(width: (step.w ?? 0) / 1000 * area.width, height: (step.h ?? 0) / 1000 * area.height)
            board.show(.init(kind: .sketch(size, step.paths), at: from), id: step.id, on: screen)
        case .arrow:
            let to = at(step.tx, step.ty)
            let corner = CGPoint(x: min(from.x, to.x), y: max(from.y, to.y))
            func inside(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x - corner.x, y: corner.y - p.y) }
            let size = CGSize(width: max(1, abs(from.x - to.x)), height: max(1, abs(from.y - to.y)))
            board.show(.init(kind: .arrow(size, inside(from), inside(to), color: step.color), at: corner), id: step.id, on: screen)
        case .clear:
            board.close(step.id)
        default: break
        }
    }
    private func write(_ words: String, _ mine: Int, done: Bool = false) {
        let (said, pick) = Self.picked(words), text = Self.plain(said)
        guard mine == turn, early == nil, !restyled, !text.isEmpty else { return }
        // Short ones come at once. A longer one starts early, in a box that is
        // already as wide as it will get, so the words never move.
        if done, text.count < 48 { show(text) } else if text.count >= 48 { show(text, wide: true) }
        if done, let time = Self.stay(text, pick) { fade(text, after: time) }
    }
    /// Answers and problems are written on the screen, right below the pill.
    private func show(_ text: String, wide: Bool = false) {
        // Where the drop is, which is where the person looks.
        let screen = currentScreen() ?? screen, area = screen.visibleFrame
        board.show(
            .init(kind: .note(text: text, background: nil, color: nil, size: nil), at: CGPoint(x: area.midX, y: area.maxY - Bar.below - agent.pillHeight), centered: true, wide: wide),
            id: "answer", on: screen
        )
    }

    private func end() {
        pointer.leave()
        task = nil
        early = nil
        asked = ""
        agent.title = ""
        agent.mention("")
        agent.question = nil
        review.close()
        agent.phase = voice ? .listening : .idle
        if !voice { takeover.stop() }
        if settingsWait {
            settingsWait = false
            showSettings()
        }
        if offWait {
            offWait = false
            stop()
        }
    }
    /// Works on the screen with the window in use, wherever the mouse is.
    private func face() async {
        guard NSScreen.screens.count > 1, let window = await Task.detached(operation: { Windows.inUse() }).value else { return }
        func shared(_ screen: NSScreen) -> CGFloat { let part = screen.area.intersection(window); return part.isNull ? 0 : part.width * part.height }
        if let best = NSScreen.screens.max(by: { shared($0) < shared($1) }), shared(best) > 0 { screen = best }
    }
    /// Tells the AI what it doesn't see.
    private func others() -> String {
        let all = NSScreen.screens.filter { $0 != screen }
        guard !all.isEmpty else { return "" }
        let apps = Windows.elsewhere(all.map(\.area))
        return "\n\n(You see the screen \(screen.localizedName). " + zip(all, apps).map { "The screen \($0.localizedName) shows " + ($1.isEmpty ? "no windows" : $1.prefix(8).joined(separator: ", ")) }.joined(separator: ". ") + ". Not said by the user)"
    }
    /// Ends what is running and keeps listening.
    private func halt(keeps: Bool = false) {
        if !keeps { next = [] }
        turn += 1
        Current.turn = turn
        task?.cancel()
        agent.question?.answer(false)
        end()
    }
    /// A click on the drop: at work it stops for what you have to say, and while it
    /// listens it stops listening. A question isn't answered by accident.
    private func tapped() {
        if agent.question != nil || agent.signingIn { return }
        guard task != nil else { return stop() }
        halt()
        listen()
    }
    // The bar and its microphone indicator are hidden behind Settings.
    func pauseListeningForSettings() {
        // A task would go on without a way to stop it, and could type into Settings.
        if task != nil { stop() } else if voice { deafen() }
    }
    func stop() {
        quiet()
        halt()
    }
    /// It works on something that was typed, and can still start to listen.
    var canJoin: Bool { task != nil && !voice }
    /// It can't hear any more. What it works on goes on.
    private func deafen() {
        // One that began early would wait for the end of the sentence forever.
        if task == nil || early != nil { stop() } else { quiet() }
    }
    private func quiet() {
        if voice { Sounds.shared.play(.end) }
        voice = false
        resting?.cancel()
        guess?.cancel()
        settled = []
        ears.stop()
        live.close()
        isLive = false
        agent.level = 0
        agent.heard = ""
    }
    /// For trials: another AI, and words as if they had been heard.
    func pretend(_ thinker: any Thinker) { mind = thinker }
    func pretend(did steps: [Step], in app: String) {
        errand += 1
        for step in steps { trail.add(step, in: app, on: "", for: errand) }
    }
    func pretend(said words: String, more: Bool = false) {
        voice = true
        if more { hear(words) } else { heard(words) }
    }
    /// The person used the mouse or keyboard while Avela was at work. Both can go
    /// on side by side, unless they type at the same time. Escape always stops.
    private func interrupted(_ act: Takeover.Act, at when: Date) {
        if act == .key { review.typed = .now }
        guard agent.phase == .acting || agent.phase == .thinking || agent.question != nil || agent.signingIn else { return }
        if act == .escape { return halt() }
        guard !agent.signingIn, agent.question == nil, when > answered, !Self.overOwnWindow else { return }
        if act == .key, typing {
            halt()
            if !voice { say("Stopped, you were typing") }
        } else {
            if touched != .click { touched = act }
        }
    }
    private static var overOwnWindow: Bool {
        let number = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        guard let window = NSApp.window(withWindowNumber: number) else { return false }
        return !window.ignoresMouseEvents && NSEvent.pressedMouseButtons != 0
    }
    /// Tells the person something that is only worth a moment. It is written in the
    /// box like an answer. The bar and the pill never hold a message.
    func say(_ words: String) {
        show(words)
        fade(words, after: 6)
    }
    enum Pick: String { case keep, brief }
    /// The AI ends an answer with [keep] or [brief]. That isn't for the person, and neither
    /// is the start of it while the answer is still being written.
    nonisolated static func picked(_ words: String) -> (text: String, pick: Pick?) {
        guard let hit = words.firstMatch(of: #/\s*\[(?:(keep|brief)\]?|k|ke|kee|b|br|bri|brie)?\s*$/#) else { return (words, nil) }
        let text = String(words[..<hit.range.lowerBound])
        return (text == "-" ? "" : text, hit.output.1.flatMap { Pick(rawValue: String($0)) })
    }
    /// How long an answer stays, or nil when that is up to the person. The AI knows what it
    /// is for. Without its word, long ones, lists and questions stay.
    nonisolated static func stay(_ words: String, _ pick: Pick? = nil) -> Double? {
        let words = plain(words)
        if pick == .keep || words.hasSuffix("?") { return nil }
        // Always long enough to be read.
        if pick == .brief { return max(6, 2 + Double(words.count) * 0.07) }
        guard words.count <= 140, !words.contains("\n"), !words.hasSuffix("?") else { return nil }
        return max(6, 3 + Double(words.count) * 0.07)
    }
    private var fades = 0
    private func fade(_ words: String, after seconds: Double) {
        fades += 1
        let mine = fades
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            // Unless something else has been written since, or it was restyled.
            while mine == fades, let card = board.cards["answer"], case .note(words, _, _, _) = card.drawing.kind {
                // Not while they point at it.
                if !card.over { return board.close("answer") }
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }
    func close() {
        stop()
        mind.close()
    }

    nonisolated static func isStop(_ words: String) -> Bool {
        ["stop", "stop it", "please stop", "stop please", "stop now", "cancel", "never mind", "nevermind"].contains(bare(words))
    }
    nonisolated static func isEnd(_ words: String) -> Bool {
        ["hang up", "end the call", "end call", "stop listening", "end the session", "end session", "goodbye", "bye", "that's all", "that is all"].contains(bare(words))
    }
    /// Said to Avela itself, with whatever people put around it: “uh yeah, shut
    /// yourself off”. “Shut down” alone could mean the Mac, so that isn't one.
    nonisolated static func isOff(_ words: String) -> Bool {
        var said = bare(words).split(whereSeparator: { !$0.isLetter && $0 != "'" }).map(String.init)
        let around: Set<String> = ["uh", "um", "uhm", "yeah", "yes", "yep", "ok", "okay", "so", "well", "alright", "hey", "avela", "please", "just", "now", "thanks", "can", "could", "you", "bro", "go", "ahead", "and", "then", "actually", "for"]
        while let first = said.first, around.contains(first), said.count > 1, !(said.starts(with: ["go", "away"]) || said.starts(with: ["go", "to", "sleep"])) { said.removeFirst() }
        while let last = said.last, around.contains(last), said.count > 1 { said.removeLast() }
        var rest = said.joined(separator: " ").replacing("your self", with: "yourself")
        // What “shut” is often heard as, and “off”.
        if let hit = rest.wholeMatch(of: #/(?:show|shot|shout|should|shoot|shed|shit|shutting|shuts|chat|cut|shut) yourself (?:off|of|up|down)/#) { _ = hit; rest = "shut yourself off" }
        return ["turn off", "turn yourself off", "turn off yourself", "shut yourself off", "shut off", "shut off yourself", "shut yourself down", "switch yourself off", "switch off", "put yourself away", "close yourself",
                "go away", "go to sleep", "off", "avela off", "turn avela off", "turn off avela", "shut avela off", "shut off avela", "put avela away", "close avela"].contains(rest)
            || bare(words) == "avela off"
    }
    nonisolated static func isClear(_ words: String) -> Bool {
        ["clear notes", "clear the notes", "clear all notes", "clear the screen", "clear screen"].contains(bare(words))
    }
    /// What they say to a question such as “Tab to send”. “Delete it” is no yes to that.
    nonisolated static func answer(_ words: String, to question: String) -> Bool? {
        let said = bare(words).split(separator: " "), asked = bare(question).split(separator: " ")
        for acts in [["send", "submit", "post"], ["delete", "remove"], ["move"]] where said.contains(where: { acts.contains(String($0)) }) && !asked.contains(where: { acts.contains(String($0)) }) { return nil }
        // “Yes, two of them” is no yes to all three.
        func number(_ word: Substring) -> Int? { word == "both" ? 2 : Int(word) ?? ["two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"].firstIndex(of: String(word)).map { $0 + 2 } }
        let count = asked.compactMap(number).last ?? 1
        if said.contains(where: { number($0).map { $0 != count } ?? false }) { return nil }
        // That ends a conversation.
        if ["that's all", "thats all", "that is all"].contains(where: said.joined(separator: " ").contains) { return nil }
        return answer(words)
    }
    nonisolated static func answer(_ words: String) -> Bool? {
        let said = bare(words)
        // “Okay, yeah, go ahead and send it” is a yes. Any other word makes it something else.
        let words = said.split { !$0.isLetter && $0 != "'" }.map(String.init)
        let yes: Set<String> = ["yes", "yeah", "yep", "sure", "ok", "okay", "confirm", "ahead"]
        let filler: Set<String> = ["go", "and", "do", "it", "that", "please", "send", "now", "absolutely", "delete", "remove", "move", "them", "all", "these", "those", "of", "both", "for", "that's", "thats", "fine", "right", "correct", "everything", "three", "two", "four", "five"]
        if !words.isEmpty, words.allSatisfy({ yes.contains($0) || filler.contains($0) }),
           words.contains(where: yes.contains) || ["do it", "send it", "delete it", "delete them", "delete them all", "delete all of them", "remove it", "remove them", "go for it", "do all of them", "move them", "send them"].contains(said) { return true }
        if ["no", "nope", "don't", "dont", "no thanks", "wait", "not yet", "cancel"].contains(said) { return false }
        return nil
    }
    nonisolated static func bare(_ words: String) -> String {
        // Digits stay, and so does the point in 1.5. A wrong number is a wrong request.
        words.lowercased().replacingOccurrences(of: "’", with: "'")
            .filter { $0.isLetter || $0.isNumber || " '.:/$%-".contains($0) }
            .split(separator: " ").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".:'")) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }
    /// The answer is written by hand, so marks for bold and lists would show.
    nonisolated static func plain(_ text: String) -> String {
        text.replacing(#/\*\*([^*\n]+)\*\*/#) { $0.output.1 }
            .replacing(#/(?m)^[ \t]*#{1,6}[ \t]+/#, with: "")
            .replacing(#/(?m)^[ \t]*[-*][ \t]+/#, with: "• ")
            .replacing(#/`([^`\n]+)`/#) { $0.output.1 }
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Lets the thread that types see that a request has ended.
enum Current {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var value = 0
    static var turn: Int {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

extension Step {
    func point(in area: CGRect) -> CGPoint? {
        guard let x, let y else { return nil }
        return CGPoint(x: area.minX + x / 1000 * area.width, y: area.minY + y / 1000 * area.height)
    }
}
extension NSScreen {
    var display: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
    /// In global points from the top left, the way events use them.
    var area: CGRect { CGDisplayBounds(display) }
}
