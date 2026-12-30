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
