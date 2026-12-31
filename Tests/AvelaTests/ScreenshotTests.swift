import AppKit
import Testing
@testable import Avela

struct ScreenshotTests {
    @Test func thirtyRequests() {
        let area = [
            "Take a screenshot", "screenshot this", "screenshot", "grab a screenshot", "Please screenshot.",
            "Can you please take a screenshot?", "screenshot please", "please can you screenshot this",
            "Screenshot this window", "screenshot part of the screen", "take a screenshot of this window",
            "grab a screenshot of part of the screen", "Could you take a screenshot please?", "screenshot, can you?",
            "grab a screenshot please", "take a screenshot of this", "screenshot the window", "screenshot an area",
            "screenshot a selection", "can you screenshot this window please",
        ]
        let full = [
            "Screenshot the whole screen", "full screenshot", "take a full screenshot", "grab a full screenshot",
            "screenshot the entire screen", "take a screenshot of the whole screen", "please screenshot the full screen",
            "Full screen screenshot", "please take a full screenshot", "can you grab a full screenshot please?",
        ]
        for words in area + full {
            let step = Quick.step(words)
            #expect(step?.action == .screenshot && step?.kind == (full.contains(words) ? .full : .area), "\(words)")
        }
    }

    @Test func twentyOtherSentences() {
        for words in [
            "open my screenshots", "delete the screenshot", "what is in this screenshot", "take a screenshot and send it to Sam",
            "what's a screenshot", "don't take a screenshot", "screenshot this and save it", "find the last screenshot",
            "show screenshots", "send a screenshot", "where are my screenshots", "move this screenshot", "the screenshot",
            "screenshot this window and close it", "crop my screenshot", "please email this screenshot", "full screenshot of Sam",
            "my screenshot shortcut is command shift 2", "take a screenshot in ten seconds", "screenshot the whole screen twice",
        ] { #expect(Quick.step(words) == nil, "\(words)") }
    }

    @Test func captureNeedsARequest() {
        for words in ["“take a screenshot”", "how to take a screenshot", "I have a screenshot",
                      "read the page", "type take a screenshot", "don’t take a screenshot", "open the screenshot and send it"] {
            #expect(!Screenshot.requested(words), "\(words)")
        }
        #expect(Screenshot.requested("Open Notes and then take a screenshot"))
        #expect(Screenshot.requested("Take a screenshot and send it to Sam"))
        #expect(Screenshot.command("Take a full-screen screenshot")?.kind == .full)
    }

    @MainActor @Test func systemEventsOnly() throws {
        for (phrase, code, flags) in [
            ("command three", 20, CGEventFlags.maskCommand),
            ("command shift two", 19, [.maskShift, .maskCommand]),
            ("command shift to", 19, [.maskShift, .maskCommand]),
            ("command for", 21, .maskCommand),
            ("f twenty", 90, .maskSecondaryFn)
        ] {
            let keys = try #require(try Screenshot.change("Set my screenshot shortcut to " + phrase)?.keys)
            let shortcut = try Screenshot.resolve(keys)
            var events: [CGEventType] = []
            try Hands(background: true).screenshot(shortcut) { tap, event in
                #expect(tap == .cghidEventTap)
                #expect(event.getIntegerValueField(.keyboardEventKeycode) == Int64(code))
                #expect(event.getIntegerValueField(.eventSourceUserData) == Hands.mark)
                #expect(event.flags == flags)
                events.append(event.type)
            }
            #expect(events == [.keyDown, .keyUp])
        }
        for keys in ["", "oops+3", "3", "cmd++3", "forwarddelete"] {
            #expect(throws: Trouble.self) { try Screenshot.resolve(keys) }
        }
    }

    @Test func keysAsSpoken() throws {
        for (words, keys) in [
            ("my screenshot shortcut is command shift 2", "shift+cmd+2"), ("use option command 4 for screenshots", "alt+cmd+4"),
            ("screenshots are control shift s", "ctrl+shift+s"), ("my full screenshot is command shift one", "shift+cmd+1"),
            ("screenshots are cmd plus shift and too", "shift+cmd+2"), ("screenshots are ctrl to", "ctrl+2"),
            ("screenshots are control two", "ctrl+2"), ("screenshots are alt for", "alt+4"), ("screenshots are cmd four", "cmd+4"),
            ("screenshots are option space", "alt+space"), ("screenshots are f 13", "f13"), ("screenshots are shift F twelve", "shift+f12"),
            ("screenshots are cmd+shift+z", "shift+cmd+z"),
        ] { #expect(try Screenshot.change(words)?.keys == keys, "\(words)") }
        for bad in ["shift s", "x", "4", "f 22", "control", "cmd q p", "shift space", "command plus", "option delete"] {
            #expect(throws: Trouble.self) { try Screenshot.change("screenshots are " + bad) }
        }
    }

    @MainActor @Test func savedAndDeletedInMemory() throws {
        let name = "avela-test-\(UUID())", store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let memory = Memory(store)
        _ = try memory.add("Use Safari")
        func learn(_ words: String) throws -> String { try memory.learn(#require(try Screenshot.change(words))) }
        #expect(try learn("my screenshot shortcut is command shift two") == "Screenshots use ⇧⌘2.")
        _ = try learn("my full screenshot is command shift 1")
        let again = Memory(try #require(UserDefaults(suiteName: name)))
        #expect(again.shortcut(.area) == "shift+cmd+2" && again.shortcut(.full) == "shift+cmd+1")
        #expect(again.ledger.contains("Screenshots use ⇧⌘2"))
        _ = try learn("screenshots are f 13")
        #expect(memory.facts.count == 3 && Memory(store).shortcut(.area) == "f13")
        _ = try learn("forget my screenshot shortcut")
        #expect(Memory(store).shortcut(.area) == nil && memory.shortcut(.full) != nil)
        memory.remove(try #require(memory.facts.last?.id))
        #expect(Memory(store).shortcut(.full) == nil)
        _ = try memory.add("Screenshots use ⇧⌘9")
        #expect(Memory(store).shortcut(.area) == nil)
    }

    @Test func onlyTheTranscriptCanTeach() throws {
        let words = "my screenshot shortcut is command shift 2"
        #expect(try Screenshot.authorized(words, spoken: "remember that " + words)?.keys == "shift+cmd+2")
        #expect(try Screenshot.change(words + " and then open Notes") == nil)
        #expect(try Screenshot.authorized(words, spoken: words + " and then open Notes")?.keys == "shift+cmd+2")
        for other in [nil, "read the page", "screenshots are command shift 5", words + " or is it"] {
            #expect(throws: Trouble.self) { try Screenshot.authorized(words, spoken: other) }
        }
    }

    @Test func systemKeys() throws {
        let name = "avela-test-\(UUID())", store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        #expect(try Screenshot.area.system(store).code == 21)
        #expect(try Screenshot.full.system(store).code == 20)
        store.set(["30": ["enabled": true, "value": ["parameters": [65535, 19, 786432]]] as [String: Any],
                   "28": ["enabled": false]], forKey: "AppleSymbolicHotKeys")
        let shortcut = try Screenshot.area.system(store)
        #expect(shortcut.code == 19 && shortcut.flags == [.maskControl, .maskAlternate])
        #expect(throws: Trouble.self) { try Screenshot.full.system(store) }
        store.set(["28": ["enabled": 1, "value": ["parameters": [49, 18, 1179648]]] as [String: Any],
                   "30": ["enabled": 0]], forKey: "AppleSymbolicHotKeys")
        #expect(try Screenshot.full.system(store).code == 18)
        #expect(throws: Trouble.self) { try Screenshot.area.system(store) }
    }

    @Test func malformedSystemSettings() throws {
        let name = "avela-test-\(UUID())", store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        for params in [[20, 55, 0], [20, 127, 0], [20, 65535, 0], [20, 4, -1], [20, -1, 0], [20, 4]] {
            store.set(["30": ["enabled": true, "value": ["parameters": params]] as [String: Any]], forKey: "AppleSymbolicHotKeys")
            #expect(throws: Trouble.self) { try Screenshot.area.system(store) }
            let full = try Screenshot.full.system(store)
            #expect(full.code == 20 && full.flags == [.maskCommand, .maskShift])
        }
    }

    @Test func modelSteps() throws {
        #expect(Quick.step("part of the screen")?.kind == .area)
        let steps = try Steps.parse(#"{"steps":[{"action":"screenshot","effect":"send"},{"action":"screenshot","kind":"full"}]}"#)
        #expect(steps.map(\.kind) == [.area, .full] && steps[0].effect == .none)
        #expect(throws: Trouble.self) { try Steps.parse(#"{"steps":[{"action":"screenshot","kind":"window"}]}"#) }
    }
}

struct AfterTaskTests {
    @Test func onlyTheEnd() {
        for end in ["and then shut yourself off", "then turn off", "and when you're done go away",
                    "and when you’re done, stop listening", "and turn yourself off after that", "and then go away please"] {
            #expect(AfterTask.split("Find Sam, " + end) == "Find Sam", "\(end)")
        }
        for words in ["turn yourself off after that", "when you're done go away", "then turn off"] {
            #expect(AfterTask.split(words) == "")
        }
        for words in ["Remind me to turn off the lights", "turn off Wi-Fi and then the lights", "then turn off Wi-Fi",
                      "turn off", "turn the lights on and off", "look up shut yourself off", "save it and then turn it off"] {
            #expect(AfterTask.split(words) == nil)
        }
        #expect(Session.isOff("turn off") && AfterTask.stayOn("never mind, stay on"))
    }

    @Test func quotedAndUnrequestedOff() {
        for line in ["Type hello and then turn off", "say goodbye and turn off", "look up on and off",
                     "write “hello and then turn off”", "don't save and then turn off", "open Notes and quit"] {
            #expect(AfterTask.split(line) == nil, "\(line)")
        }
        #expect(AfterTask.split("Save, then, turn yourself off") == "Save")
        #expect(AfterTask.split("Once you’re done, switch off") == "")
        #expect(AfterTask.stayOn("Actually do not turn off"))
        var plan = AfterTask()
        let wait = Step(action: .wait)
        #expect(plan.work([Step(action: .open, text: "Avela off"), wait], authorized: false) == [wait])
        #expect(!plan.requested)
    }

    @Test func failuresNeverTransferToQueuedWork() {
        for reply in ["I did not finish.", "Please sign in to continue.", "Waiting for approval.", "Not sent."] {
            var plan = AfterTask()
            plan.request()
            #expect(plan.finish(reply, acted: true, failed: false, pending: false, queued: true) == .failed)
            #expect(plan.finish("Done", acted: true, failed: false, pending: false, queued: false) == .stay)
        }
    }

    @Test func everyStepRunsBeforeOff() throws {
        let batch = try Steps.parse(#"{"steps":[{"action":"open","text":"Avela off"},{"action":"wait"},{"action":"password"}]}"#)
        for steps in [batch, Array(batch.reversed())] {
            var plan = AfterTask()
            #expect(plan.work(steps) == steps.filter { $0.action != .open })
            #expect(plan.finish("Sign in?", acted: true, failed: false, pending: true, queued: false) == .wait)
            #expect(plan.finish("", acted: true, failed: false, pending: true, queued: false) == .wait)
            #expect(plan.finish("Done", acted: true, failed: false, pending: false, queued: true) == .wait)
            #expect(plan.finish("42", acted: false, failed: false, pending: false, queued: false) == .stop)
            #expect(Session.stay("42") == 6)
            #expect(plan.finish("Next", acted: true, failed: false, pending: false, queued: false) == .stay)
        }
    }

    @Test func failureOrCancellationForgets() {
        var plan = AfterTask()
        for reply in ["I couldn’t finish.", "I'm stuck", "Failed", ""] {
            plan.request()
            #expect(plan.finish(reply, acted: true, failed: reply.isEmpty, pending: false, queued: false) == .failed)
            #expect(!plan.requested)
        }
        plan.request()
        plan.stay()
        _ = plan.work([Step(action: .open, text: "Avela off")])
        #expect(plan.finish("Done", acted: true, failed: false, pending: false, queued: false) == .stay)
    }
}
