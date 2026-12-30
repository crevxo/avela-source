import Foundation
import CoreGraphics
import Testing
@testable import Avela

struct DirectTests {
    private let window = Hands.Window(owner: 10, id: 7, frame: CGRect(x: -500, y: 60, width: 400, height: 300))

    @Test func windowCoordinates() {
        let point = CGPoint(x: -450, y: 90)
        #expect(Direct.local(point, in: window.frame) == CGPoint(x: 50, y: 30))
        #expect(Direct.local(point, in: window.frame, flipped: true) == CGPoint(x: 50, y: 270))
    }

    @Test func dragStaysInOneWindow() {
        let other = Hands.Window(owner: window.owner, id: 8, frame: window.frame)
        #expect(Direct.canDrag(window, to: window, app: "editor", effect: .none))
        #expect(!Direct.canDrag(window, to: other, app: "editor", effect: .none))
        #expect(!Direct.canDrag(window, to: nil, app: "editor", effect: .none))
        #expect(!Direct.canDrag(window, to: window, app: "com.apple.finder", effect: .none))
        #expect(!Direct.canDrag(window, to: window, app: "editor", effect: .move))
        var desktop = window
        desktop.desktop = true
        #expect(!Direct.canDrag(desktop, to: desktop, app: "desktop", effect: .none))
    }

    @Test func onlyAnUnchangedRepeat() {
        func route(_ x: CGFloat, _ action: Step.Action = .click, end: CGPoint? = nil, distance: Int = 0) -> Direct {
            Direct(window: window, action: action, point: CGPoint(x: x, y: 100), end: end,
                   distance: distance, app: "editor", menu: false)
        }
        let last = Direct.Attempt(turn: 1, route: route(-200), effect: .none, look: 4)
        #expect(last.failed(on: route(-197), turn: 1, seen: 4))
        #expect(!last.failed(on: route(-190), turn: 1, seen: 4))
        #expect(!last.failed(on: route(-200, .rightClick), turn: 1, seen: 4))
        #expect(!last.failed(on: route(-200), turn: 1, seen: 5))
        #expect(!last.failed(on: route(-200), turn: 2, seen: 4))
        #expect(!last.failed(on: route(-200), turn: 1, seen: nil))
        #expect(!route(-200, .scroll, distance: 120).repeats(route(-200, .scroll, distance: -120)))
        #expect(!route(-200, .drag, end: .zero).repeats(route(-200, .drag, end: CGPoint(x: 40, y: 0))))
    }
}

struct BackgroundTests {
    private func field(_ text: String, _ selection: NSRange? = nil) -> Hands.Reading {
        .init(value: text, length: text.utf16.count, selection: selection)
    }

    @Test func checkBeforeConfirming() {
        let before = field("one", NSRange(location: 0, length: 3))
        #expect(before.delivery("two", after: field("two")) == .arrived)
        #expect(before.delivery("two", after: before) == .missing)
        #expect(before.delivery("one", after: before) == .unknown)
        #expect(before.delivery("two", after: field("tw")) == .unknown)
        #expect(before.delivery("two", after: nil) == .unknown)
        #expect(before.delivery("two", after: field("one")) == .unknown)
    }

    @Test func lengthsAlone() {
        let empty = Hands.Reading(value: nil, length: 0, selection: nil)
        let two = Hands.Reading(value: nil, length: 2, selection: nil)
        #expect(empty.delivery("𝄞", after: two) == .arrived)
        #expect(empty.delivery("abc", after: empty) == .missing)
        #expect(empty.delivery("abc", after: two) == .unknown)
        #expect(two.delivery("ab", after: two) == .unknown)
        #expect(two.delivery("ab", after: field("cd")) == .unknown)
    }

    @Test func settingsTightenEvenly() {
        #expect(SettingsRows.gap(height: 400, count: 12, limit: 700) == 12)
        #expect(SettingsRows.gap(height: 610, count: 19, limit: 700) == 5)
    }
}
