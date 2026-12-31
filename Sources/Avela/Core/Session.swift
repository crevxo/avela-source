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
    private let eyes = Eyes(), ears = Ears()
    private var hands = Hands()
    var previousApp: () -> pid_t? = { nil }
    private var initialOwner: pid_t?
    private func begin(at point: CGPoint? = nil) {
        let background = UserDefaults.standard.object(forKey: "background") as? Bool ?? true
        var window: Hands.Window?
        initialOwner = nil
        if background {
            if let point {
                window = Hands.window(at: point)?.current
            } else if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
                initialOwner = pid == getpid() ? previousApp() : pid
            }
        }
        hands = Hands(takeover: takeover, background: background, window: window)
        focus = nil
        seen = nil
        capturedArea = nil
        controls = []
        picture = nil
        clicked = nil
        needsPicture = false
        failedSteps = 0
        lastPointer = nil
        lastShortcut = nil
    }
    private func bindWindow() async {
        guard let pid = initialOwner else { return }
        initialOwner = nil
        let hands = hands
        hands.window = await Task.detached { Hands.Window.main(pid) }.value
    }
    private var touched: Bool { !hands.separate && takeover.mouse.acts != input }
    private var appName: String { hands.window?.name ?? Self.front }
    private var takeover: Takeover { hands.takeover }
    private var task: Task<Void, Never>?
    private var turn = 0
    private var voice = false
    /// Counts starts, so that an old one can't touch a newer one.
    private var listens = 0
    private var acted = false
    /// The last picture the AI got.
    private var seen: Int?
    private var capturedArea: CGRect?
    /// A failed capture mustn't let a later call confirm unverified typing.
    private var needsPicture = false
    private var failedSteps = 0
    private var lastPointer: Direct.Attempt?
    private var lastShortcut: (window: Hands.Window, text: String, look: Int)?
    private var picture: Picture?
    /// The list the AI chooses from by number.
    private var controls: [Control] = []
    /// Where the keys would have gone in the last picture.
    private var focus: Hands.Focus?
    private var input = 0, refused = 0
    /// The AI restyled or rewrote the answer itself in this request.
    private var restyled = false
    private var signedIn = false
    private var clicked: CGPoint?
    /// Where a menu was just opened. A key that the person presses can close it again.
    private var menuAt: CGPoint?
    private var approvals = Consent.Approvals()
    private var recent = Recent()
    private var stalls = Stalls()
    private var stuck: String?
    private var afterTask = AfterTask()
    private var shutdown: Task<Void, Never>?
    private var picking: Task<Void, Never>?
    private var spokenRequest: String?
    private var modelMayStop = false, modelMayCapture = false
    private var incomplete = false, localWork = false
    private var hearing = false
    private var readUntil = ContinuousClock.now
    private var calls = 0
    /// What was said while it worked. The AI gets to see it and takes in what belongs to
    /// its task. Everything else comes after that, in this order.
    struct Said { let id: Int; var words: String; var told = false }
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
    private var lastWork: ContinuousClock.Instant?
    private var settingsWait = false
    /// While Avela clicks, its own bar must not be in the way.
    var stepAside: (Bool) -> Void = { _ in }
    var letGo: () -> Void = {}

    init(_ agent: Agent, _ board: Board) {
        self.agent = agent
        self.board = board
        screen = NSScreen.main ?? NSScreen.screens[0]
        agent.submit = { [weak self] in self?.ask($0) }
        agent.listen = { [weak self] in self?.listen() }
        agent.stop = { [weak self] in self?.stop() }
        agent.tap = { [weak self] in self?.tapped() }
        // Only Tab or a click on the question ends the mouse wait.
        review.onApproval = { [weak self] in
            guard let self else { return }
            self.input = self.takeover.answer(since: self.input)
        }
        takeover.onPerson = { [weak self] act in
            Task { @MainActor in self?.interrupted(act) }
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
                if task != nil || pumping != nil || picking != nil || agent.question != nil || agent.signingIn { stirred = .now }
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
            if voice, task == nil, pumping == nil, picking == nil, next.isEmpty, stirred == since { stop() }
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
        if early != nil { spokenRequest = first; confirm(first) }
        settled += Hearing.first(count, of: words)
        (early, spent) = (nil, nil)
    }
    private func rest(_ all: String) -> String {
        if let rest = Hearing.rest(of: all, after: settled) { return rest }
        // Something else is being said by now.
        settled = []
        return all
    }
    // “It” may be something on screen, even just after the task ended.
    private func wantsOff(_ words: String) -> Bool {
        let fresh = (task == nil || early != nil) && pumping == nil && !wondering
            && lastWork.map { $0.duration(to: .now) >= .seconds(90) } != false
        return Self.isOff(words, fresh: fresh)
    }
    private func expireQuestion() {
        if task == nil, wondered != nil, !wondering {
            wondered = nil
            afterTask = AfterTask()
        }
    }
    private func hear(_ all: String) {
        guard voice else { return }
        (stirred, changed) = (.now, .now)
        hearing = true
        shutdown?.cancel()
        expireQuestion()
        claim(rest(all))
        let words = rest(all)
        guard !words.isEmpty else { return }
        // A partial “stop” may still become “stop listening” or “stop when done”.
        if settled.isEmpty, task != nil || pumping != nil, ["stop it", "stop now", "cancel"].contains(Self.bare(words)) { return halt() }
        guess?.cancel()
        // Let “never mind, stay on” and local commands finish before guessing.
        let phrase = Self.bare(words)
        if Self.isStop(words) || wantsOff(words) || AfterTask.split(words) != nil || AfterTask.stayOn(words)
            || phrase.contains("screenshot") || phrase.hasPrefix("never mind") || phrase.hasPrefix("nevermind")
            || phrase.wholeMatch(of: #/(?:(?:please|can you|could you|would you) )*(?:please|can you|could you|would you|take|grab|full|take a|grab a|turn yourself|turn yourself off after|when you're done)/#) != nil { return }
        // The next part waits for the first one.
        if !settled.isEmpty, task != nil { return }
        if task == nil, agent.question == nil, !wondering, let moves = Quick.moves(words) { return move(moves, over: false) }
        // A speculative Live request would replace the running task, even for a local command.
        if pumping != nil || (isLive && task != nil && early == nil) || (wondering && afterTask.requested) { return }
        if isLive, task == nil, !Budget.left { leaveLive() }
        if isLive, Self.bare(words) != spent {
            // The line opens with the first words, so it's there by the end of the clause.
            do { try live.wake() } catch {
                isLive = false
                say(error.localizedDescription)
            }
        }
        guard !Settings.wanted(words), !Guide.wanted(words), !Memory.wanted(words), !Trail.wanted(words), task == nil || isLive, agent.question == nil, !agent.signingIn, Self.bare(words) != spent, Hearing.pause(after: words) < 1 else { return }
        guess = Task {
            // Once the words hold still, they are probably all of them.
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, voice, task == nil || isLive else { return }
            if isLive, quick(words) == nil {
                spent = Self.bare(words)
                ask(words, early: true)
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
        hearing = false
        stirred = .now
        guess?.cancel()
        shutdown?.cancel()
        expireQuestion()
        claim(rest(all))
        let words = rest(all), goesOn = !settled.isEmpty
        defer { settled = [] }
        if words.isEmpty { return }
        let beforeOff = AfterTask.split(words)
        if task == nil, agent.question == nil, !wondering, let moves = Quick.moves(beforeOff ?? words) {
            if isLive { live.forget() }
            if beforeOff != nil { afterTask.request() }
            move(moves, over: true)
            if pumping == nil, afterTask.requested { finish("", acted: true) }
            return
        }
        moved = 0
        let said = Self.bare(words)
        defer { spent = nil }
        if AfterTask.stayOn(words) {
            if early != nil { halt(keeps: true) }
            if isLive { live.forget() }
            shutdown?.cancel()
            for i in next.indices {
                if let job = AfterTask.split(next[i].words) { next[i].words = job }
            }
            if task != nil || wondering { afterTask.stay() } else { afterTask = AfterTask() }
            return
        }
        if goesOn, wantsOff(words), AfterTask.split(all) == nil {
            // The first clause already ran. An ambiguous ending like “and quit”
            // belongs to the task, not to the voice session.
            if task != nil {
                saids += 1
                next.append(Said(id: saids, words: words))
            }
            return
        }
        if (goesOn && wantsOff(words)) || beforeOff == "" {
            if early != nil { halt(keeps: true) }
            if isLive { live.forget() }
            if task != nil || pumping != nil || wondering { afterTask.request() }
            else if !goesOn { stop() }
            return
        }
        if wantsOff(words) { return stop() }
        if screenshot(beforeOff ?? words, turnOff: beforeOff != nil) { return }
        if let rest = beforeOff, Self.bare(rest) == spent || early.map(Self.bare) == Self.bare(rest) {
            if task != nil { afterTask.request() }
            if early != nil { spokenRequest = rest; confirm(rest) }
            return
        }
        if said == spent {
            // Not once it is over, or it would count for the next request.
            if early != nil { spokenRequest = words; confirm(words) }
            return
        }
        // A request that runs without Live leaves its sound behind.
        if isLive, quick(words) != nil || Settings.wanted(words) || Guide.wanted(words) || Memory.wanted(words) || Trail.wanted(words) || Self.isStop(words) || agent.question.map({ Self.answer(words, to: $0.scope) != nil }) == true { live.forget() }
        if let early, Self.bare(early) == said { spokenRequest = words; return confirm(words) }
        let response = beforeOff ?? words
        if agent.signingIn {
            if isLive { live.forget() }
            if ["done", "go on", "continue", "i'm done", "im done", "okay", "ok", "i'm in"].contains(Self.bare(response)) {
                if beforeOff != nil { afterTask.request() }
                signedIn = true
            }
            if !Self.isStop(words) { return }
        }
        if Self.isStop(words) { return halt() }
        if let question = agent.question {
            let answer = Self.answer(response, to: question.scope)
            if answer != nil, beforeOff != nil {
                afterTask.request()
                if isLive { live.forget() }
            }
            switch answer {
            case true? where !question.keyOnly: return question.answer(true)
            case false?: return question.answer(false)
            // Said yes to paying or deleting, which takes the key.
            case true?: return
            // Anything else changes the request, so what was asked about is off.
            case nil: question.answer(false)
            }
        } else if waits(words) {
            if isLive { live.forget() }
            saids += 1
            next.append(Said(id: saids, words: words))
            // The other half of one sentence is nothing to talk about.
            if goesOn { return }
            // The pill tells what comes of it, as soon as the AI knows.
            return Sounds.shared.play(.heard)
        }
        ask(words, aloud: true)
    }
    /// These belong to the person even while a task owns a background window.
    private func screenshot(_ words: String, turnOff: Bool) -> Bool {
        if let step = Screenshot.command(words) {
            if early != nil { halt(keeps: true) }
            if isLive { live.forget() }
            if turnOff { afterTask.request() }
            take(step.kind ?? .area)
            return true
        }
        guard Self.bare(words).contains("screenshot") else { return false }
        do {
            guard let change = try Screenshot.change(words) else { return false }
            if early != nil { halt(keeps: true) }
            let old = Memory.shared.facts
            let message = try Memory.shared.learn(change)
            if task == nil {
                errand += 1
                trail.remembers(over: old, for: errand)
            }
            say(message)
            if turnOff {
                afterTask.request()
                if task == nil, pumping == nil, !wondering { finish(message, acted: true, delay: 6) }
            }
        } catch {
            if early != nil { halt(keeps: true) }
            say(error.localizedDescription)
        }
        if isLive { live.forget() }
        return true
    }

    private func take(_ kind: Screenshot) {
        do {
            try startScreenshot(kind)
            if task == nil, pumping == nil, !wondering, afterTask.requested { finish("", acted: true) }
        } catch {
            afterTask = AfterTask()
            say(error.localizedDescription)
        }
    }

    private func startScreenshot(_ kind: Screenshot) throws {
        guard picking == nil else { throw Trouble("Finish selecting the screenshot area first.") }
        let shortcut = try kind.shortcut()
        guard Hands.allowed else { throw Trouble("Allow Avela to use Accessibility first.") }
        try hands.screenshot(shortcut)
        lastWork = .now
        guard kind == .area else { return }
        picking = Task { [weak self] in
            let deadline = ContinuousClock.now + .seconds(180)
            try? await Task.sleep(for: .milliseconds(350))
            while !Task.isCancelled, await Task.detached(operation: { Screenshot.picking }).value {
                guard !Task.isCancelled else { return }
                if ContinuousClock.now >= deadline {
                    self?.cancelSelection()
                    return
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
            if !Task.isCancelled { self?.picking = nil }
        }
    }

    private func cancelSelection() {
        picking?.cancel()
        picking = nil
        shutdown?.cancel()
        afterTask = AfterTask()
        if modelMayCapture, task != nil { halt() }
    }

    /// Queue new requests even in Live. Only a correction replaces the current work.
    private func waits(_ words: String) -> Bool {
        (task != nil || pumping != nil) && early == nil && spent == nil && !Self.isChange(words)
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
        ask(said.words, told: said.told, aloud: true, queued: true)
    }
    /// What was said since the last step, for the AI.
    private func news() -> String {
        let new = next.filter { !$0.told }
        for i in next.indices { next[i].told = true }
        return new.isEmpty ? "" : "\n\nWhile you worked, the person said:\n" + new.map { "s\($0.id): \(AfterTask.split($0.words) ?? $0.words)" }.joined(separator: "\n")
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
        begin()
        let hands = hands, area = (currentScreen() ?? screen).area
        let mine = turn, since = takeover.mouse.acts
        pumping = Task {
            await bindWindow()
            let focus = await Task.detached { Hands.destination(in: hands.window) }.value
            guard mine == turn, !Task.isCancelled else { return }
            guard !hands.background || hands.window != nil else {
                queue = []; pumping = nil
                finish("", acted: false, failed: true)
                return
            }
            let app = appName
            // “Undo that” can't mean what was before those any more.
            trail.forget()
            var failed = false
            while !queue.isEmpty, voice, mine == turn {
                let step = queue.removeFirst()
                lastWork = .now
                lately = (step, .now)
                do {
                    let waited = try await waitForPerson(mine, pointer: false)
                    if waited || appName != app { throw Hands.Shared("The screen may have changed.") }
                    _ = try await Task.detached {
                        try await hands.perform(step, on: area, focus: focus, since: since, stop: { Current.turn != mine })
                    }.value
                } catch is Hands.Shared {
                    guard (try? await waitForPerson(mine, pointer: false)) != nil else { break }
                    let rest = ([step] + queue).compactMap(\.text).joined(separator: ", ")
                    ask(rest, plain: true, resume: "\n\n(Return to \(app) and press these remaining arrow keys. Not said by the user.)")
                    break
                } catch { failed = true; break }
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard mine == turn else { return }
            queue = []
            pumping = nil
            if task == nil, afterTask.requested || !next.isEmpty { finish("", acted: true, failed: failed) }
        }
    }
    private func confirm(_ words: String) {
        lastWork = .now
        saidLately = saidLately.suffix(5) + [words]
        approvals.begin(words)
        recent.begin(words)
        early = nil
        // Never the person's own words. The AI finds a short name for it.
        agent.title = ""
        agent.phase = .thinking
        Sounds.shared.play(.heard)
    }

    func ask(_ text: String, early guessed: Bool = false, plain: Bool = false, told: Bool = false, undo: [Trail.Done] = [], resume: String = "", aloud: Bool = false, queued: Bool = false) {
        shutdown?.cancel()
        if !queued, !guessed, resume.isEmpty, undo.isEmpty, !plain {
            let replacement = task != nil && early == nil && (!aloud || Self.isChange(text))
            let newJob = wondering && (Quick.step(text) != nil || Self.isChange(text) && !["no", "nope"].contains(Self.bare(text)))
            if replacement || newJob { afterTask = AfterTask() }
        }
        let stripped = guessed || !resume.isEmpty ? nil : AfterTask.split(text)
        if stripped == "" {
            if task != nil || pumping != nil || wondering { afterTask.request() } else { stop() }
            return
        }
        if !guessed { expireQuestion() }
        let text = stripped ?? text
        if stripped != nil {
            afterTask.request()
            if isLive { live.forget() }
        }
        if !guessed, !plain, let step = Screenshot.command(text) {
            if early != nil { halt(keeps: true) }
            take(step.kind ?? .area)
            return
        }
        if !guessed, resume.isEmpty, undo.isEmpty, Trail.wanted(text) { return takeBack(text) }
        if !guessed, Memory.wanted(text) || Guide.wanted(text) || Settings.wanted(text) || Self.isClear(text) {
            if early != nil || spent != nil { halt(keeps: true) }
            if afterTask.requested, task == nil { finish("", acted: true) }
            if Memory.wanted(text) { return showMemory() }
            if Guide.wanted(text) { return showGuide() }
            return Self.isClear(text) ? board.close() : showSettings()
        }
        // The bar stays out. Only Put Away sends it to the Dock.
        if !guessed, !queued, wantsOff(text) { return stop() }
        guard Self.ready else { afterTask = AfterTask(); return needsSetup() }
        if !guessed {
            if !plain, task == nil || early != nil, let step = quick(text) { return run(step, text) }
        }
        // It may have clicked already when the sentence turned out to be longer.
        spokenRequest = aloud ? text : nil
        modelMayStop = Self.isOff(text, fallback: true) && (!queued || !Self.isOff(text))
        modelMayCapture = Screenshot.requested(text)
        (incomplete, localWork, late) = (false, false, false)
        let begun = early != nil && acted
        if !begun { errand += 1 }
        (undoing, thinks) = (!undo.isEmpty || (!resume.isEmpty && undoing), true)
        agent.waiting = false
        stepAside(false)
        task?.cancel()
        lastPointer = nil
        lately = nil
        wondered = nil
        if let question = agent.question {
            approvals.refuse()
            question.answer(false)
        }
        pumping?.cancel()
        pumping = nil
        queue = []
        turn += 1
        let mine = turn
        Current.turn = mine
        askedAt = .now
        // A guess isn't what they said yet.
        recent.finish("Stopped")
        (stalls, stuck, calls) = (Stalls(), nil, 0)
        acted = false
        early = guessed ? text : nil
        if !guessed { confirm(text) }
        screen = currentScreen() ?? screen
        letGo()
        if resume.isEmpty && !begun { begin() }
        takeover.start()
        task = Task {
            do {
                await bindWindow()
                try check(mine)
                await face()
                try check(mine)
                let shot = hands.background && hands.window == nil ? nil : try await capture(mine)
                refused = 0
                restyled = false
                let act: Mind.Act = { [weak self] arguments in
                    guard let self else { throw CancellationError() }
                    // Opening an app is safe before the sentence is over. The rest is once it
                    // is clear what they want, unless it sends, pays or deletes.
                    let steps = try Steps.parse(arguments), harmless = steps.allSatisfy { $0.effect == .none }
                    if steps.contains(where: { $0.action == .screenshot || $0.action == .remember || $0.action == .forget }) { try await self.certain(mine) }
                    else if !harmless || !steps.allSatisfy({ $0.action == .open }) { try await self.certain(mine, harmless: harmless) }
                    let (note, shot) = try await self.act(arguments, mine)
                    return (note + (await self.news()), shot)
                }
                // Hold possible refusals until the whole answer is known.
                let mayTurnOff = modelMayStop
                let said: @Sendable (String) -> Void = { [weak self] words in
                    if !mayTurnOff { Task { @MainActor in self?.write(words, mine) } }
                }
                let words = (voice ? "(said aloud) \(text)" : text) + (begun ? "\n\n(You began before they had finished saying this. Part of it may be done already, so look first and only do what is missing. Not said by the user)" : "")
                    + (told ? "\n\n(They said this while you did the task before. If you did it as part of that already, answer with an empty message. Not said by the user)" : "")
                var reply: String
                var now = shot, rest = resume, spoken = (aloud || guessed) && isLive && stripped == nil && !queued
                while true {
                    let list = board.ledger + recent.context + rest + (undo.isEmpty ? "" : Trail.ask(undo))
                        + Memory.shared.ledger + others() + (now.map { Control.list($0.controls, on: $0.area) } ?? "\n(No task window. Use open first.)")
                    do {
                        reply = voice && isLive
                            ? try await live.ask(text, spoken: spoken, more: list, shot: now, act: act, said: said)
                            : try await mind.ask(words + list, shot: now, act: act, said: said)
                        break
                    } catch let checkpoint as Checkpoint {
                        rest = "\nLast result: " + checkpoint.result
                    } catch is Live.OverLimit {
                        try check(mine)
                        leaveLive()
                        rest = ""
                    }
                    try check(mine)
                    spoken = false
                    now = try await settled(mine)
                    rest += "\n(Continue the same job. Check what remains. Do not repeat completed actions.)\n" + recent.current
                }
                try await certain(mine)
                try await lastClause(mine)
                await picking?.value
                try check(mine)
                if mayTurnOff, Self.refusesOff(reply), !acted, !localWork, !approvals.unfinished, !approvals.declined,
                   !incomplete, !needsPicture, stuck == nil, pumping == nil {
                    afterTask.modelRequest()
                    reply = ""
                }
                let answer = Self.picked(reply)
                let duration = Self.stay(answer.text, answer.pick)
                write(reply, mine, done: true)
                reply = answer.text
                recent.finish(approvals.declined ? "Declined" : "Last answer", answer: reply)
                let pending = Self.plain(reply).hasSuffix("?")
                let failed = approvals.declined || approvals.unfinished || incomplete || needsPicture || stuck != nil
                end(pending: pending || approvals.unfinished)
                if acted && !approvals.declined { Sounds.shared.play(.done) }
                if pending { wondered = .now }
                // A question comes first. What is said then is the answer to it.
                finish(reply, acted: acted || localWork || mayTurnOff, failed: failed, pending: pending, delay: duration)
            } catch is CancellationError {
                guard mine == turn else { return }
                let wanted = afterTask.requested
                afterTask = AfterTask()
                end()
                if wanted, stuck == nil { show("I couldn’t finish the task.") }
                if let stuck { show(stuck) }
                goOn()
            } catch {
                guard mine == turn, (try? await certain(mine)) != nil else { return }
                afterTask = AfterTask()
                recent.finish("Interrupted", answer: error.localizedDescription)
                end()
                Sounds.shared.play(.trouble)
                show(error.localizedDescription)
                goOn()
            }
        }
    }
    /// A quick first clause can finish before “and then turn off” is final.
    private func lastClause(_ mine: Int) async throws {
        while hearing || spent != nil || !settled.isEmpty {
            try check(mine)
            if changed.duration(to: .now) > .seconds(3) { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try check(mine)
    }

    private func finish(_ reply: String, acted: Bool, failed: Bool = false, pending: Bool = false, delay: Double? = nil) {
        if afterTask.requested, !reply.isEmpty {
            readUntil = max(readUntil, .now + .seconds(delay ?? Self.stay(reply, .brief) ?? 6))
        }
        let outcome = afterTask.finish(reply, acted: acted, failed: failed, pending: pending, queued: !next.isEmpty)
        if outcome == .failed, Self.plain(reply).isEmpty { show("I couldn’t finish the task.") }
        if !pending, !next.isEmpty { return goOn() }
        if outcome == .stop {
            shutdown = Task {
                try? await Task.sleep(until: readUntil, clock: .continuous)
                await picking?.value
                guard !Task.isCancelled, task == nil, pumping == nil, next.isEmpty, agent.question == nil, !agent.signingIn else { return }
                stop()
            }
        } else if outcome == .stay, !pending, thinks, Self.isOver(reply, acted: acted) { restAfterTask() }
    }

    /// This month's money is used up. The other AI takes over.
    private func leaveLive() {
        isLive = false
        live.close()
        show("Live reached this month’s limit, so \(Maker.chosen.name) takes over.")
    }
    /// Waits until the person has finished the sentence this was guessed from.
    private func certain(_ mine: Int, harmless: Bool = false) async throws {
        let start = ContinuousClock.now
        while let words = early {
            // In a loud room the end comes late. Words that stay the same are enough.
            if harmless, Hearing.isWhole(words), changed.duration(to: .now) > .milliseconds(600) { break }
            if start.duration(to: .now) > .seconds(60) {
                if mine == turn { halt() }
                throw CancellationError()
            }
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
        recent.begin(words)
        errand += 1
        (undoing, thinks) = (undo, false)
        (modelMayCapture, incomplete, late) = (false, false, false)
        acted = false
        var step = said
        lately = (said, .now)
        turn += 1
        let mine = turn
        Current.turn = mine
        screen = currentScreen() ?? screen
        // “Click” means where the person points.
        let quick = [.click, .doubleClick, .rightClick].contains(step.action) && step.x == nil
        if quick {
            let mouse = NSEvent.mouseLocation
            screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? screen
            let frame = screen.frame
            step.x = (mouse.x - frame.minX) / frame.width * 1000
            step.y = (frame.maxY - mouse.y) / frame.height * 1000
        }
        letGo()
        begin(at: quick ? step.point(in: screen.area) : nil)
        if quick, let frame = hands.window?.frame, let point = step.point(in: screen.area) {
            step.x = (point.x - frame.minX) / frame.width * 1000
            step.y = (point.y - frame.minY) / frame.height * 1000
        }
        agent.name(Self.name(of: said))
        agent.phase = .acting
        takeover.start()
        let ready = step
        input = takeover.mouse.acts
        let hands = hands
        task = Task {
            do {
                await bindWindow()
                try check(mine)
                let app = appName
                let target = await Task.detached { Hands.destination(in: hands.window) }.value
                try check(mine)
                guard app == appName else {
                    return ask(words, plain: true, resume: "\n(Return to \(app) before acting.)")
                }
                focus = target
                // A click means where the mouse is. Everything else goes to the window in use.
                if ready.x == nil { await face() }
                let result = try await perform([ready], mine, quick: quick || [.open, .window, .scroll].contains(ready.action))
                if result.retry != .none {
                    if acted || (ready.action == .type && needsPicture) {
                        afterTask = AfterTask()
                        end()
                        show("Avela may have finished part of that step. Check the result before trying again.")
                        return goOn()
                    }
                    let context = "\n\n(The original app was \(app). \(result.notes.joined(separator: " ")) Not said by the user.)"
                    return ask(words, plain: true, resume: context)
                }
                // Long enough to be read.
                try await Task.sleep(for: .milliseconds(350))
                try await lastClause(mine)
                if mine == turn {
                    recent.finish(approvals.declined ? "Declined" : "Ran", answer: result.notes.joined(separator: " "))
                    let failed = approvals.declined || approvals.unfinished || incomplete || late
                    end()
                    finish("", acted: true, failed: failed)
                }
            } catch let trouble as Trouble where mine == turn {
                if undo || ready.action == .type {
                    // Trying again would take back something older.
                    afterTask = AfterTask()
                    end()
                    Sounds.shared.play(.trouble)
                    show(trouble.localizedDescription)
                    return goOn()
                }
                // No app of that name, for example. The AI can work it out.
                task = nil
                ask(words, plain: true)
            } catch {
                if mine == turn {
                    end()
                    finish("", acted: false, failed: true)
                }
            }
        }
    }
    /// Takes back what the last request did. What the person did is theirs.
    private func takeBack(_ words: String) {
        let idles = task != nil && !undoing && trail.requests.last?.id != errand
        halt(keeps: true)
        if idles {
            afterTask = AfterTask()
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
            return finish("", acted: true)
        }
        ask(words, plain: true, undo: last.done)
    }
    private func note(_ step: Step, for job: Int) {
        guard !undoing, step.action.acts else { return }
        let target = step.control.flatMap { number in controls.first { $0.id == number }?.name } ?? ""
        trail.add(step, in: (hands.window?.app ?? NSWorkspace.shared.frontmostApplication)?.localizedName ?? "", on: target, for: job)
    }
    private func act(_ arguments: Any, _ mine: Int) async throws -> (note: String, shot: Shot?) {
        try check(mine)
        let batch = try Steps.parse(arguments)
        if batch.contains(where: Steps.turnsOff) { try await certain(mine) }
        let steps = afterTask.work(batch, authorized: modelMayStop)
        if steps.isEmpty {
            return (afterTask.requested ? "Finish any remaining work first. Avela will turn off after success." : "Keep listening. Finish the person's request.", nil)
        }
        menuAt = nil
        if approvals.declined {
            recent.finish("Declined")
            throw CancellationError()
        }
        if let progress = steps.first?.progress, !progress.isEmpty { recent.progress = progress }
        if needsPicture {
            failedSteps += 1
            if failedSteps > Mind.maxCorrections {
                stuck = "I couldn’t verify the last step. Check the result before trying again."
                throw CancellationError()
            }
            var shot = try await settled(mine)
            shot.retry = .resume
            return ("Nothing else ran. Verify the previous edit in this picture before continuing.", shot)
        }
        let grants = approvals.used
        if steps.contains(where: { $0.action.acts || $0.action == .password || $0.action == .screenshot }) { incomplete = false }
        let result: Result
        do { result = try await perform(steps, mine) }
        catch {
            if mine == turn { incomplete = true }
            throw error
        }
        try check(mine)
        incomplete = incomplete || result.retry != .none || late
        failedSteps = 0
        var notes = result.notes
        let old = screen
        // What was opened can be on another screen. A look around stays where it is.
        if result.changed, steps.last?.action != .screen { await face() }
        var shot = result.changed || steps.last?.action == .move ? try await settled(mine) : nil
        shot?.retry = result.retry
        let hands = hands
        if result.retry == .none, let spot = menuAt, await Task.detached(operation: { Hands.menu(at: spot, in: hands.window) }).value?.open == false {
            notes.append("It has closed again since then, probably because the person used the keyboard or mouse. Click it once more.")
        }
        try check(mine)
        agent.phase = .thinking
        if screen != old || steps.contains(where: { $0.action == .screen }) { notes.append("This image is of the screen \(screen.localizedName)." + others()) }
        switch stalls.observe(steps, look: seen ?? 0, waiting: result.retry == .yielded || hasNews, advanced: approvals.used > grants) {
        case .proceed: break
        case .retry: notes.insert("You are repeating steps without progress. Try another way now.", at: 0)
        case .stop:
            let done = recent.progress.split(whereSeparator: { ".!?\n".contains($0) }).first
            let progress = done.map { " " + String($0.prefix(100)) + "." } ?? ""
            stuck = "I stopped because I couldn’t make progress." + progress
            recent.finish("Stopped", answer: stuck ?? "")
            throw CancellationError()
        }
        let note = notes.isEmpty ? "Done. Look at the picture before saying it worked." : notes.joined(separator: " ")
        trace?(steps, note)
        calls += 1
        if calls >= 20, !approvals.declined {
            calls = 0
            throw Checkpoint(result: String(note.prefix(2000)) + news())
        }
        let context = shot != nil && hands.window != nil ? "\n(Task window: \(appName).)" : ""
        return (note + context + (shot.map { Control.list($0.controls, on: $0.area) } ?? ""), shot)
    }
    /// Keep the task alive for as long as they need the Mac.
    private func waitForPerson(_ mine: Int, pointer: Bool) async throws -> Bool {
        await picking?.value
        let start = ContinuousClock.now
        var waited = false
        defer { if mine == turn { agent.waiting = false } }
        while !hands.separate, hands.busy(pointer: pointer) {
            try check(mine)
            waited = true
            if !agent.waiting, start.duration(to: .now) >= .seconds(1) { agent.waiting = true }
            try await Task.sleep(for: .milliseconds(30))
        }
        try check(mine)
        return waited
    }

    private typealias Result = (notes: [String], changed: Bool, retry: Shot.Retry)
    private func perform(_ steps: [Step], _ mine: Int, quick: Bool = false) async throws -> Result {
        // One that is too long doesn't replace a good one.
        if let doing = steps.first?.doing, doing.count <= Agent.longest { agent.name(doing) }
        agent.phase = .acting
        let hands = hands
        let original = hands.window
        let displayArea = original?.frame ?? screen.area
        var notes: [String] = [], changed = false
        for (index, var step) in steps.enumerated() {
            try check(mine)
            await picking?.value
            try check(mine)
            if step.action == .screenshot {
                guard modelMayCapture else { throw Trouble("Only take a screenshot when the person asks for one.") }
                try startScreenshot(step.kind ?? .area)
                await picking?.value
                try check(mine)
                localWork = true
                notes.append("Screenshot shortcut pressed. Verify the result before using it.")
                continue
            }
            let pointing = [.move, .click, .doubleClick, .rightClick, .drag, .scroll].contains(step.action)
            if step.action.draws {
                recent.ran(step)
                if !undoing { trail.draws(over: board.cards.mapValues(\.drawing), for: errand) }
                draw(step)
                localWork = true
                continue
            }
            if step.action == .open, Settings.isOwn(step.text ?? "") {
                // Not before the work is done. The window would take the keys and clicks.
                settingsWait = true
                localWork = true
                notes.append("Your settings open for the person as soon as you are done. You can't see or click that window.")
                continue
            }
            if step.action.reads {
                notes.append(try await look(in: step, mine))
                try check(mine)
                if [.copy, .picture].contains(step.action) { localWork = true }
                continue
            }
            if step.action == .later {
                if let name = step.text, next.contains(where: { "s\($0.id)" == step.id }) { agent.mention(name, next: true) }
                notes.append("\(step.id ?? "") comes after this task.")
                continue
            }
            if step.action == .remember {
                if let change = try Screenshot.authorized(step.text ?? "", spoken: spokenRequest) {
                    let old = Memory.shared.facts
                    say(try Memory.shared.learn(change))
                    if !undoing { trail.remembers(over: old, for: errand) }
                    localWork = true
                    notes.append(change.keys == nil ? "Shortcut forgotten." : "Shortcut saved.")
                    continue
                }
                guard Memory.isTheirs(step.text ?? "", said: saidLately + [early ?? ""]) else { throw Trouble("Only what the person just said themselves can be remembered. Use their own words, or leave it.") }
                if !undoing { trail.remembers(over: Memory.shared.facts, for: errand) }
                let fact = try Memory.shared.add(step.text ?? "")
                localWork = true
                notes.append("Kept as m\(fact.id). The person sees it.")
                say("I’ll remember: \(fact.text)")
                continue
            }
            if step.action == .forget {
                let id = Int(step.id?.dropFirst() ?? "") ?? 0
                if let kind = Memory.shared.facts.first(where: { $0.id == id })?.kind {
                    let change = try Screenshot.change(spokenRequest ?? "")
                    guard change?.kind == kind, change?.keys == nil else { throw Trouble("Say which screenshot shortcut to forget.") }
                }
                if !undoing { trail.remembers(over: Memory.shared.facts, for: errand) }
                if let old = Memory.shared.remove(id) {
                    localWork = true
                    notes.append("Forgotten. The person sees it.")
                    say("I forgot: \(old.text)")
                } else { notes.append("There is no \(step.id ?? "") to forget.") }
                continue
            }
            if step.action == .include {
                if let i = next.firstIndex(where: { "s\($0.id)" == step.id }) {
                    let request = next.remove(at: i).words
                    let words = AfterTask.split(request) ?? request
                    if words != request { afterTask.request() }
                    modelMayCapture = modelMayCapture || Screenshot.requested(words)
                    spokenRequest = words
                    saidLately = saidLately.suffix(5) + [words]
                    approvals.begin(words)
                    recent.include(words)
                    if let doing = step.text { agent.mention(doing) }
                    notes.append("\(step.id ?? "") belongs to this task now.")
                } else { notes.append("There is no \(step.id ?? "") to include any more.") }
                continue
            }
            if step.action == .screen {
                let all = NSScreen.screens
                if index + 1 < steps.count { incomplete = true }
                if all.count < 2 { incomplete = true; notes.append("There is only one screen.") } else {
                    let other = all[((all.firstIndex(of: screen) ?? 0) + 1) % all.count]
                    if hands.background {
                        guard let window = Hands.Window.list().first(where: { other.area.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }) else {
                            incomplete = true
                            notes.append("There’s no app window on the other screen.")
                            break
                        }
                        hands.window = window
                    }
                    screen = other
                    changed = true
                }
                break
            }
            if hands.background, hands.window == nil, ![.open, .openChat, .wait].contains(step.action), !(quick && pointing) {
                throw Trouble("Open the window you want Avela to use first.")
            }
            let area: CGRect
            if step.action == .scroll, step.x == nil {
                guard let frame = await Task.detached(operation: { hands.window?.frame ?? Windows.inUse() }).value else {
                    throw Trouble("There is no focused window to scroll.")
                }
                area = frame
                (step.x, step.y) = (500, 500)
            } else { area = displayArea }
            if step.action == .password {
                var prior: NSRunningApplication?
                defer {
                    if let prior, NSWorkspace.shared.frontmostApplication?.processIdentifier == hands.window?.owner { prior.activate() }
                }
                if let window = hands.window {
                    while hands.busy(pointer: true) { try await Task.sleep(for: .milliseconds(30)); try check(mine) }
                    if hands.separate { prior = NSWorkspace.shared.frontmostApplication }
                    try check(mine)
                    try await Task.detached {
                        guard Current.turn == mine else { throw CancellationError() }
                        try window.raise()
                    }.value
                    try await Task.sleep(for: .milliseconds(100))
                    guard await Task.detached(operation: { window.inFront }).value else { throw Trouble("Bring the sign-in window to the front.") }
                }
                try check(mine)
                let signed = await signIn(area, mine)
                try check(mine)
                if !signed || index + 1 < steps.count { incomplete = true } else { localWork = true }
                notes.append(signed ? "The user is done signing in. Look at the picture to see whether it worked." : "No password field is open any more, or the user didn't sign in. Look at the picture.")
                try check(mine)
                changed = true
                break
            }
            let keys = step.action == .type || step.action == .press
            var needsPointer = !pointing && !keys && !quick
            var stale: Bool {
                if hands.separate || (hands.background && [.open, .openChat].contains(step.action)) { return false }
                if touched { return true }
                return self.hands.busy(pointer: needsPointer)
            }
            func retry(_ reason: String, began: Bool = false) async throws -> Result {
                let waited = try await waitForPerson(mine, pointer: needsPointer)
                // A field an app never exposes mustn't buy endless free pictures.
                let activity = waited || touched
                if !activity && !began && index == 0 { refused += 1 }
                let free = index == 0 && !began && (activity || refused <= 2)
                let progress = index == 0 ? "" : "Steps 1 through \(index) ran. "
                let rest = began ? "Later steps didn't run." : "Step \(index + 1) and later steps didn't run."
                notes.append(progress + reason + " " + rest + " Use the new picture, return to the needed app or tab yourself and continue the task.")
                return (notes, true, free ? .yielded : .resume)
            }
            if stale || (thinks && capturedArea != nil && capturedArea != displayArea) {
                return try await retry("The screen may have changed.")
            }
            if step.action == .openChat {
                let url = try chats.link(step.id, step.text)
                do {
                    guard try await hands.show(url, since: input, stop: { Current.turn != mine }) else { throw Trouble("The Claude app isn't on this Mac, or doesn't open chats.") }
                } catch let shared as Hands.Shared { return try await retry(shared.localizedDescription) }
                recent.ran(step)
                note(step, for: errand)
                notes.append("Opened the Claude app. Look whether the right chat is open.")
                changed = true
                needsPicture = true
                acted = true
                if index + 1 < steps.count { incomplete = true }
                break
            }
            // A click was chosen on a picture from before that change.
            if let number = step.control {
                guard let now = await locate(number, area), area.contains(now.middle) else {
                    if stale { return try await retry("The screen may have changed.") }
                    incomplete = true
                    notes.append("Control \(number) isn't there any more, so that click and what came after it were not done. Choose from the new list or picture.")
                    changed = true
                    break
                }
                try check(mine)
                step.x = (now.middle.x - area.minX) / area.width * 1000
                step.y = (now.middle.y - area.minY) / area.height * 1000
            }
            if changed, step.control == nil, [.click, .doubleClick, .rightClick, .drag].contains(step.action) {
                incomplete = true
                notes.append("The screen changed, so the click and what came after it were not done. Look at the new picture and choose again.")
                break
            }
            let step = step
            // Our own preceding click or shortcut can have moved the focus.
            if keys, let previous = steps[..<index].last(where: { $0.action.acts }) {
                if [.click, .doubleClick].contains(previous.action), let route = lastPointer?.route {
                    let target = await Task.detached { Hands.destination(in: hands.window) }.value
                    try check(mine)
                    guard target.pid == route.window.owner,
                          await Task.detached(operation: { target.contains(route.point, in: route.window) }).value else {
                        return try await retry("The clicked field did not get focus.")
                    }
                    try check(mine)
                    focus = target
                } else if ![.press, .type].contains(previous.action) {
                    return try await retry("Check which window has focus before sending keys.")
                }
            }
            // This reads the screen and can wait for a slow app.
            // An unknown button is no reason to ask. What sends, pays, deletes or agrees is.
            let aim = await Task.detached { hands.danger(step, on: area) }.value
            var effect = aim.effect
            var real = false, fresh = false
            try check(mine)
            if let route = aim.route {
                real = route.needsMouse
                if let last = lastPointer, last.turn == mine, route.repeats(last.route) {
                    let sameItem = step.item.isEmpty || last.item.isEmpty || last.item == step.item
                    if sameItem, !real, route.action != .move, last.failed(on: route, turn: mine, seen: seen) {
                        real = (try? await eyes.glance(at: screen.display, window: hands.window)) == last.look
                    }
                    if real || route.menu || last.effect != .none {
                        effect = Hands.stronger(effect, last.effect)
                        fresh = effect != .none && sameItem
                    }
                }
            }
            if step.action == .press, let lastShortcut, hands.separate, lastShortcut.window == hands.window,
               lastShortcut.text == step.text, lastShortcut.look == seen, effect == .none {
                real = (try? await eyes.glance(at: screen.display, window: hands.window)) == seen
            }
            if pointing { needsPointer = real || aim.route == nil }
            if step.action == .scroll, steps[index].x == nil,
               aim.route?.window.owner != focus?.pid || aim.route?.window.frame != area {
                return try await retry("The focused window is covered or changed. Choose a visible scroll point.")
            }
            let useMouse = real
            if idle, let point = step.point(in: area) {
                let start = Date.now
                let target = await Task.detached { hands.target(at: point) }.value
                trace?([step], "at \(Int(step.x ?? -1)),\(Int(step.y ?? -1)) is \(target.map { "\($0.role) “\($0.name)”" } ?? "unknown"), said \(step.effect), found \(effect), \(Int(Date.now.timeIntervalSince(start) * 1000)) ms")
            }
            try check(mine)
            if stale || (thinks && capturedArea != nil && capturedArea != displayArea) {
                return try await retry("The screen may have changed.")
            }
            if hands.window != nil, [.click, .doubleClick, .rightClick, .drag].contains(step.action),
               aim.document != focus?.document {
                return try await retry("The page changed.")
            }
            if step.action == .doubleClick, effect != .none {
                incomplete = true
                notes.append("Use a single click for this action. Nothing was double-clicked.")
                break
            }
            let prior = approvals
            if effect != .none && effect != .move {
                // They may have just said “make it Friday”.
                if thinks, hasNews {
                    incomplete = true
                    notes.append("That step and what came after it were not done yet, because the person has just said something. Read it first.")
                    break
                }
                // Never in the middle of a sentence. It could end with “but don’t send it”.
                let start = ContinuousClock.now
                while early != nil || !settled.isEmpty {
                    try check(mine)
                    if start.duration(to: .now) > .seconds(60) { throw CancellationError() }
                    try await Task.sleep(for: .milliseconds(15))
                }
                // They see what it is about before they are asked.
                if let point = step.point(in: area) { await pointer.go(to: point, in: hands.window.map { aim.route?.window ?? $0 }) }
                let before = await scene(step, area)
                try check(mine)
                if (aim.route != nil && before.document != aim.document) || stale || (thinks && hasNews) || early != nil || !settled.isEmpty {
                    return try await retry("The screen or request may have changed.")
                }
                guard await allowed(step, effect, area, app: aim.route?.app ?? appName, target: before.name, document: before.document, fresh: fresh) else {
                    try check(mine)
                    if late, touched { return try await retry("No approval was given.") }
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
                let looksOff = (now.target.isEmpty || effect == .pay) && (now.look == nil || now.look != before.look)
                let same = await Task.detached { hands.danger(step, on: area) == aim }.value
                try check(mine)
                if touched || (thinks && hasNews) || !same || now.document != before.document || now.target != before.target || now.name != before.name || looksOff {
                    approvals = prior
                    return try await retry("The target changed. Get fresh approval if needed.")
                }
            }
            if let point = step.point(in: area) {
                if effect == .none || effect == .move { await pointer.go(to: point, in: hands.window.map { aim.route?.window ?? $0 }) }
                try check(mine)
                if step.action != .move { pointer.press() }
            }
            let job = errand
            if idle {
                incomplete = true
                notes.append("Rehearsal at \(Int(step.x ?? -1)),\(Int(step.y ?? -1)). Nothing was clicked. Stop here.")
                break
            }
            if keys, focus == nil { return try await retry("Check the keyboard focus first.") }
            await picking?.value
            try check(mine)
            let since = input, target = focus, drawn = pointer
            let separate = hands.separate
            let tracksOpen = hands.background && [.click, .doubleClick, .press].contains(step.action)
            let existing = tracksOpen ? Set(Hands.Window.list().map(\.id)) : []
            stepAside(pointing && !hands.background)
            // Another step may use the menu, and then it's no surprise that it closes.
            menuAt = nil
            // Stop can archive the request while the event is in flight.
            recent.pending = "Possibly partial: \(step.action.rawValue) \(effect.rawValue) \(step.item.prefix(80)). Verify before repeating."
            defer { if mine == turn { recent.pending = "" } }
            if step.action.acts { needsPicture = true }
            let work = Task.detached {
                try await hands.perform(step, on: area, sure: effect != .none, quick: quick, focus: target,
                                        since: since, aim: aim, real: useMouse, drawn: drawn, stop: { Current.turn != mine })
            }
            let result: String?
            do {
                defer { if mine == turn { stepAside(false) } }
                result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            } catch let shared as Hands.Shared {
                try check(mine)
                recent.pending = ""
                if aim.route?.menu == true { needsPointer = true }
                if !shared.began { approvals = prior }
                if shared.began {
                    recent.ran(step, effect: effect)
                    acted = true
                    note(step, for: job)
                }
                return try await retry(shared.localizedDescription, began: shared.began)
            }
            // Done, so “undo that” has to know of it, also when they have gone on by now.
            try check(mine)
            note(step, for: job)
            lastPointer = nil
            lastShortcut = nil
            if step.action == .press, separate, !real, !changed, let window = hands.window, let text = step.text, let seen {
                lastShortcut = (window, text, seen)
            }
            if let route = aim.route {
                if hands.background, [.click, .doubleClick, .rightClick].contains(route.action),
                   let current = (hands.window ?? route.window).current { hands.window = current }
                lastPointer = Direct.Attempt(turn: mine, route: route, effect: effect,
                                             look: changed || real || route.menu || !displayArea.contains(route.point) ? nil : seen, item: step.item)
            }
            if tracksOpen, let window = hands.window {
                // Mouse-up is queued in the other process. Give it a chance to open its window.
                if [.click, .doubleClick].contains(step.action) {
                    try await Task.sleep(for: .milliseconds(80))
                    try check(mine)
                }
                if let opened = await Task.detached(operation: { Hands.Window.main(window.owner) }).value,
                   !existing.contains(opened.id), opened.id != window.id, !window.pops.contains(where: { $0.id == opened.id }) {
                    try check(mine)
                    hands.window = opened
                    lastPointer = nil
                }
            }
            try check(mine)
            acted = acted || step.action.acts
            refused = 0
            recent.ran(step, effect: effect)
            clicked = step.point(in: area) ?? clicked
            if step.action.acts, step.action != .window { Windows.justMoved = false }
            if let note = result {
                notes.append(note)
                if note.contains(Hands.isOpen) { menuAt = step.point(in: area) }
            }
            changed = changed || step.action != .move
            if effect != .none || [.open, .window].contains(step.action) || hands.window != original {
                if index + 1 < steps.count {
                    incomplete = true
                    notes.append("Use the new picture for the remaining steps.")
                }
                break
            }
            if thinks, touched {
                let done = keys ? "The keys for step \(index + 1) were sent. Check the result before adding anything." : "Step \(index + 1) ran."
                return try await retry(done, began: true)
            }
        }
        try check(mine)
        return (notes, changed, .none)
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
    private func settled(_ mine: Int) async throws -> Shot {
        try check(mine)
        if hands.background && hands.window == nil { throw Trouble("Open the window you want Avela to use first.") }
        if let window = hands.window {
            guard let current = window.current else { throw Trouble("The task window closed.") }
            hands.window = current
        }
        let before = seen
        var look = try await eyes.glance(at: screen.display, window: hands.window)
        for round in 0..<9 {
            try await Task.sleep(for: .milliseconds(30))
            let next = try await eyes.glance(at: screen.display, window: hands.window)
            let still = next == look
            look = next
            if still, next != before || round >= 2 { break }
        }
        return try await capture(mine)
    }
    private func capture(_ mine: Int) async throws -> Shot {
        await picking?.value
        try check(mine)
        let hands = hands, acts = takeover.mouse.acts
        let target = await Task.detached { Hands.destination(in: hands.window) }.value
        try check(mine)
        let shot = try await eyes.look(at: screen.display, window: hands.window)
        try check(mine)
        needsPicture = false
        input = acts
        focus = target
        seen = shot.look
        capturedArea = shot.area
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
            if mine == turn { agent.signingIn = false; agent.phase = .acting }
        }
        signedIn = false
        var field: Scan.Secret?, seen = false, gone = 0
        let start = ContinuousClock.now
        while mine == turn, !Task.isCancelled, !signedIn, start.duration(to: .now) < .seconds(180) {
            let scan = await Scan.read(area, covered: true, only: hands.window)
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
        return wanted.find(in: await Scan.read(area, only: hands.window).controls)
    }
    /// What a step is about to hit, to compare before and after a question.
    private func scene(_ step: Step, _ area: CGRect) async -> (target: String, name: String, look: Int?, document: URL?) {
        let hands = hands, point = step.point(in: area), keys = [.press, .type].contains(step.action)
        let target = await Task.detached { (keys ? Hands.focused(in: hands.window) : point.flatMap { hands.target(at: $0) }) }.value
        let document = await Task.detached { Hands.document(at: point, in: hands.window) }.value
        return (target?.role ?? "", target?.name ?? "", try? await eyes.glance(at: screen.display, window: hands.window), document)
    }
    private func check(_ mine: Int) throws {
        if mine != turn || Task.isCancelled { throw CancellationError() }
    }

    private func allowed(_ step: Step, _ effect: Step.Effect, _ area: CGRect, app: String, target: String, document: URL?, fresh: Bool = false) async -> Bool {
        let mine = turn
        let point = step.point(in: area)
        guard !Task.isCancelled else { return false }
        guard !approvals.declined else { return false }
        let browser = ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac", "company.thebrowser.Browser"].contains(app)
        let needsHost = browser || effect == .agree && !step.audience.isEmpty || (step.site.contains(".") && step.site != app)
        let job = (needsHost && document?.host() == nil) || effect == .run || step.action == .drag ? nil : Consent.Job(step, effect: effect, app: app, host: document?.host())
        var address = document.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        address?.fragment = nil
        let path = address?.string ?? document?.absoluteString
        if let job, !undoing, !fresh || job.access,
           approvals.allow(job, item: step.item, target: target, document: path) { return true }
        let scoped = job.flatMap {
            $0.question.count <= 500 && $0.fits(target, item: step.item)
                && approvals.available($0, item: step.item, document: path) ? $0 : nil
        }
        let action = effect == .run ? "run the command" : Self.verb(effect, "")
        let location = document?.host() ?? hands.window?.app?.localizedName ?? app
        let label = target.filter { !$0.unicodeScalars.contains(where: { $0.properties.isBidiControl }) }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let detail = label.isEmpty ? "" : " (\(label.prefix(100)))"
        let background = hands.separate
        let how = "Press Tab to "
        let prompt = (scoped?.question ?? how + action + detail) + " · \(location)"
        agent.phase = .paused
        Sounds.shared.play(.ask)
        late = false
        var limit: Task<Void, Never>?
        let answer = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            var open = true
            let question = Agent.Question(words: prompt, scope: "\(effect.rawValue) \(scoped?.count ?? 1)", keyOnly: effect == .pay || effect == .delete || effect == .run || Consent.isWeighty(target)) { [weak self] in
                guard open else { return }
                open = false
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
            review.show(question, at: background ? nil : spot, below: CGPoint(x: frame.midX, y: frame.maxY - Bar.below - agent.pillHeight))
        }
        limit?.cancel()
        guard mine == turn else { return false }
        agent.phase = .acting
        if !answer && !(late && touched) { approvals.refuse() }
        if answer, let scoped {
            return approvals.allow(scoped, item: step.item, target: target, document: path, yes: true)
        }
        return answer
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
        let area = hands.window?.frame.size ?? screen.frame.size
        return picture.plain(CGRect(x: x / 1000, y: y / 1000, width: width / area.width, height: height / area.height)).map { "clear" + $0 }
    }
    private func draw(_ step: Step) {
        let area = hands.window.map { window in
            CGRect(x: window.frame.minX, y: NSScreen.screens[0].frame.maxY - window.frame.maxY,
                   width: window.frame.width, height: window.frame.height)
        } ?? screen.frame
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
        guard mine == turn, early == nil, !restyled, !text.isEmpty, done || task != nil else { return }
        // Short ones come at once. A longer one starts early, in a box that is
        // already as wide as it will get, so the words never move.
        if done, text.count < 48 { show(text) } else if text.count >= 48 { show(text, wide: true) }
        if done {
            if let time = Self.stay(text, pick) { fade(text, after: time) }
            else { fades += 1 }
        }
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

    private func end(pending: Bool = false) {
        if task != nil { lastWork = .now }
        recent.finish("Stopped")
        if !pending && !approvals.declined { approvals = Consent.Approvals() }
        agent.waiting = false
        stepAside(false)
        pointer.leave()
        agent.signingIn = false
        task = nil
        early = nil
        agent.title = ""
        agent.mention("")
        agent.question?.answer(false)
        agent.question = nil
        review.close()
        agent.phase = voice ? .listening : .idle
        if !voice { takeover.stop() }
        if settingsWait {
            settingsWait = false
            showSettings()
        }
    }
    /// Works on the screen with the window in use, wherever the mouse is.
    private func face() async {
        let mine = turn, hands = hands
        guard NSScreen.screens.count > 1, let window = await Task.detached(operation: { hands.window?.frame ?? Windows.inUse() }).value, mine == turn, !Task.isCancelled else { return }
        func shared(_ screen: NSScreen) -> CGFloat { let part = screen.area.intersection(window); return part.isNull ? 0 : part.width * part.height }
        if let best = NSScreen.screens.max(by: { shared($0) < shared($1) }), shared(best) > 0 { screen = best }
    }
    /// Tells the AI what it doesn't see.
    private func others() -> String {
        let all = NSScreen.screens.filter { $0 != screen }
        let context = hands.window.map { "\n(You see only the task window of \($0.name). Use open to work in another app.)" } ?? ""
        guard !all.isEmpty else { return context }
        let apps = Windows.elsewhere(all.map(\.area))
        return context + "\n\n(You see the screen \(screen.localizedName). " + zip(all, apps).map { "The screen \($0.localizedName) shows " + ($1.isEmpty ? "no windows" : $1.prefix(8).joined(separator: ", ")) }.joined(separator: ". ") + ". Not said by the user)"
    }
    /// Ends what is running and keeps listening.
    private func halt(keeps: Bool = false) {
        if !keeps {
            hearing = false
            picking?.cancel()
            picking = nil
            readUntil = .now
            afterTask = AfterTask()
            wondered = nil
            shutdown?.cancel()
            next = []; spent = nil; moved = 0; queue = []; settled = []
        }
        approvals = Consent.Approvals()
        turn += 1
        Current.turn = turn
        agent.waiting = false
        guess?.cancel()
        pumping?.cancel()
        pumping = nil
        queue = []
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
        hearing = false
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
    /// Hands sees input directly, even while the main thread is busy.
    private func interrupted(_ act: Takeover.Act) {
        if act == .key { review.typed = .now }
        if act == .escape, picking != nil { return cancelSelection() }
        if act == .escape, task != nil || pumping != nil || guess != nil {
            if early != nil || !settled.isEmpty { return stop() }
            let declined = agent.question != nil
            halt()
            if declined { approvals.refuse() }
        }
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
    /// Match the whole request. Only widen the phrasing for a confirmed refusal.
    nonisolated static func isOff(_ words: String, fresh: Bool = false, fallback: Bool = false) -> Bool {
        guard !words.contains(where: { "\"“”".contains($0) }) else { return false }
        var rest = bare(words).replacing("your self", with: "yourself")
        rest = rest.replacing(#/^(?:(?:uh|um|uhm|yeah|yes|yep|ok|okay|so|well|alright|hey|avela|please|just|now|thanks|thank you|actually|go ahead(?: and)?|you can|(?:can|could|would|will) you) )+/#, with: "")
        rest = rest.replacing(#/(?: (?:please|now|right now|for now|thanks|thank you|bro|okay|ok|then|can you))+$/#, with: "")
        if ["close avela", "shut down avela", "shut avela down", "power yourself off", "power avela off"].contains(rest) { return true }
        rest = rest.replacing(#/ avela$/#, with: "")
        if rest.wholeMatch(of: #/(?:turn|shut|switch) it off/#) != nil { return fresh }
        if rest.wholeMatch(of: #/(?:turn|shut|switch) (?:(?:yourself|avela) (?:off|of)|off(?: yourself)?)/#) != nil { return true }
        if rest.wholeMatch(of: #/(?:show|shot|shout|should|shoot|shed|shit|shutting|shuts|chat|cut|shut) yourself (?:off|of)/#) != nil { return true }
        if fallback {
            rest = rest.replacing(#/^(?:i want you to|i need you to|mind|kindly) /#, with: "")
            if rest.wholeMatch(of: #/(?:turn|switch|shut|power|turning|switching|shutting|powering) (?:(?:yourself|avela) (?:off|down)|off)(?: from here)?/#) != nil { return true }
        }
        return ["shut yourself down", "put yourself away", "put avela away", "close yourself", "go away", "go to sleep", "off",
                "hang up", "end the call", "end call", "stop listening", "end the session", "end session", "goodbye", "bye",
                "that's all", "thats all", "that is all", "you're done", "youre done", "you are done", "quit"].contains(rest)
    }
    nonisolated static func refusesOff(_ reply: String) -> Bool {
        bare(plain(reply)).contains(#/\bi(?: can't| cannot| cant| am unable to|'m unable to| don't have the ability to) (?:(?:directly|actually) )?(?:(?:turn|switch|shut|power) (?:myself|avela) (?:off|down)|turn off avela|stop listening)\b/#)
    }
    nonisolated static func isClear(_ words: String) -> Bool {
        ["clear notes", "clear the notes", "clear all notes", "clear the screen", "clear screen"].contains(bare(words))
    }
    /// What they say to a question such as “Tab to send”. “Delete it” is no yes to that.
    nonisolated static func answer(_ words: String, to question: String) -> Bool? {
        let said = bare(words).split(separator: " "), asked = bare(question).split(separator: " ")
        for acts in [["send", "submit", "post"], ["delete", "remove"], ["move"]] where said.contains(where: { acts.contains(String($0)) }) && !asked.contains(where: { acts.contains(String($0)) }) { return nil }
        // “Yes, two of them” is no yes to all three.
        func number(_ word: Substring) -> Int? { word == "both" ? 2 : word == "one" ? 1 : Int(word) ?? ["two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"].firstIndex(of: String(word)).map { $0 + 2 } }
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
        Hands.point(x, y, on: area)
    }
}
extension NSScreen {
    var display: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }
    /// In global points from the top left, the way events use them.
    var area: CGRect { CGDisplayBounds(display) }
}
