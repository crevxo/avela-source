import Testing
@testable import Avela

struct MouseTests {
    @Test func stillAndHeld() {
        let mouse = Mouse()
        #expect(mouse.turn(at: 4, since: 4, held: false) == .ready)
        #expect(mouse.turn(at: 4, since: 4, held: true) == .wait)
        #expect(mouse.turn(at: 12, since: 4, held: true) == .expired)
    }

    @Test func jitterAndSlowMovement() {
        var mouse = Mouse()
        mouse.move(2, 2, at: 1)
        mouse.move(-2, -2, at: 1.1)
        #expect(mouse.turn(at: 1.1, since: 1, held: false) == .ready)
        for index in 1...3 { mouse.move(1, 0, at: 1.4 + Double(index) / 10) }
        #expect(mouse.turn(at: 2.29, since: 1, held: false) == .wait)
        #expect(mouse.turn(at: 2.31, since: 1, held: false) == .ready)
    }

    @Test func retriesShareOneDeadline() {
        var mouse = Mouse()
        mouse.activity(at: 1, click: true)
        #expect(mouse.turn(at: 1.6, since: 1, held: false) == .ready)
        mouse.activity(at: 8.6)
        #expect(mouse.turn(at: 8.99, since: 1, held: false) == .wait)
        #expect(mouse.turn(at: 9, since: 1, held: false) == .expired)
        #expect(mouse.turn(at: 9.3, since: 1, held: false) == .expired)
    }

    @Test func spokenClickStillRespectsButtons() {
        var mouse = Mouse()
        mouse.move(10, 0, at: 1)
        #expect(mouse.turn(at: 1, since: 1, held: false, quick: true) == .ready)
        #expect(mouse.turn(at: 1, since: 1, held: true, quick: true) == .wait)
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
        #expect(mouse.turn(at: 1.1, since: 1, held: false) == .ready)
        mouse.activity(at: 1.11, click: true)
        #expect(mouse.clicks == 2)
        #expect(mouse.turn(at: 1.12, since: 1, held: false) == .wait)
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
