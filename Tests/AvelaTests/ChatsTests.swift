import AppKit
import Testing
@testable import Avela

/// Made-up chats in a folder of their own, written the way Claude Code writes them.
@Suite(.serialized)
final class ChatsTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "avela-chats-\(UUID().uuidString)")
    private let was = Chats.on
    init() { Chats.on = true }
    deinit {
        Chats.on = was
        try? FileManager.default.removeItem(at: folder)
    }
    private func line(_ kind: String, _ text: String, at: Date = .now, end: Bool = false, extra: JSON = [:]) -> String {
        let clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var message: JSON = ["role": kind, "content": kind == "user" ? text : [["type": "text", "text": text]]]
        if end { message["stop_reason"] = "end_turn" }
        let entry = (["type": kind, "message": message, "timestamp": clock.string(from: at)] as JSON).merging(extra) { $1 }
        return String(decoding: try! JSONSerialization.data(withJSONObject: entry), as: UTF8.self)
    }
    private func title(_ text: String) -> String { #"{"type":"custom-title","customTitle":"\#(text)","sessionId":"x"}"# }
    @discardableResult private func write(_ name: String, _ lines: [String], age: Double = 0) throws -> URL {
        let place = folder.appending(path: "project"), file = place.appending(path: name + ".jsonl")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data(lines.joined(separator: "\n").utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-age)], ofItemAtPath: file.path)
        return file
    }
    private static let essay = "Here it is:\n\nMy grandmother’s kitchen — it smelled of cumin.\n\nI learned to wait there.\n\nWant it shorter?"

    @Test func itFindsReadsAndCopiesWordForWord() throws {
        try write("a", [title("Old name"), line("user", "Write my essay about the kitchen"), line("assistant", Self.essay, end: true), title("Kitchen essay")], age: 50)
        try write("b", [title("Fix the bug"), line("user", "It crashes"), line("assistant", "Fixed.", end: true)])
        let chats = Chats(folder)
        let newest = try chats.find(nil)
        #expect(newest.contains("c1 “Fix the bug”") && newest.contains("c2 “Kitchen essay”") && !newest.contains("Old name"))
        // By its title first, and by what is in it when no title fits.
        #expect(try chats.find("kitchen essay").contains("Found by title"))
        let found = try chats.find("grandmother cumin")
        #expect(found.contains("c2 “Kitchen essay”") && found.contains("c2-2 Claude: Here it is") && !found.contains("Fix the bug"))
        #expect(try chats.show("c2", nil).contains("c2-2 Claude: Here it is"))
        // Only the essay, without what Claude said around it.
        #expect(try chats.part("c2-2", from: "My grandmother’s", to: "wait there.") == "My grandmother’s kitchen — it smelled of cumin.\n\nI learned to wait there.")
        #expect(try chats.part("c2-2", from: nil, to: nil) == Self.essay)
        #expect(throws: (any Error).self) { try chats.part("c2-2", from: "Not in it", to: nil) }
        #expect(throws: (any Error).self) { try chats.part("c2", from: nil, to: nil) }
        #expect(throws: (any Error).self) { try chats.show("c9", nil) }
        #expect(try chats.find("zebra").contains("No chat"))
    }
    @Test func onlyWhatPeopleWroteCounts() {
        let data = Data([
            line("user", "Real"), line("user", "<system-reminder>no</system-reminder>"), line("user", "Meta", extra: ["isMeta": true]), line("assistant", "Side", extra: ["isSidechain": true]),
            line("user", "Summary", extra: ["isCompactSummary": true]), #"{"type":"user","message":{"content":[{"type":"tool_result","content":"secret"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"hm"},{"type":"tool_use","name":"x","input":{"text":"y"}}]}}"#, "broken {", "", line("assistant", "Answer"),
        ].joined(separator: "\n").utf8)
        let all = Chats.messages(data)
        #expect(all.map(\.text) == ["Real", "Answer"] && all.map(\.number) == [1, 2] && all.map(\.mine) == [true, false])
    }
    @Test func itWaitsForTheWholeReply() async throws {
        let since = Date.now
        let old = [title("Essay"), line("user", "Before", at: since.addingTimeInterval(-60)), line("assistant", "Old answer", at: since.addingTimeInterval(-50), end: true)]
        let file = try write("a", old), chats = Chats(folder)
        _ = try chats.find("essay")
        let writer = Task {
            try await Task.sleep(for: .milliseconds(150))
            let asked = old + [line("user", "Shorter please", at: .now), line("assistant", "Let me look first", at: .now)]
            try Data(asked.joined(separator: "\n").utf8).write(to: file)
            try await Task.sleep(for: .milliseconds(200))
            try Data((asked + [line("assistant", "The short one", at: .now, end: true)]).joined(separator: "\n").utf8).write(to: file)
        }
        let answer = try await chats.reply("c1", since: since, patience: 5, every: 0.03, stop: { false })
        #expect(answer.contains("The short one") && !answer.contains("Let me look first") && !answer.contains("Old answer"))
        try await writer.value
        await #expect(throws: CancellationError.self) { try await chats.reply("c1", since: .now, patience: 5, every: 0.03, stop: { true }) }
    }
    @Test func newAndOldChatsHaveALink() async throws {
        let id = UUID().uuidString.lowercased()
        try write(id, [title("Essay"), line("user", "Hi", at: .now.addingTimeInterval(-90))], age: 60)
        try write("odd", [title("Odd"), line("user", "Hi", at: .now.addingTimeInterval(-90))], age: 80)
        let chats = Chats(folder)
        _ = try chats.find(nil)
        #expect(try chats.link("c1", nil).absoluteString == "claude://code/continue?session=\(id)")
        #expect(throws: (any Error).self) { try chats.link("c2", nil) }
        let new = try chats.link("new", "Why is 1+1 & 2 = \"two\"?\nThanks")
        #expect(new.absoluteString.hasPrefix("claude://code/new?q=") && !new.absoluteString.contains("+"))
        #expect(URLComponents(url: new, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "Why is 1+1 & 2 = \"two\"?\nThanks")
        // The answer in a chat that didn't exist when the request began.
        // The files only know milliseconds.
        let since = Date.now.addingTimeInterval(-0.01)
        try write(UUID().uuidString, [title("Fresh"), line("user", "Why?", at: .now), line("assistant", "Because.", at: .now, end: true)])
        #expect(try await chats.reply("new", since: since, patience: 5, every: 0.03, stop: { false }).contains("Because."))
        #expect(try Steps.parse(["steps": [["action": "open_chat", "id": "new", "text": "Hello"], ["action": "reply", "id": "new"]]]).map(\.action) == [.openChat, .reply])
        #expect(throws: (any Error).self) { try Steps.parse(["steps": [["action": "open_chat", "id": "https://x"]]]) }
    }
    @Test func picturesAreFoundAndShown() async throws {
        func send(_ files: String) -> String { #"{"type":"assistant","cwd":"\#(folder.path)","message":{"content":[{"type":"tool_use","name":"SendUserFile","input":{"files":[\#(files)]}}]}}"# }
        let space = CGColorSpaceCreateDeviceRGB(), art = CGContext(data: nil, width: 800, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let picture = folder.appending(path: "chart.png")
        try NSBitmapImageRep(cgImage: art.makeImage()!).representation(using: .png, properties: [:])!.write(to: picture)
        let since = Date.now
        try write("a", [title("Charts"), line("user", "Draw it", at: .now), send(#""chart.png", "notes.txt", "https://a.b/x.png", "/gone/old.jpg""#), line("assistant", "Here it is", at: .now, end: true), line("user", "Thanks")])
        let chats = Chats(folder)
        #expect(try chats.find("charts").contains("c1") && chats.show("c1", nil).contains("Here it is (with 2 pictures: chart.png, old.jpg)"))
        #expect(try chats.pictures("c1-2").map(\.lastPathComponent) == ["chart.png"])
        #expect(throws: (any Error).self) { try chats.pictures("c1-1") }
        try write("a", [title("Charts"), line("user", "Draw it", at: .now), send(#""chart.png""#), line("assistant", "Here it is", at: .now, end: true)])
        var seen: [URL] = []
        #expect(try await chats.reply("c1", since: since, patience: 5, every: 0.03, seen: { seen = $0 }, stop: { false }).contains("with a picture") && seen.map(\.lastPathComponent) == ["chart.png"])
        #expect(Picture.size(picture, within: CGSize(width: 360, height: 320)) == CGSize(width: 360, height: 180) && Picture.thumbnail(picture)?.width == 800)
        #expect(Picture.size(folder.appending(path: "none.png"), within: CGSize(width: 9, height: 9)) == nil)
    }
    /// The way a chat is written while Claude works: first a queue without words, then a line with them.
    @Test func aMessageToABusyChatCountsAsSent() async throws {
        let since = Date.now, clock = ISO8601DateFormatter()
        clock.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func queue(_ what: String, _ after: Double, _ text: String? = nil) -> String {
            #"{"type":"queue-operation","operation":"\#(what)","timestamp":"\#(clock.string(from: since.addingTimeInterval(after)))"\#(text.map { #","content":"\#($0)""# } ?? "")}"#
        }
        func waits(_ lines: [String]) -> Bool { Chats.waits(Data(lines.joined(separator: "\n").utf8), since: since) }
        let old = [title("Essay"), line("user", "Before", at: since.addingTimeInterval(-60)), queue("enqueue", -30)]
        #expect(!waits(old) && !waits(old + [queue("enqueue", 1, "<task-notification>")]))
        #expect(waits(old + [queue("enqueue", 1)]) && !waits(old + [queue("enqueue", 1), queue("remove", 2)]))
        #expect(waits(old + [queue("enqueue", 1), queue("remove", 2), queue("enqueue", 3)]))
        let early = old + [queue("enqueue", 1), line("assistant", "Answer to the one before", at: since.addingTimeInterval(2), end: true)]
        let file = try write("a", early), chats = Chats(folder)
        _ = try chats.find(nil)
        let writer = Task {
            try await Task.sleep(for: .milliseconds(200))
            let late = #"{"type":"attachment","timestamp":"\#(clock.string(from: since.addingTimeInterval(1)))","attachment":{"type":"queued_command","prompt":"Shorter please"}}"#
            try Data((early + [queue("remove", 3, "Shorter please"), late, line("assistant", "Short now", at: since.addingTimeInterval(4), end: true)]).joined(separator: "\n").utf8).write(to: file)
        }
        #expect(try await chats.reply("c1", since: since, patience: 5, every: 0.03, stop: { false }).contains("Short now"))
        try await writer.value
        #expect(try chats.show("c1", nil).contains("person: Shorter please"))
    }
    @Test func shortWordsAreSearchedOnTheirOwn() throws {
        try write("a", [title("Paper towels"), line("user", "Shopping")], age: 5)
        try write("b", [title("Homework"), line("user", "The AP packet is due")], age: 9)
        let chats = Chats(folder), found = try chats.find("my chat about AP")
        #expect(found.contains("Homework") && !found.contains("Paper towels"))
        #expect(try chats.find("the chat").contains("in every chat"))
        #expect(Chats.hide("the risk-assessment-framework and task-management-dashboard2") == "the risk-assessment-framework and task-management-dashboard2")
    }
    @Test func keysAreHiddenAndNothingIsReadWhenItIsOff() throws {
        #expect(Chats.hide("key sk-ant-api03-abcdefghijklmnop and ghp_abcdefghijklmnopqrstuvwx, password: hunter2 ok") == "key [hidden key] and [hidden key], password: [hidden] ok")
        #expect(Chats.hide("The password field is on the left") == "The password field is on the left")
        try write("a", [title("Essay"), line("user", "Hi")])
        let chats = Chats(folder)
        _ = try chats.find(nil)
        Chats.on = false
        for ask in [{ try chats.find("essay") }, { try chats.show("c1", nil) }, { try chats.part("c1-1", from: nil, to: nil) }] { #expect(throws: (any Error).self) { try ask() } }
    }
    @Test func theAIsWordsForItAreUnderstood() throws {
        let steps = try Steps.parse(["steps": [["action": "chats", "text": "essay"], ["action": "copy", "id": "c1-4", "text": "My", "until": "end."], ["action": "reply", "id": "c1"], ["action": "chats"]]])
        #expect(steps.map(\.action) == [.chats, .copy, .reply, .chats] && steps[1].until == "end." && steps.allSatisfy { !$0.action.acts })
        #expect(throws: (any Error).self) { try Steps.parse(["steps": [["action": "chat", "id": "../../etc"]]]) }
    }
}
