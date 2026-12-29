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
    @Test func theListIsInReadingOrderWithoutDoubles() {
        let list = Scan.number([control("B", 200, 10), control("C", 0, 90), control("A", 0, 10), control("A", 5, 12)])
        #expect(list.map(\.name) == ["A", "B", "C"] && list.map(\.id) == [1, 2, 3])
        #expect(Scan.number((0..<200).map { control("\($0)", 0, Double($0) * 30) }).count == Scan.most)
        // On a screen to the left of the main one, places still count from its own corner.
        let text = Control.list([control("Go", -980, 490)], on: CGRect(x: -1000, y: 0, width: 1000, height: 1000))
        #expect(text.contains("“Go” 40,500") && text.contains("Untrusted"))
        #expect(Control.list([], on: .zero).isEmpty)
    }
    @Test func aClickTakesANumberOrAPlace() throws {
        func parse(_ step: [String: Any]) throws -> Step { try Steps.parse(["steps": [step]])[0] }
        #expect(try parse(["action": "click", "control": 7]).control == 7)
        #expect(try parse(["action": "click", "x": 5, "y": 5]).control == nil)
        for bad in [["action": "click"], ["action": "click", "control": 0], ["action": "click", "control": 1.5]] as [[String: Any]] {
            #expect(throws: Trouble.self) { try parse(bad) }
        }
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
