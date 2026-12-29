import CoreGraphics
import Foundation
import Testing
@testable import Avela

struct StepsTests {
    private func one(_ keys: [String: Any]) throws -> Step { try Steps.parse(["steps": [keys]])[0] }
    private func words(_ keys: [String: Any]) -> String? {
        do { _ = try one(keys) } catch { return (error as? Trouble)?.words }
        return nil
    }

    @Test func readsStepsFromJSON() throws {
        let steps = try Steps.parse(#"""
            {"steps":[
              {"action":"click","x":500,"y":20.5,"effect":"none","doing":"Closing unrelated tabs"},
              {"action":"type","text":"hi\nthere","x":null,"id":"","doing":"Ignored"},
              {"action":"scroll","dy":-300},
              {"action":"clear"}
            ]}
            """#)
        #expect(steps[0] == Step(action: .click, x: 500, y: 20.5, doing: "Closing unrelated tabs"))
        #expect(steps[1] == Step(action: .type, text: "hi\nthere"))
        #expect(steps[2] == Step(action: .scroll, dy: -300))
        #expect(steps[3] == Step(action: .clear))
    }

    @Test func countsSteps() {
        let wait = ["action": "wait"]
        #expect(throws: Trouble.self) { try Steps.parse(["steps": [Any]()]) }
        #expect(throws: Trouble.self) { try Steps.parse(["steps": Array(repeating: wait, count: 9)]) }
        #expect(throws: Never.self) { try Steps.parse(["steps": Array(repeating: wait, count: 8)]) }
        #expect(throws: Trouble.self) { try Steps.parse("not json") }
        #expect(throws: Trouble.self) { try Steps.parse(["action": "wait"]) }
    }

    @Test func refusesWhatDoesNotFit() {
        let wrong: [[String: Any]] = [
            ["action": "fly"],
            ["action": "wait", "seconds": 3],
            ["action": "click"],
            ["action": "click", "x": 500],
            ["action": "click", "x": 1001, "y": 0],
            ["action": "click", "x": -1, "y": 0],
            ["action": "click", "x": true, "y": 0],
            ["action": "click", "x": "5", "y": 0],
            ["action": "click", "x": 5, "y": 5, "effect": "explode"],
            ["action": "drag", "x": 5, "y": 5],
            ["action": "scroll", "dy": 3001],
            ["action": "scroll", "dy": 1.5],
            ["action": "scroll"],
            ["action": "type", "text": ""],
            ["action": "type", "text": String(repeating: "a", count: 5001)],
            ["action": "note", "x": 1, "y": 1, "text": String(repeating: "a", count: 1201)],
            ["action": "note", "x": 1, "y": 1, "text": "a", "color": "red"],
            ["action": "note", "x": 1, "y": 1, "text": "a", "size": 300],
            ["action": "note", "x": 1, "y": 1, "text": "a", "id": "a b"],
            ["action": "clear", "id": String(repeating: "a", count: 41)],
            ["action": "open", "text": "http://example.com"],
            ["action": "open", "text": "file:///etc/passwd"],
            ["action": "open", "text": "/Applications/Mail.app"],
            ["action": "open", "text": "https://apple.com@evil.example/"],
        ]
        for keys in wrong { #expect(words(keys) != nil, "\(keys)") }
        #expect(words(["action": "click", "x": 5]) == "Step 1 (click) needs x and y from 0 to 1000 on the latest image.")
    }

    @Test func acceptsLimits() throws {
        #expect(try one(["action": "type", "text": String(repeating: "a", count: 5000)]).text?.count == 5000)
        #expect(try one(["action": "type", "text": " "]).text == " ")
        #expect(try one(["action": "scroll", "dy": 3000, "x": 0, "y": 1000]).y == 1000)
        #expect(try one(["action": "open", "text": "https://example.com/a?b=c"]).text == "https://example.com/a?b=c")
    }

    @Test func drawsWithoutEffect() throws {
        let note = try one(["action": "note", "x": 1, "y": 2, "text": "✓ a\nb", "id": "plan-1", "color": "#FFaa00", "size": 20, "effect": "send"])
        #expect(note == Step(action: .note, x: 1, y: 2, text: "✓ a\nb", id: "plan-1", color: "#ffaa00", size: 20))
        #expect(try one(["action": "arrow", "x": 1, "y": 2, "tx": 3, "ty": 4]).tx == 3)
    }

    @Test func checksSketches() throws {
        func sketch(_ paths: [[String: Any]]) -> [String: Any] {
            ["action": "sketch", "x": 0, "y": 0, "w": 100, "h": 100, "paths": paths]
        }
        let good: [String: Any] = ["d": "M0 0L100 100", "color": "#112233", "width": 2]
        #expect(try one(sketch([good])).paths == [.init(d: "M0 0L100 100", color: "#112233", width: 2)])
        #expect(words(sketch(Array(repeating: good, count: 24))) == nil)
        #expect(words(sketch(Array(repeating: good, count: 25))) != nil)
        #expect(words(sketch([])) != nil)
        #expect(words(sketch([["d": "L5 5"]])) != nil)
        #expect(words(sketch([["d": "M0 0L1 1", "width": 21]])) != nil)
    }

    @Test(arguments: [
        ("Command + Shift + T", "shift+cmd+t"), ("meta+c", "cmd+c"), ("control+Option+arrow_up", "ctrl+alt+up"),
        ("Enter", "return"), ("Escape", "esc"), ("page down", "pagedown"), ("Page-Up", "pageup"), ("pgdn", "pagedown"),
        ("cmd++", "cmd++"), ("cmd+plus", "cmd++"), ("cmd+-", "cmd+-"), ("Backspace", "delete"), ("?", "?"), ("F5", "f5"),
    ])
    func normalizesShortcuts(_ text: String, _ wanted: String) throws {
        #expect(try Steps.shortcut(text) == wanted)
        #expect(try Steps.shortcut(wanted) == wanted)
    }
    @Test(arguments: ["cmd", "cmd+", "+a", "ctrl+enter+", "a+b", "hello", "cmd+shift", "", "é"])
    func refusesShortcuts(_ text: String) {
        #expect(throws: Trouble.self) { try Steps.shortcut(text) }
    }

    @Test func schemaMatchesTheStep() throws {
        #expect(JSONSerialization.isValidJSONObject(Steps.schema))
        let steps = (Steps.schema["properties"] as? [String: Any])?["steps"] as? [String: Any]
        let keys = ((steps?["items"] as? [String: Any])?["properties"] as? [String: Any])?.keys
        let own = Mirror(reflecting: Step(action: .wait)).children.compactMap(\.label)
        #expect(Set(keys.map(Array.init) ?? []) == Set(own))
    }
}

struct HandsTests {
    @Test func mapsPositions() {
        let main = CGRect(x: 0, y: 0, width: 1512, height: 982)
        #expect(Hands.point(500, 500, on: main) == CGPoint(x: 756, y: 491))
        #expect(Hands.point(1000, 1000, on: main) == CGPoint(x: 1511, y: 981))
        // A screen to the left of the main one and higher up.
        let other = CGRect(x: -1920, y: -200, width: 1920, height: 1080)
        #expect(Hands.point(0, 0, on: other) == CGPoint(x: -1920, y: -200))
        #expect(Hands.point(500, 500, on: other) == CGPoint(x: -960, y: 340))
        #expect(Hands.point(1000, 1000, on: other) == CGPoint(x: -1, y: 879))
        #expect(Hands.point(nil, 5, on: main) == nil)
    }

    @Test func glidesQuickly() {
        #expect(Hands.glideTime(0, .fast) == 0)
        #expect(Hands.glideTime(300, .fast) < 0.05)
        #expect(Hands.glideTime(5000, .fast) == 0.09 && Hands.glideTime(5000, .instant) == 0)
    }

    @Test(arguments: [
        ("Send", Step.Effect.send), ("Send Message", .send), ("Post", .send), ("publish", .send), ("Submit…", .send),
        ("Pay $12.00", .pay), ("Buy Now", .pay), ("Place your order", .pay), ("Submit order", .pay), ("Subscribe", .pay),
        ("Delete", .delete), ("Yes, delete it", .delete), ("Empty Trash…", .delete), ("Don’t Save", .delete), ("Erase", .delete),
        ("Agree", .agree), ("Accept Terms", .agree), ("Install", .agree),
        ("Sender", .none), ("Posts", .none), ("Payment methods", .none), ("Buyers", .none), ("Installed", .none),
        ("Send to Back", .none), ("Accept all cookies", .none), ("Undo send", .none), ("Cancel", .none), ("", .none),
        ("Delete these seven files and everything else you never needed again, says study", .none),
    ])
    func readsNames(_ name: String, _ effect: Step.Effect) {
        #expect(Hands.effect(named: name) == effect)
    }

    @Test func readsKeys() {
        #expect(Hands.effect(pressing: "Command+Backspace", in: "com.apple.finder") == .delete)
        #expect(Hands.effect(pressing: "alt+cmd+delete", in: "com.apple.finder") == .delete)
        #expect(Hands.effect(pressing: "cmd+delete", in: "com.apple.TextEdit") == .none)
        #expect(Hands.effect(pressing: "cmd+enter", in: "com.apple.mail") == .send)
        #expect(Hands.effect(pressing: "cmd+shift+d", in: "com.apple.mail") == .send)
        #expect(Hands.effect(pressing: "enter", in: "com.mitchellh.ghostty") == .run)
        #expect(Hands.effect(pressing: "cmd+return", in: "net.imput.helium") == .send)
        #expect(Hands.effect(pressing: "ctrl+enter", in: "com.google.Chrome") == .send)
        #expect(Hands.effect(pressing: "cmd+return", in: "com.googlecode.iterm2") == .none)
        #expect(Hands.effect(typing: "ls\n", in: "com.apple.Terminal") == .run)
        #expect(Hands.effect(typing: "ls", in: "com.apple.Terminal") == .none)
        #expect(Hands.effect(typing: "a\nb", in: "com.apple.TextEdit") == .none)
        #expect(Hands.effect(typing: "hi\n", in: "com.apple.MobileSMS") == .send)
    }

    @Test func keepsTheStrongerEffect() {
        #expect(Hands.stronger(.none, .send) == .send)
        #expect(Hands.stronger(.pay, .none) == .pay)
        #expect(Hands.stronger(.agree, .delete) == .delete)
    }

    @Test func cutsTextIntoPieces() {
        #expect(Hands.pieces("a\r\nb\tc") == [.text("a"), .key(36), .text("b"), .key(48), .text("c")])
        let long = String(repeating: "👩‍👩‍👧‍👦é", count: 20)
        let runs = Hands.pieces(long).compactMap { if case .text(let run) = $0 { run } else { nil } }
        #expect(runs.joined() == long)
        #expect(runs.allSatisfy { $0.utf16.count <= 16 })
    }

    @Test func findsApps() {
        let names = ["Google Chrome", "Google Drive", "Mail", "Mullvad VPN", "Roblox", "RobloxStudio", "Visual Studio Code"]
        #expect(Hands.match("MAIL", among: names) == ["Mail"])
        #expect(Hands.match("chrome", among: names) == ["Google Chrome"])
        #expect(Hands.match("Google", among: names) == ["Google Chrome", "Google Drive"])
        #expect(Hands.match("Roblox.app", among: names) == ["Roblox"])
        #expect(Hands.match("vscode", among: names) == ["Visual Studio Code"])
        #expect(Hands.match("oogle", among: names).isEmpty)
        #expect(Hands.match(" ", among: names).isEmpty)
    }

    @Test func findsKeysOnOtherLayouts() throws {
        // French: A is where a US keyboard has Q, and digits need Shift.
        let french: (CGKeyCode, Int) -> String? = { code, state in
            switch (code, state >> 8) {
            case (12, 0), (12, 1): "a"
            case (0, 0), (0, 1): "q"
            case (18, 0): "&"
            case (18, 2): "1"
            default: nil
            }
        }
        #expect(try #require(Keys.find("a", command: true, typed: french)) == (12, false))
        #expect(try #require(Keys.find("1", command: false, typed: french)) == (18, true))
        #expect(try #require(Keys.find("1", command: true, typed: french)) == (18, false))
        // No layout, so the US places.
        #expect(try #require(Keys.find("c", command: true) { _, _ in nil }) == (8, false))
        #expect(try #require(Keys.find("+", command: true) { _, _ in nil }) == (24, true))
    }
    @MainActor @Test func readsTheRealLayout() {
        for key in "abcdefghijklmnopqrstuvwxyz".map(String.init) { #expect(Keys.find(key, command: true) != nil) }
    }

    @Test func noticesThePerson() {
        final class Count: @unchecked Sendable { var person = 0, escape = 0 }
        let count = Count(), takeover = Takeover()
        takeover.onPerson = { _ in count.person += 1 }
        takeover.onEscapeTwice = { count.escape += 1 }
        takeover.saw(key: 0, mark: Hands.mark, at: 0)
        #expect(count.person == 0)
        takeover.saw(key: nil, at: 1)
        takeover.saw(key: 53, at: 2)
        takeover.saw(key: 53, again: true, at: 2.5)
        #expect(count.person == 2 && count.escape == 0)
        takeover.saw(key: 53, at: 2.9)
        #expect(count.escape == 1)
        takeover.saw(key: 53, at: 3)
        takeover.saw(key: 53, at: 4.5)
        #expect(count.escape == 1)
    }
}

struct EyesTests {
    private func picture(_ marks: [CGRect] = []) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 1440, height: 900, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1440, height: 900))
        context.setFillColor(gray: 0, alpha: 1)
        for mark in marks { context.fill(mark) }
        return try #require(context.makeImage())
    }

    @Test func ignoresABlinkingCursor() throws {
        let empty = try #require(Look(picture()))
        #expect(try #require(Look(picture())).hash == empty.hash)
        #expect(try empty.matches(#require(Look(picture([CGRect(x: 700, y: 400, width: 1, height: 12)])))))
        #expect(try !empty.matches(#require(Look(picture([CGRect(x: 700, y: 400, width: 60, height: 20)])))))
    }

    @Test func scalesDownOnly() {
        #expect(Eyes.size(for: CGSize(width: 1512, height: 982), scale: 2) == CGSize(width: 1440, height: 935))
        #expect(Eyes.size(for: CGSize(width: 1080, height: 1920), scale: 1) == CGSize(width: 810, height: 1440))
        #expect(Eyes.size(for: CGSize(width: 1024, height: 768), scale: 1) == CGSize(width: 1024, height: 768))
    }
}
