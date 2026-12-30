import Testing
@testable import Avela

struct MouseTests {
    @Test func stillAndHeld() {
        let mouse = Mouse()
        #expect(mouse.turn(at: 4, held: false) == .ready)
        #expect(mouse.turn(at: 4, held: true) == .wait)
        #expect(mouse.turn(at: 120, held: true) == .wait)
    }

    @Test func jitterAndSlowMovement() {
        var mouse = Mouse()
        mouse.move(2, 2, at: 1)
        mouse.move(-2, -2, at: 1.1)
        #expect(mouse.turn(at: 1.1, held: false) == .ready)
        for index in 1...3 { mouse.move(1, 0, at: 1.4 + Double(index) / 10) }
        #expect(mouse.turn(at: 2.29, held: false) == .wait)
        #expect(mouse.turn(at: 2.31, held: false) == .ready)
    }

    @Test func activityHasNoDeadline() {
        var mouse = Mouse()
        mouse.activity(at: 1, click: true)
        #expect(mouse.turn(at: 1.6, held: false) == .ready)
        mouse.activity(at: 8.6)
        #expect(mouse.turn(at: 8.99, held: false) == .wait)
        #expect(mouse.turn(at: 9, held: false) == .wait)
        #expect(mouse.turn(at: 9.3, held: false) == .ready)
    }

    @Test func spokenClickStillRespectsButtons() {
        var mouse = Mouse()
        mouse.move(10, 0, at: 1)
        #expect(mouse.turn(at: 1, held: false, pointer: false) == .ready)
        #expect(mouse.turn(at: 1, held: true, pointer: false) == .wait)
    }

    @Test func typingAndRepeats() {
        let takeover = Takeover()
        takeover.saw(key: 0, at: 1)
        takeover.saw(key: 0, again: true, at: 12)
        takeover.saw(key: 1, mark: Hands.mark, at: 13)
        let mouse = takeover.mouse
        #expect(mouse.acts == 2)
        #expect(mouse.turn(at: 13.49, held: false) == .wait)
        #expect(mouse.turn(at: 13.5, held: false) == .ready)
    }

    @Test func keysIgnoreOnlyMovement() {
        var mouse = Mouse()
        mouse.key(at: 1)
        mouse.activity(at: 1.2, click: true)
        #expect(mouse.turn(at: 2, held: false, pointer: false) == .wait)
        mouse.activity(at: 2.4)
        mouse.move(25, 0, at: 2.9)
        #expect(mouse.turn(at: 2.99, held: false, pointer: false) == .wait)
        #expect(mouse.turn(at: 3, held: false, pointer: false) == .ready)
        #expect(mouse.turn(at: 3, held: false) == .wait)
    }

    @Test func dragRemembersAnInterruption() {
        var mouse = Mouse()
        mouse.beginDrag()
        mouse.move(6, 0, at: 1)
        mouse.move(6, 0, at: 2)
        #expect(!mouse.interrupted)
        mouse.move(0, 1, at: 3)
        mouse.move(0, -1, at: 4)
        #expect(mouse.interrupted)
        mouse.beginDrag()
        #expect(!mouse.interrupted)
        mouse.activity(at: 5, click: true)
        #expect(mouse.interrupted)
    }

    @Test func approvalDoesNotMaskTheNextClick() {
        var mouse = Mouse()
        mouse.activity(at: 1, click: true)
        mouse.answer(at: 1.1)
        mouse.activity(at: 1.05)
        #expect(mouse.turn(at: 1.1, held: false) == .ready)
        mouse.activity(at: 1.11, click: true)
        #expect(mouse.clicks == 2)
        #expect(mouse.turn(at: 1.12, held: false) == .wait)
    }

    @Test func approvalOnlyClearsItsOwnInput() {
        let takeover = Takeover()
        takeover.saw(key: 0, at: 1)
        takeover.saw(key: 48, at: 1.1)
        #expect(takeover.answer(since: 0) == 0)
        #expect(takeover.mouse.turn(at: 2, held: false) == .wait)

        let tab = Takeover()
        tab.saw(key: 48, at: 1)
        #expect(tab.answer(since: 0) == 1)
        #expect(tab.mouse.turn(at: 1.1, held: false) == .ready)
    }

    @Test func ownClickAndWarp() {
        let takeover = Takeover()
        takeover.saw(key: nil, mark: Hands.mark, at: 1)
        var mouse = takeover.mouse
        mouse.move(0, 0, at: 2)
        #expect(mouse.changes == 0)
        #expect(mouse.clicks == 0)
    }
}
