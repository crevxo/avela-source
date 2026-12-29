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
    @Test func everythingOfItsOwnIsOnTop() {
        _ = NSApplication.shared
        let highest = [CGWindowLevelKey.mainMenuWindow, .statusWindow, .popUpMenuWindow, .screenSaverWindow, .overlayWindow].map { Int(CGWindowLevelForKey($0)) }.max()!
        let own: [NSWindow.Level] = [.notes, .bar, .question, .flight, .pointer]
        #expect(own.allSatisfy { $0.rawValue > highest } && own == own.sorted { $0.rawValue < $1.rawValue })
        #expect(FloatingPanel(size: CGSize(width: 10, height: 10)).level == .bar && Card(.init(kind: .sketch(.zero, []), at: .zero)).panel.level == .notes)
    }
    /// The real bar in a window that isn't in use, with the mouse on it.
    @Test func theBarHasAnXWhileTheMouseIsThere() throws {
        _ = NSApplication.shared
        let agent = Agent(), window = FloatingPanel(size: CGSize(width: 460, height: 300)), view = NSHostingView(rootView: Bar(agent: agent))
        var closed = 0
        agent.close = { closed += 1 }
        view.sizingOptions = []
        window.contentView = view
        window.setFrameOrigin(CGPoint(x: -4000, y: -4000))
        window.orderFrontRegardless()
        defer { window.close() }
        RunLoop.main.run(until: .now + 0.2)
        func find(_ view: NSView) -> NearbyView? { view as? NearbyView ?? view.subviews.lazy.compactMap(find).first }
        let near = try #require(find(view))
        // On the corner: the bar is 240 wide, in the middle.
        let corner = CGPoint(x: 230 - 120 + 5, y: 300 - Bar.top - 5)
        func click() {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: kind, location: corner, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
            RunLoop.main.run(until: .now + 0.1)
        }
        click()
        #expect(closed == 0)
        near.changed(true)
        RunLoop.main.run(until: .now + 0.4)
        click()
        #expect(closed == 1)
    }
}
