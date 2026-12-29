import AppKit
import SwiftUI
import Testing
@testable import Avela

@MainActor
struct BoardTests {
    /// The box is as large as its words, however they arrived.
    @Test func anAnswerAlwaysFitsItsBox() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first), board = Board(), at = CGPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.maxY - 110)
        let long = "I still can't bring Helium into view. It says it's in front, but I only see Claude here, so its window may be on another display that I can't drag from. Drag it over to this screen and I'll open the school profile."
        func show(_ text: String, wide: Bool) { board.show(.init(kind: .note(text: text, background: nil, color: nil, size: nil), at: at, centered: true, wide: wide), id: "answer", on: screen) }
        func lines() -> Int {
            // 19 points with their spacing, the padding of the box and the room around it.
            Int((((board.cards["answer"]!.panel.frame.height - 2 * Board.margin - 2 * 19 * 0.75 * 0.62) / 25).rounded()))
        }
        show("Opening it now", wide: false)
        #expect(lines() == 1)
        // As it comes in, over the short one that was there.
        var before = 0
        for n in stride(from: 48, to: long.count, by: 9) {
            show(String(long.prefix(n)), wide: true)
            #expect(lines() >= before, "\(n) letters")
            before = lines()
        }
        show(long, wide: true)
        let text = NSAttributedString(string: long, attributes: [.font: NSFont.systemFont(ofSize: 19)]).boundingRect(with: CGSize(width: 400 - 2 * 19 * 0.75, height: 9999), options: [.usesLineFragmentOrigin])
        let needed = Int((text.height / 23).rounded())
        #expect(lines() >= needed && lines() <= needed + 1, "\(lines()) lines of room for \(needed)")
        // The room on the right is still empty where the longest line ends.
        RunLoop.main.run(until: .now + 3.2)
        let view = try #require(board.cards["answer"]?.panel.contentView), picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        let scale = CGFloat(picture.pixelsWide) / view.bounds.width, right = Board.margin + 400
        var ink = 0.0
        for y in stride(from: 0, to: picture.pixelsHigh, by: 2) {
            for x in Int((right - 10) * scale)..<Int((right - 2) * scale) { ink = max(ink, Double(picture.colorAt(x: x, y: y)?.redComponent ?? 0) * Double(picture.colorAt(x: x, y: y)?.alphaComponent ?? 0)) }
        }
        #expect(ink < 0.3)
        show(long, wide: false)
        #expect(lines() >= needed)
        show("One\nTwo\nThree", wide: false)
        #expect(lines() == 3)
        board.close()
    }
}
