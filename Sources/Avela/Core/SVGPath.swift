import SwiftUI

/// Reads SVG path data. The AI sketches with it, and the logo is stored as it.
enum SVGPath {
    static func parse(_ data: String) -> Path? {
        guard data.count <= 4000 else { return nil }
        var tokens = Tokens(data)
        var path = Path()
        var at = CGPoint.zero, start = CGPoint.zero
        var lastCubic: CGPoint?, lastQuad: CGPoint?
        var command: Character?
        while !tokens.done {
            if let next = tokens.letter() {
                command = next
            } else if command == nil {
                return nil
            }
            guard let c = command else { return nil }
            let relative = c.isLowercase
            func point() -> CGPoint? {
                guard let x = tokens.number(), let y = tokens.number() else { return nil }
                return relative ? CGPoint(x: at.x + x, y: at.y + y) : CGPoint(x: x, y: y)
            }
            var cubic: CGPoint?, quad: CGPoint?
            switch c.uppercased() {
            case "M":
                guard let p = point() else { return nil }
                path.move(to: p)
                at = p
                start = p
                command = relative ? "l" : "L"
            case "L":
                guard let p = point(), !path.isEmpty else { return nil }
                path.addLine(to: p)
                at = p
            case "H":
                guard let x = tokens.number(), !path.isEmpty else { return nil }
                at.x = relative ? at.x + x : x
                path.addLine(to: at)
            case "V":
                guard let y = tokens.number(), !path.isEmpty else { return nil }
                at.y = relative ? at.y + y : y
                path.addLine(to: at)
            case "C":
                guard let a = point(), let b = point(), let p = point(), !path.isEmpty else { return nil }
                path.addCurve(to: p, control1: a, control2: b)
                cubic = b
                at = p
            case "S":
                guard let b = point(), let p = point(), !path.isEmpty else { return nil }
                let a = lastCubic.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at
                path.addCurve(to: p, control1: a, control2: b)
                cubic = b
                at = p
            case "Q":
                guard let a = point(), let p = point(), !path.isEmpty else { return nil }
                path.addQuadCurve(to: p, control: a)
                quad = a
                at = p
            case "T":
                guard let p = point(), !path.isEmpty else { return nil }
                let a = lastQuad.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at
                path.addQuadCurve(to: p, control: a)
                quad = a
                at = p
            case "A":
                guard let rx = tokens.number(), let ry = tokens.number(), let turn = tokens.number(),
                      let large = tokens.flag(), let sweep = tokens.flag(), let p = point(), !path.isEmpty
                else { return nil }
                arc(&path, from: at, to: p, rx: abs(rx), ry: abs(ry), turn: turn * .pi / 180, large: large, sweep: sweep)
                at = p
            case "Z":
                path.closeSubpath()
                at = start
                command = nil
                if !tokens.done, !tokens.atLetter { return nil }
            default:
                return nil
            }
            lastCubic = cubic
            lastQuad = quad
        }
        return path.isEmpty ? nil : path
    }

    /// The SVG specification's conversion from end points to a center.
    private static func arc(
        _ path: inout Path, from a: CGPoint, to b: CGPoint, rx: Double, ry: Double,
        turn: Double, large: Bool, sweep: Bool
    ) {
        guard rx > 1e-6, ry > 1e-6, a != b else { return path.addLine(to: b) }
        var rx = rx, ry = ry
        let (s, c) = (sin(turn), cos(turn))
        let dx = (a.x - b.x) / 2, dy = (a.y - b.y) / 2
        let x = c * dx + s * dy, y = -s * dx + c * dy
        let fit = x * x / (rx * rx) + y * y / (ry * ry)
        if fit > 1 { rx *= fit.squareRoot(); ry *= fit.squareRoot() }
        let over = rx * rx * ry * ry - rx * rx * y * y - ry * ry * x * x
        let under = rx * rx * y * y + ry * ry * x * x
        let k = (large == sweep ? -1.0 : 1.0) * max(0, over / under).squareRoot()
        let cx = k * rx * y / ry, cy = -k * ry * x / rx
        let center = CGPoint(x: c * cx - s * cy + (a.x + b.x) / 2, y: s * cx + c * cy + (a.y + b.y) / 2)
        let from = atan2((y - cy) / ry, (x - cx) / rx)
        var span = atan2((-y - cy) / ry, (-x - cx) / rx) - from
        if sweep, span < 0 { span += 2 * .pi }
        if !sweep, span > 0 { span -= 2 * .pi }
        guard span.isFinite, center.x.isFinite, center.y.isFinite else { return path.addLine(to: b) }
        let parts = max(1, Int(ceil(abs(span) / (.pi / 2))))
        let step = span / Double(parts)
        let t = 4 / 3 * tan(step / 4)
        func at(_ u: Double, _ v: Double) -> CGPoint {
            CGPoint(x: center.x + rx * u * c - ry * v * s, y: center.y + rx * u * s + ry * v * c)
        }
        for i in 0..<parts {
            let p = from + Double(i) * step, q = p + step
            path.addCurve(
                to: at(cos(q), sin(q)),
                control1: at(cos(p) - t * sin(p), sin(p) + t * cos(p)),
                control2: at(cos(q) + t * sin(q), sin(q) - t * cos(q))
            )
        }
    }

    private struct Tokens {
        private let text: [Character]
        private var i = 0
        init(_ s: String) { text = Array(s); skip() }
        var done: Bool { i >= text.count }
        var atLetter: Bool { !done && text[i].isLetter }
        private mutating func skip() {
            while i < text.count, text[i].isWhitespace || text[i] == "," { i += 1 }
        }
        mutating func letter() -> Character? {
            guard atLetter, "MLHVCSQTAZ".contains(text[i].uppercased()) else { return nil }
            defer { i += 1; skip() }
            return text[i]
        }
        mutating func flag() -> Bool? {
            guard !done, text[i] == "0" || text[i] == "1" else { return nil }
            defer { i += 1; skip() }
            return text[i] == "1"
        }
        mutating func number() -> Double? {
            var s = "", dot = false, exponent = false
            while i < text.count {
                let ch = text[i]
                if ch.isASCII, ch.isNumber {
                    s.append(ch)
                } else if ch == "-" || ch == "+", s.isEmpty || s.last == "e" {
                    s.append(ch)
                } else if ch == ".", !dot, !exponent {
                    dot = true
                    s.append(ch)
                } else if ch == "e" || ch == "E", !exponent, !s.isEmpty {
                    exponent = true
                    s.append("e")
                } else {
                    break
                }
                i += 1
            }
            skip()
            guard let value = Double(s), abs(value) <= 1e6 else { return nil }
            return value
        }
    }
}
