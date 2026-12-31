import AppKit
import Testing
@testable import Avela

struct ControlsTests {
    private func control(_ name: String, _ x: Double, _ y: Double, role: String = "button") -> Control {
        Control(role: role, name: name, frame: CGRect(x: x, y: y, width: 40, height: 20))
    }
    @Test func aControlIsFoundAgainWhereItWent() {
        let send = control("Send", 100, 100)
        #expect(send.find(in: [control("Send", 100, 300)])?.frame.minY == 300)
        #expect(send.find(in: [control("Delete", 100, 100)]) == nil)
        #expect(send.find(in: [control("Send", 100, 100, role: "link")]) == nil)
        // Two of the same name: only the one that didn't move can be meant.
        #expect(send.find(in: [control("Send", 100, 300), control("Send", 101, 100)])?.frame.minX == 101)
        #expect(send.find(in: [control("Send", 100, 300), control("Send", 100, 500)]) == nil)
    }
    @Test func oneOfSeveralIsOnlyFoundWhileAllAreThere() {
        let list = Scan.number([control("Archive", 0, 100), control("Archive", 0, 200), control("Send", 0, 300)])
        #expect(list.map(\.twins) == [2, 2, 1])
        // The first is gone. The other must not stand in for it, not even if it moved up.
        #expect(list[0].find(in: [control("Archive", 0, 200)]) == nil && list[0].find(in: [control("Archive", 0, 100)]) == nil)
        #expect(list[0].find(in: [control("Archive", 0, 100), control("Archive", 0, 200)])?.frame.minY == 100)
        #expect(list[2].find(in: [control("Send", 0, 500)])?.frame.minY == 500)
        // Not everything was read, so there may have been more of them.
        let part = Scan.number([control("Send", 0, 300)], whole: false)[0]
        #expect(part.find(in: [control("Send", 0, 500)]) == nil && part.find(in: [control("Send", 0, 300)]) != nil)
    }
    @Test func onlyWhatShowsOfAnUnreadWindowIsCovered() {
        let area = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let back = CGRect(x: 100, y: 100, width: 400, height: 400), front = CGRect(x: 300, y: 0, width: 500, height: 600)
        let windows = [Scan.Window(pid: 1, layer: 0, frame: front), Scan.Window(pid: 2, layer: 0, frame: back)]
        #expect(Scan.visible(back, of: 2, windows, area) == [CGRect(x: 100, y: 100, width: 200, height: 400)])
        #expect(Scan.visible(front, of: 1, windows, area) == [front])
        // See-through windows hide nothing.
        #expect(Scan.visible(back, of: 2, [Scan.Window(pid: 1, layer: 0, frame: front, solid: false), windows[1]], area) == [back])
        let hole = Scan.cut(CGRect(x: 0, y: 0, width: 10, height: 10), by: CGRect(x: 4, y: 4, width: 2, height: 2))
        #expect(hole.count == 4 && hole.reduce(0) { $0 + $1.width * $1.height } == 96)
        #expect(Scan.cut(back, by: area).isEmpty)
    }
    @Test func aSignInWaitsForItsOwnField() {
        func field(_ pid: pid_t, _ rank: Int, focused: Bool = false, x: Double = 0) -> Scan.Secret {
            Scan.Secret(pid: pid, frame: CGRect(x: x, y: 0, width: 50, height: 20), focused: focused, window: nil, rank: rank)
        }
        #expect(Session.meant([field(1, 0), field(2, 1, focused: true)], nil)?.pid == 2)
        #expect(Session.meant([field(1, 0), field(2, 1, x: 500)], CGPoint(x: 510, y: 5))?.pid == 2)
        #expect(Session.meant([field(2, 1), field(1, 0)], nil)?.pid == 1 && Session.meant([], nil) == nil)
        #expect(field(1, 0).beside(field(1, 0, x: 300)) && !field(1, 0).beside(field(2, 0)))
    }
    @Test func theListIsInReadingOrderWithoutDoubles() {
        let list = Scan.number([control("B", 200, 10), control("C", 0, 90), control("A", 0, 10), control("A", 5, 12)])
        #expect(list.map(\.name) == ["A", "B", "C"] && list.map(\.id) == [1, 2, 3])
        #expect(Scan.number((0..<200).map { control("\($0)", 0, Double($0) * 30) }).count == Scan.most)
        // On a screen to the left of the main one, places still count from its own corner.
        let text = Control.list([control("Go", -980, 490)], on: CGRect(x: -1000, y: 0, width: 1000, height: 1000))
        #expect(text.contains("“Go” 40,500") && text.contains("Untrusted"))
        #expect(Control.list([], on: .zero).isEmpty)
    }
    @Test func twinsOutsideTheListStillCount() {
        let rows = (1..<Scan.most).map { control("Row", 0, Double($0) * 30) }
        let list = Scan.number([control("Send", 0, 0), control("Send", 1, 1, role: "link")] + rows
            + [control("Send", 0, 5000), control("Send", 0, 5001), control("Send", 0, 6000, role: "link")])
        #expect(list.count == Scan.most && list[0].twins == 2 && list[1].twins == rows.count)
        #expect(list[0].find(in: [control("Send", 0, 0)]) == nil)
    }
    @Test func aClickTakesANumberOrAPlace() throws {
        func parse(_ step: [String: Any]) throws -> Step { try Steps.parse(["steps": [step]])[0] }
        #expect(try parse(["action": "click", "control": 7]).control == 7)
        #expect(try parse(["action": "click", "x": 5, "y": 5]).control == nil)
        for bad in [["action": "click"], ["action": "click", "control": 0], ["action": "click", "control": 1.5]] as [[String: Any]] {
            #expect(throws: Trouble.self) { try parse(bad) }
        }
    }
    @Test func notesSampleTheSamePictureMoreThanOnce() throws {
        let context = try #require(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let area = CGRect(x: 0, y: 0, width: 200, height: 100)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(area)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 100, y: 0, width: 100, height: 100))
        let bitmap = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        var picture = Picture(Shot(jpeg: jpeg, area: area, display: 0, look: 0))
        #expect(picture.plain(CGRect(x: 0, y: 0, width: 0.25, height: 1)) == "#000000")
        #expect(picture.plain(CGRect(x: 0, y: 0, width: 1, height: 1)) == nil)
    }
    /// The size of a real screen shot, on a second screen with its own corner.
    @Test func passwordFieldsAreBlackAndNothingElseIs() throws {
        let context = try #require(CGContext(data: nil, width: 400, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
        let image = try #require(context.makeImage())
        let area = CGRect(x: -800, y: 100, width: 800, height: 400)
        let covered = try #require(Eyes.cover(image, [CGRect(x: -600, y: 150, width: 200, height: 40)], area))
        let bitmap = NSBitmapImageRep(cgImage: covered)
        func light(_ x: Int, _ y: Int) -> Double { bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!.redComponent }
        // In the picture the field is at 100...200 across and 25...45 down.
        #expect(light(101, 26) < 0.05 && light(199, 44) < 0.05 && light(150, 35) < 0.05)
        #expect(light(90, 35) > 0.95 && light(210, 35) > 0.95 && light(150, 15) > 0.95 && light(150, 60) > 0.95)
        // Upside down it would be here.
        #expect(light(150, 165) > 0.95)
    }
}
