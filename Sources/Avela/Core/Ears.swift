import AVFoundation
import Speech
import os

// MARK: - Deciding what was heard

/// Pure rules about sound and words, so that they can be tested without a microphone.
enum Hearing {
    /// Speech from -50 to -15 dB fills the whole range.
    static func level(_ decibels: Double) -> Double {
        guard decibels.isFinite else { return 0 }
        return min(1, max(0, (decibels + 50) / 35))
    }

    static func decibels(_ samples: UnsafeBufferPointer<Float>) -> Double {
        guard !samples.isEmpty else { return -120 }
        let sum = samples.reduce(0.0) { $0 + Double($1) * Double($1) }
        return max(-120, 10 * log10(sum / Double(samples.count) + 1e-12))
    }

    /// Words that nobody ends a request with.
    private static let open: Set<String> = [
        "and", "or", "but", "so", "then", "because", "if", "when", "while", "that", "which",
        "to", "of", "in", "on", "at", "for", "from", "with", "into", "by", "about", "as", "than", "like",
        "the", "a", "an", "my", "your", "his", "her", "its", "our", "their", "this", "these", "those",
        "is", "are", "was", "can", "could", "would", "should", "please", "also", "just",
        "y", "o", "pero", "que", "de", "en", "con", "para", "por", "el", "la", "los", "las", "un", "una", "mi",
    ]
    private static let fillers: Set<String> = [
        "um", "umm", "uh", "uhh", "uhm", "er", "erm", "ah", "eh", "hm", "hmm", "mm", "mmm", "mhm", "em",
    ]
    static let shortPause = 0.7, longPause = 1.2

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’" }.map(String.init)
    }

    /// The words worth passing on, or nil for noise and fillers.
    static func clean(_ text: String) -> String? {
        guard words(text).contains(where: { !fillers.contains($0) }) else { return nil }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// How long to wait after these words before taking them as finished.
    static func pause(after text: String) -> Double {
        let line = text.trimmingCharacters(in: .whitespaces)
        guard let word = words(line).last else { return longPause }
        if line.hasSuffix(",") || line.hasSuffix("…") { return longPause }
        // “What is this?” is complete, although “this” often isn’t.
        if line.hasSuffix("?") || line.hasSuffix("!") { return shortPause }
        return open.contains(word) || fillers.contains(word) ? longPause : shortPause
    }

    private static let verbs: Set<String> = [
        "open", "close", "click", "press", "search", "find", "go", "scroll", "show", "play", "pause", "copy", "paste", "select", "move", "make", "create",
        "add", "put", "write", "type", "send", "email", "tell", "ask", "read", "check", "save", "download", "delete", "turn", "switch", "drag", "look", "reply",
    ]
    /// After one of these the rest can belong to the text itself.
    private static let dictates: Set<String> = [
        "write", "type", "say", "says", "saying", "tell", "reply", "draft", "message", "text", "email", "note", "remind", "dictate", "ask", "called", "named", "remember", "means",
    ]
    private static func tokens(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init).filter { !words($0).isEmpty } }
    /// Whether nothing said later is likely to change what these words ask for.
    static func isWhole(_ text: String) -> Bool { pause(after: text) < 1 && dictates.isDisjoint(with: words(text)) }
    /// How many words are done with, once the person goes on to the next thing: “search
    /// for cats” is, when “and then click” follows, but not when “and dogs” does.
    static func done(_ first: String, in text: String) -> Int? {
        let a = tokens(first).flatMap(words), all = tokens(text), b = all.map { words($0).joined(separator: " ") }
        guard isWhole(first), !a.isEmpty, b.count > a.count, Array(b.prefix(a.count)) == a else { return nil }
        let rest = Array(b.dropFirst(a.count))
        for link in [["and", "then"], ["and", "after", "that"], ["after", "that"], ["then"]] where rest.starts(with: link) { return a.count + link.count }
        return rest.count > 1 && ["and", "also"].contains(rest[0]) && verbs.contains(rest[1]) ? a.count + 1 : nil
    }
    /// The first words, the way they are compared.
    static func first(_ count: Int, of text: String) -> [String] { tokens(text).prefix(count).map { words($0).joined(separator: " ") } }
    /// What comes after these words. Nil when the text is another one. A few of them may
    /// have been corrected meanwhile.
    static func rest(of text: String, after done: [String]) -> String? {
        if done.isEmpty { return text }
        let now = first(done.count, of: text), same = zip(now, done).count { $0 == $1 }
        guard !now.isEmpty, Double(same) >= Double(now.count) * 0.7 else { return nil }
        return drop(done.count, of: text)
    }
    static func drop(_ count: Int, of text: String) -> String { count == 0 ? text : tokens(text).dropFirst(count).joined(separator: " ") }

    /// `quiet` is the time since the last voice, `still` since the words last changed.
    /// Words come a little after the voice, so both count. In a noisy room
    /// it never gets quiet, and words that stay the same have to do.
    static func ended(_ text: String, quiet: Double, still: Double) -> Bool {
        guard clean(text) != nil else { return false }
        return ended(pause: pause(after: text), quiet: quiet, still: still)
    }
    static func ended(pause: Double, quiet: Double, still: Double) -> Bool {
        return (quiet >= pause && still >= 0.25) || still >= pause + 1
    }
}

/// Tells a voice from the room's own noise.
struct Room {
    private(set) var floor = -60.0

    /// `seconds` is how long this sound lasted.
    /// `least` is lower for sound that macOS has cleaned, because that is quieter.
    mutating func isVoice(_ decibels: Double, seconds: Double, least: Double = -50) -> Bool {
        // The floor drops at once and rises slowly, so speech doesn't become the floor.
        floor = max(-75, min(decibels, floor + 1.5 * seconds))
        return decibels > least && decibels > floor + 9
    }
}

/// Only the plain microphone can tell whether the room is still noisy.
struct Cleaning {
    enum Reason: Equatable {
        case sound, noise(Double), quiet
    }

    private(set) var clean = false
    private var playing = false
    private var stopped = -Double.infinity
    private var switched = -Double.infinity
    private var noisy: Double?
    private var check = -Double.infinity
    private var wait = 60.0

    mutating func playback(_ on: Bool, at now: Double) -> Reason? {
        guard playing != on else { return nil }
        playing = on
        if !on { stopped = now }
        guard on, !clean else { return nil }
        noisy = nil
        clean = true
        switched = now
        check = -Double.infinity
        return .sound
    }

    /// A missing microphone can't establish three seconds of steady noise.
    mutating func interrupted() { noisy = nil }

    /// Keep the playback state so the fallback doesn't trigger another start.
    mutating func fallback(at now: Double) {
        clean = false
        noisy = nil
        switched = now
        check = now + 60
    }

    mutating func sample(at now: Double, floor: Double, voice: Bool, phrase: Bool) -> Reason? {
        if clean {
            guard !playing, now - stopped >= 8, now >= check, now - switched >= 5,
                  !voice, !phrase else { return nil }
            clean = false
            switched = now
            return .quiet
        }
        guard !playing, !voice, floor > -48 else {
            noisy = nil
            if !voice { wait = 60 }
            return nil
        }
        let since = noisy ?? now
        noisy = since
        guard now >= check, now - since >= 3, now - switched >= 5 else { return nil }
        noisy = nil
        clean = true
        switched = now
        check = now + wait
        wait = min(600, wait * 2)
        return .noise(floor)
    }
}

/// Puts together the words of one phrase from results that overlap and change.
struct Transcript {
    private var settled: [String] = []
    private var loose = ""
    /// Sound before this belongs to phrases that are done.
    private var start = 0.0

    var text: String {
        (settled + [loose]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    mutating func add(_ text: String, from: Double, to: Double, final: Bool) {
        // The last words of a finished phrase can still come again, corrected.
        guard (from + to) / 2 >= start else { return }
        if final {
            settled.append(text)
            loose = ""
        } else {
            loose = text
        }
    }

    mutating func cut(at time: Double) {
        settled = []
        loose = ""
        start = time
    }
}

// MARK: - Turning sound into words

/// Brings sound from any microphone into the format that the speech model takes.
struct Resampler {
    let format: AVAudioFormat
    private var converter: AVAudioConverter?

    init(format: AVAudioFormat) { self.format = format }

    mutating func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == format {
            converter = nil
            return buffer
        }
        // Another microphone can have another format.
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none
            // Some devices have many inputs. The voice is on the first.
            if buffer.format.channelCount > 1, format.channelCount == 1 { converter?.channelMap = [0] }
        }
        let room = Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate
        guard let converter,
            let sound = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(room) + 64)
        else { return nil }
        var given = false
        let status = converter.convert(to: sound, error: nil) { _, state in
            state.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : buffer
        }
        return status == .error ? nil : sound
    }
}

/// Takes sound on the audio thread and tells the words of the current phrase.
private protocol Recognizer: AnyObject, Sendable {
    func feed(_ buffer: AVAudioPCMBuffer)
    /// Ends the phrase and returns its words. What follows is a new phrase.
    @MainActor func cut() async -> String
    @MainActor func stop()
}

/// The speech models of macOS 26, on this Mac only.
private final class Analyzer: Recognizer, @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let format: AVAudioFormat
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let lock = NSLock()
    private var resampler: Resampler
    private var frames: Int64 = 0
    @MainActor private var transcript = Transcript()
    @MainActor private var reading: Task<Void, Never>?

    @MainActor
    init(module: SpeechTranscriber, heard: @escaping @MainActor (String) -> Void,
        failed: @escaping @MainActor () -> Void) async throws
    {
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw Trouble(Ears.Words.unavailable)
        }
        self.format = format
        resampler = Resampler(format: format)
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        self.input = input
        analyzer = SpeechAnalyzer(modules: [module])
        try await analyzer.prepareToAnalyze(in: format)
        try await analyzer.start(inputSequence: stream)
        reading = Task { @MainActor [weak self] in
            do {
                for try await result in module.results {
                    guard let self else { return }
                    let range = result.range
                    self.transcript.add(
                        String(result.text.characters), from: range.start.seconds, to: range.end.seconds,
                        final: result.isFinal)
                    heard(self.transcript.text)
                }
            } catch {}
            if !Task.isCancelled { failed() }
        }
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard let sound = resampler.convert(buffer), sound.frameLength > 0 else { return }
        // Speech counts only delivered frames, all at the model's rate. A gap adds none.
        frames += Int64(sound.frameLength)
        input.yield(AnalyzerInput(buffer: sound))
    }

    private var fed: CMTime {
        lock.withLock { CMTime(value: frames, timescale: CMTimeScale(format.sampleRate)) }
    }

    @MainActor
    func cut() async -> String {
        let end = fed
        // The final words are more accurate than the live ones, if they come soon.
        await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
            var waiting: CheckedContinuation<Void, Never>? = next
            let go = { @MainActor in
                waiting?.resume()
                waiting = nil
            }
            Task { @MainActor [analyzer] in
                try? await analyzer.finalize(through: end)
                try? await Task.sleep(for: .milliseconds(30))
                go()
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                go()
            }
        }
        let text = transcript.text
        transcript.cut(at: end.seconds)
        return text
    }

    @MainActor
    func stop() {
        reading?.cancel()
        input.finish()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }
}

/// The older recognizer, for languages or Macs without the new models.
private final class Dictation: Recognizer, @unchecked Sendable {
    private let recognizer: SFSpeechRecognizer
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    @MainActor private var task: SFSpeechRecognitionTask?
    @MainActor private var phrase = 0
    @MainActor private var text = ""
    @MainActor private var failures = 0
    private let heard: @MainActor (String) -> Void
    private let failed: @MainActor () -> Void

    @MainActor
    init(_ recognizer: SFSpeechRecognizer, heard: @escaping @MainActor (String) -> Void,
        failed: @escaping @MainActor () -> Void)
    {
        self.recognizer = recognizer
        self.heard = heard
        self.failed = failed
        begin()
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        lock.withLock { request }?.append(buffer)
    }

    @MainActor
    private func begin() {
        phrase += 1
        text = ""
        let mine = phrase
        let next = SFSpeechAudioBufferRecognitionRequest()
        next.requiresOnDeviceRecognition = true
        next.shouldReportPartialResults = true
        next.addsPunctuation = true
        lock.withLock { request = next }
        task = Self.listen(recognizer, next) { [weak self] words, over in
            Task { @MainActor in self?.receive(words, over, mine) }
        }
    }

    /// Outside the main actor, because Speech calls back on its own thread.
    private nonisolated static func listen(
        _ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
        _ done: @escaping @Sendable (String?, Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            done(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }

    @MainActor
    private func receive(_ words: String?, _ over: Bool, _ mine: Int) {
        guard mine == phrase else { return }
        if let words, !words.isEmpty {
            text = words
            failures = 0
            heard(words)
        }
        // It also ends by itself, such as after a long silence. Words wait for their cut.
        guard over else { return }
        lock.withLock { request = nil }
        guard text.isEmpty else { return }
        failures += 1
        if failures > 5 { return failed() }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            if mine == phrase { begin() }
        }
    }

    @MainActor
    func cut() async -> String {
        let words = text
        end()
        begin()
        return words
    }

    @MainActor
    func stop() {
        end()
        phrase += 1
    }

    @MainActor
    private func end() {
        lock.withLock {
            request?.endAudio()
            request = nil
        }
        task?.cancel()
        task = nil
    }
}

// MARK: - The microphone

/// What the Mac plays itself, such as a video, isn't meant for Avela. macOS can take it
/// out of what the microphone hears, the way calls do.
enum Echo {
    private static let enabled = OSAllocatedUnfairLock(initialState: true)
    /// For trials, to hear the difference.
    static var ignored: Bool {
        get { enabled.withLock { $0 } }
        set { enabled.withLock { $0 = newValue } }
    }
    /// With Bluetooth headphones nothing gets from the speaker to the microphone, and
    /// this would only make them sound worse.
    static var needed: Bool {
        guard ignored else { return false }
        var device = AudioDeviceID(0), size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var place = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &place, 0, nil, &size, &device) == noErr else { return true }
        var kind = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        place.mSelector = kAudioDevicePropertyTransportType
        guard AudioObjectGetPropertyData(device, &place, 0, nil, &size, &kind) == noErr else { return true }
        return kind != kAudioDeviceTransportTypeBluetooth && kind != kAudioDeviceTransportTypeBluetoothLE
    }
}

/// Follows output on the microphone queue, including a change of speakers.
private final class Playback {
    private let queue: DispatchQueue
    private let changed: (Bool) -> Void
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var active = true
    private var was: Bool?
    private var processes = Set<AudioObjectID>()
    private var properties = Set<AudioObjectPropertySelector>()
    private lazy var listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.refresh() }

    init(queue: DispatchQueue, changed: @escaping (Bool) -> Void) {
        self.queue = queue
        self.changed = changed
        for key in [kAudioHardwarePropertyProcessObjectList, kAudioHardwarePropertyDefaultOutputDevice] {
            if add(system, key) { properties.insert(key) }
        }
        refresh()
    }

    deinit { stop() }

    func stop() {
        guard active else { return }
        active = false
        for key in properties { remove(system, key) }
        for id in processes { remove(id, kAudioProcessPropertyIsRunningOutput) }
    }

    private func address(_ key: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: key, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private func add(_ id: AudioObjectID, _ key: AudioObjectPropertySelector) -> Bool {
        var place = address(key)
        return AudioObjectAddPropertyListenerBlock(id, &place, queue, listener) == noErr
    }

    private func remove(_ id: AudioObjectID, _ key: AudioObjectPropertySelector) {
        var place = address(key)
        AudioObjectRemovePropertyListenerBlock(id, &place, queue, listener)
    }

    private func read(_ id: AudioObjectID, _ key: AudioObjectPropertySelector) -> UInt32? {
        var place = address(key), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &place, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private func refresh() {
        guard active else { return }
        var place = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &place, 0, nil, &size) == noErr else { return }
        let stride = MemoryLayout<AudioObjectID>.stride
        var list = [AudioObjectID](repeating: 0, count: max(1, Int(size) / stride))
        guard AudioObjectGetPropertyData(system, &place, 0, nil, &size, &list) == noErr else { return }
        // Our own mixer plays silence and would otherwise keep itself running.
        let others = Set(list.prefix(Int(size) / stride).filter { id in
            guard let pid = read(id, kAudioProcessPropertyPID) else { return false }
            return pid != UInt32(getpid())
        })
        let output = kAudioProcessPropertyIsRunningOutput
        for id in processes.subtracting(others) {
            remove(id, output)
            processes.remove(id)
        }
        for id in others.subtracting(processes) where add(id, output) { processes.insert(id) }
        let playing = Echo.needed && others.contains { read($0, output) == 1 }
        guard playing != was else { return }
        was = playing
        changed(playing)
    }
}

/// Runs the audio engine away from the main thread, because starting it can block.
private final class Microphone: @unchecked Sendable {
    private let queue = DispatchQueue(label: "hover.ears", qos: .userInteractive)
    private let lock = NSLock()
    // On the queue:
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var watching = 0
    private var playback: Playback?
    private var cleaning = Cleaning()
    /// Counts changes of what plays, for the one that is still waiting.
    private var heardLast = 0
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private var wanted: Bool { !stopped.withLock { $0 } }
    private var attempt = 0
    /// Leaving out the Mac's sound gave only silence here, so it's not tried again.
    private static let plain = OSAllocatedUnfairLock(initialState: false)
    /// Recent losses of the microphone.
    private var losses: [Double] = []
    // Behind the lock:
    /// Something other than plain nothing has come from the microphone.
    private var alive = false
    private var cleaned = false
    private var generation = 0
    private var sink: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var early: [AVAudioPCMBuffer] = []
    private var levels: [Double] = []

    static let slice = 1.0 / 30

    func start() async throws {
        try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                next.resume(with: Result {
                    guard self.wanted else { throw CancellationError() }
                    if Echo.ignored, !Self.plain.withLock({ $0 }) {
                        self.playback = Playback(queue: self.queue) { [weak self] playing in
                            self?.sound(playing)
                        }
                    }
                    try self.open()
                })
            }
        }
    }

    /// Sound that came before the recognizer was ready goes to it first.
    func connect(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        early.forEach(sink)
        early = []
        self.sink = sink
    }

    deinit {
        // The tap may have held the last reference.
        if let observer { NotificationCenter.default.removeObserver(observer) }
        queue.async { [engine, playback] in
            playback?.stop()
            Self.close(engine)
        }
    }

    func stop() {
        stopped.withLock { $0 = true }
        lock.withLock {
            generation += 1
            sink = nil
            early = []
            levels = []
        }
        queue.async {
            self.playback = nil
            self.shut()
        }
    }

    /// The loudness of the next thirtieth of a second, in decibels.
    func next() -> (loud: Double, clean: Bool, generation: Int)? {
        lock.withLock {
            // Sound comes in larger pieces. Never fall more than one of them behind.
            if levels.count > 6 { levels.removeFirst(levels.count - 6) }
            return levels.isEmpty ? nil : (levels.removeFirst(), cleaned, generation)
        }
    }

    private var now: Double { ProcessInfo.processInfo.systemUptime }

    /// Every switch loses a moment of what is said. A notification isn't worth that, and it's
    /// over before the switch would be.
    private static let ding = 0.9
    private func sound(_ playing: Bool) {
        heardLast += 1
        guard playing, engine != nil else { return follow(playing) }
        let mine = heardLast
        queue.asyncAfter(deadline: .now() + Self.ding) { [weak self] in
            guard let self, heardLast == mine else { return }
            follow(true)
        }
    }
    private func follow(_ playing: Bool) {
        guard wanted, let reason = cleaning.playback(playing, at: now), engine != nil else { return }
        change(reason)
    }

    /// A reading from before a switch belongs to the old room.
    func listen(_ source: Int, floor: Double, voice: Bool, phrase: Bool) {
        queue.async { [weak self] in
            guard let self, wanted, engine != nil, playback != nil,
                  lock.withLock({ self.generation == source }),
                  let reason = cleaning.sample(at: now, floor: floor, voice: voice, phrase: phrase) else { return }
            change(reason)
        }
    }

    private func change(_ reason: Cleaning.Reason) {
        if Self.plain.withLock({ $0 }), cleaning.clean {
            playback = nil
            return
        }
        switch reason {
        case .sound: Self.log.notice("Switching to clean because sound plays")
        case .noise(let floor): Self.log.notice("Switching to clean because of noise at \(floor) dB")
        case .quiet: Self.log.notice("Switching to plain because it's quiet again")
        }
        do { try open() } catch { reopen(nil) }
    }

    private func open() throws {
        guard wanted else { throw CancellationError() }
        if cleaning.clean, !Self.plain.withLock({ $0 }) {
            // It also works without the silence, but then macOS writes errors all the time.
            for silence in [true, false] {
                guard wanted else { throw CancellationError() }
                do {
                    try open(clean: true, silence: silence)
                    Self.log.notice("Leaves out the Mac's sound, playing silence: \(silence)")
                    return watch()
                } catch { Self.log.notice("Can't leave out the Mac's sound, playing silence: \(silence): \(error.localizedDescription, privacy: .public)") }
            }
        }
        if Self.plain.withLock({ $0 }) { playback = nil }
        try open(clean: false)
        if cleaning.clean {
            Self.log.notice("Falling back to plain because cleaning is unavailable")
            cleaning.fallback(at: now)
        }
    }
    private static let log = Logger(subsystem: "com.avela.app", category: "microphone")
    /// Even a quiet room makes some sound. Exact silence means that nothing gets through.
    private func watch() {
        watching += 1
        let mine = engine, ticket = watching
        queue.asyncAfter(deadline: .now() + 3) { [weak self, weak mine] in
            guard let self, let mine, wanted, watching == ticket, engine === mine, !lock.withLock({ self.alive }) else { return }
            guard mine.isRunning else { return reopen(mine) }
            Self.plain.withLock { $0 = true }
            Self.log.notice("Nothing came through, so the Mac's sound isn't left out any more")
            do { try open() } catch { reopen(nil) }
        }
    }
    private func open(clean: Bool, silence: Bool = false) throws {
        shut()
        guard wanted else { throw CancellationError() }
        let source = lock.withLock {
            (alive, cleaned) = (false, clean)
            return generation
        }
        let engine = AVAudioEngine()
        let node = engine.inputNode
        if clean {
            try node.setVoiceProcessingEnabled(true)
            // It would turn up the noise of a quiet room, and then nobody ever seems done.
            node.isVoiceProcessingAGCEnabled = false
            // The music stays as loud as it was.
            node.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
            // Its other half cleans what an app plays, and fails all the time when that is
            // nothing at all. The mixer plays silence, in the format of the speakers.
            let speakers = engine.outputNode.outputFormat(forBus: 0)
            if silence, speakers.sampleRate > 0, speakers.channelCount > 0 { engine.mainMixerNode.outputVolume = 0 }
        }
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Trouble(Ears.Words.noMicrophone) }
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.take(buffer, source)
        }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self, weak engine] _ in
            // The engine must not be released inside its own notification.
            self?.queue.asyncAfter(deadline: .now() + 0.2) { [weak self, weak engine] in
                guard let self, let engine, wanted, self.engine === engine else { return }
                // Leaving out the Mac's sound changes the setup by itself. It runs on then.
                if clean, engine.isRunning {
                    // As long as something still comes through.
                    lock.withLock { self.alive = false }
                    watch()
                    return
                }
                reopen(engine)
            }
        }
        self.engine = engine
        engine.prepare()
        do {
            // Starting can take a while, so no lock is held for it: stop() is called on the main
            // thread. If it comes in between, its block on this queue shuts the engine again.
            guard wanted else { throw CancellationError() }
            try engine.start()
        } catch {
            shut()
            throw Trouble(Ears.Words.noMicrophone)
        }
        attempt = 0
    }

    /// The microphone changed or went away. Keep trying, since another one may come.
    private func reopen(_ old: AVAudioEngine?) {
        guard wanted, engine === old else { return }
        cleaning.interrupted()
        // Only repeated losses while cleaning are evidence against it.
        if old != nil, cleaning.clean {
            let time = now
            losses = losses.filter { time - $0 < 10 } + [time]
            if losses.count > 4 { Self.plain.withLock { $0 = true } }
        }
        do {
            try open()
        } catch {
            attempt += 1
            queue.asyncAfter(deadline: .now() + min(3, 0.3 * Double(attempt))) { [weak self] in self?.reopen(nil) }
        }
    }

    private func shut() {
        lock.withLock {
            generation += 1
            levels = []
        }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        Self.close(engine)
        engine = nil
        observer = nil
    }

    private static func close(_ engine: AVAudioEngine?) {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
    }

    /// The voice is on the first channel. The older speech recognition can't be sure to
    /// find it among several.
    private static func voice(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard buffer.format.channelCount > 1, let from = buffer.floatChannelData?[0], !buffer.format.isInterleaved,
              let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1),
              let one = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: max(1, buffer.frameLength)), let to = one.floatChannelData?[0]
        else { return buffer }
        to.update(from: from, count: Int(buffer.frameLength))
        one.frameLength = buffer.frameLength
        return one
    }
    private func take(_ whole: AVAudioPCMBuffer, _ source: Int) {
        let buffer = Self.voice(whole)
        var loud: [Double] = []
        if let samples = buffer.floatChannelData?[0] {
            let size = max(1, Int(buffer.format.sampleRate * Self.slice))
            let count = Int(buffer.frameLength)
            for start in stride(from: 0, to: count, by: size) {
                loud.append(Hearing.decibels(.init(start: samples + start, count: min(size, count - start))))
            }
        }
        lock.lock()
        defer { lock.unlock() }
        guard generation == source else { return }
        // Nothing but zeros is at the very bottom.
        if loud.contains(where: { $0 > -119 }) { alive = true }
        levels += loud
        if levels.count > 60 { levels.removeFirst(levels.count - 60) }
        if let sink { return sink(buffer) }
        early.append(buffer)
        // About ten seconds, in case the recognizer takes long to start.
        if early.count > 500 { early.removeFirst() }
    }
}

/// Turns sound into plain samples for Live.
private final class RawCopy: @unchecked Sendable {
    private var resampler: Resampler
    private let to: @Sendable (Data) -> Void
    init(_ resampler: Resampler, _ to: @escaping @Sendable (Data) -> Void) { (self.resampler, self.to) = (resampler, to) }
    /// Only the audio thread calls this.
    func pass(_ buffer: AVAudioPCMBuffer) {
        guard let sound = resampler.convert(buffer), let samples = sound.int16ChannelData?[0], sound.frameLength > 0 else { return }
        to(Data(bytes: samples, count: Int(sound.frameLength) * 2))
    }
}

// MARK: - Ears

/// Listens and tells what was said, phrase by phrase. Sound never leaves this Mac.
@MainActor
final class Ears {
    enum Words {
        nonisolated static let denied =
            "Avela needs the microphone and speech recognition. Allow both in System Settings › Privacy & Security."
        nonisolated static let noMicrophone = "Avela can’t find a working microphone. Check it in System Settings › Sound."
        nonisolated static let unavailable = "Speech recognition isn’t available in your language on this Mac."
    }

    /// Gets the sound as well, as 24 kHz mono with 16 bits, on the audio thread.
    var raw: (@Sendable (Data) -> Void)?
    /// It stopped hearing and couldn't start again.
    var lost: () -> Void = {}
    private var microphone: Microphone?
    private var recognizer: Recognizer?
    private var ticking: Task<Void, Never>?
    private var session = 0
    private var restarts = 0

    private var text = ""
    private var pause: Double?
    private var changed = ContinuousClock.now
    private var voiced = ContinuousClock.now
    private var cutting = false

    nonisolated static var allowed: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            && SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    /// Shows the system's questions if they haven't been answered yet.
    nonisolated static func ask() async -> Bool {
        guard await AVCaptureDevice.requestAccess(for: .audio) else { return false }
        return await withCheckedContinuation { next in
            SFSpeechRecognizer.requestAuthorization { next.resume(returning: $0 == .authorized) }
        }
    }

    func start(
        partial: @escaping @MainActor (String) -> Void,
        finished: @escaping @MainActor (String) -> Void,
        level: @escaping @MainActor (Double) -> Void
    ) async throws {
        stop()
        guard Self.allowed else { throw Trouble(Words.denied) }
        let mine = session
        let microphone = Microphone()
        self.microphone = microphone
        text = ""
        cutting = false
        restarts = 0
        do {
            // The microphone starts first, so that the first word isn't lost.
            try await microphone.start()
            guard mine == session else { throw CancellationError() }
            tick(microphone, partial, finished, level)
            try await recognize(microphone, mine, partial)
        } catch {
            microphone.stop()
            if mine == session { stop() }
            throw error
        }
    }

    func stop() {
        session += 1
        ticking?.cancel()
        ticking = nil
        microphone?.stop()
        microphone = nil
        recognizer?.stop()
        recognizer = nil
        text = ""
    }

    private func recognize(
        _ microphone: Microphone, _ mine: Int, _ partial: @escaping @MainActor (String) -> Void
    ) async throws {
        let made = try await Self.recognizer(
            heard: { [weak self] in
                if let self, mine == self.session { self.hear($0, partial) }
            },
            failed: { [weak self, weak microphone] in
                guard let microphone else { return }
                self?.restart(microphone, mine, partial)
            })
        guard mine == session else {
            made.stop()
            throw CancellationError()
        }
        recognizer = made
        guard let raw, let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24000, channels: 1, interleaved: true)
        else { return microphone.connect { made.feed($0) } }
        let copy = RawCopy(Resampler(format: format), raw)
        microphone.connect {
            made.feed($0)
            copy.pass($0)
        }
    }

    /// Starts recognizing again after it ended by itself, a few times at most.
    private func restart(_ microphone: Microphone, _ mine: Int, _ partial: @escaping @MainActor (String) -> Void) {
        guard mine == session else { return }
        recognizer?.stop()
        recognizer = nil
        guard restarts < 3 else { return lost() }
        restarts += 1
        Task {
            do { try await recognize(microphone, mine, partial) } catch {
                guard mine == session else { return }
                try? await Task.sleep(for: .milliseconds(300))
                restart(microphone, mine, partial)
            }
        }
    }

    private static func recognizer(
        heard: @escaping @MainActor (String) -> Void, failed: @escaping @MainActor () -> Void
    ) async throws -> Recognizer {
        let older = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer()
        let olderWorks = older?.supportsOnDeviceRecognition == true && older?.isAvailable == true
        if SpeechTranscriber.isAvailable,
            let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
        {
            let module = SpeechTranscriber(
                locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: [])
            if await AssetInventory.status(forModules: [module]) != .installed {
                let install = Task {
                    try await AssetInventory.assetInstallationRequest(supporting: [module])?.downloadAndInstall()
                }
                // The older one can work while macOS gets the new model.
                if !olderWorks { try? await install.value }
            }
            if await AssetInventory.status(forModules: [module]) == .installed,
                let analyzer = try? await Analyzer(module: module, heard: heard, failed: failed)
            {
                return analyzer
            }
        }
        guard olderWorks, let older else { throw Trouble(Words.unavailable) }
        return Dictation(older, heard: heard, failed: failed)
    }

    private func hear(_ words: String, _ partial: @MainActor (String) -> Void) {
        guard words != text else { return }
        text = words
        changed = .now
        // It works, so old failures don't count.
        restarts = 0
        // Only the clocks change between transcripts, even in a noisy room.
        let clean = Hearing.clean(words)
        pause = clean == nil ? nil : Hearing.pause(after: words)
        if !cutting, let clean { partial(clean) }
    }

    private func tick(
        _ microphone: Microphone, _ partial: @escaping @MainActor (String) -> Void,
        _ finished: @escaping @MainActor (String) -> Void, _ level: @escaping @MainActor (Double) -> Void
    ) {
        var plain = Room(), clean = Room()
        var source: Int?, last = ContinuousClock.now
        voiced = .now
        ticking = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                let sample = microphone.next()
                if sample == nil, last.duration(to: .now) > .seconds(2), let self {
                    // The microphone is gone. What was said so far still counts.
                    check(finished)
                }
                if let sample, let self {
                    last = .now
                    // A gap while the engine opens isn't a pause between words.
                    if source != sample.generation {
                        source = sample.generation
                        voiced = .now
                        changed = .now
                    }
                    let voice = sample.clean
                        ? clean.isVoice(sample.loud, seconds: Microphone.slice, least: -60)
                        : plain.isVoice(sample.loud, seconds: Microphone.slice)
                    if voice { voiced = .now }
                    microphone.listen(sample.generation, floor: plain.floor, voice: voice, phrase: cutting || !text.isEmpty)
                    level(Hearing.level(sample.loud))
                    check(finished)
                }
                try? await Task.sleep(for: .seconds(Microphone.slice))
            }
        }
    }

    private func check(_ finished: @escaping @MainActor (String) -> Void) {
        guard !cutting, !text.isEmpty, let recognizer else { return }
        let now = ContinuousClock.now
        let quiet = (now - voiced) / .seconds(1), still = (now - changed) / .seconds(1)
        // Old fillers would otherwise stick to the front of the next phrase.
        if let pause {
            guard Hearing.ended(pause: pause, quiet: quiet, still: still) else { return }
        } else if quiet <= Hearing.longPause || still <= 1 { return }
        cutting = true
        let mine = session
        Task {
            let words = await recognizer.cut()
            guard mine == session else { return }
            cutting = false
            text = ""
            if let clean = Hearing.clean(words) { finished(clean) }
        }
    }
}
