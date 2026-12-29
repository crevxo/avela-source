import SwiftUI

/// Shows text up to a point, led by a caret, as if somebody types it. The rest
/// already takes its room, so nothing moves while the words arrive.
struct Writing: TextRenderer, Animatable {
    var count: Double
    var dot: Color
    var showsDot: Bool
    /// How wide the caret is.
    var tip: CGFloat = 2.5
    /// Which glyphs are ticks.
    var ticks: Set<Int> = []

    var animatableData: Double {
        get { count }
        set { count = newValue }
    }
    /// Room for the caret after a single line. Text on several lines would spread into it
    /// and break somewhere else than where it was measured.
    var room: CGFloat = 30
    var displayPadding: EdgeInsets { EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: room) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var i = 0.0
        var end: CGRect?
        for line in layout {
            for run in line {
                for glyph in run {
                    if i < count {
                        var ink = context
                        ink.opacity = min(1, count - i)
                        // Ticks are green, whatever the color of the words.
                        if ticks.contains(Int(i)) { ink.addFilter(.colorMultiply(Color(red: 0.28, green: 0.79, blue: 0.58))) }
                        ink.draw(glyph)
                        end = glyph.typographicBounds.rect
                    }
                    i += 1
                }
            }
        }
        guard showsDot, let at = end ?? layout.first?.typographicBounds.rect else { return }
        // A caret, as in every text field, right after the last letter.
        let x = end == nil ? at.minX : at.maxX + 2, height = at.height * 0.92
        context.fill(Path(roundedRect: CGRect(x: x, y: at.midY - height / 2, width: tip, height: height), cornerRadius: tip / 2), with: .color(dot))
    }
}

/// The capsule behind an answer. While the pen moves it only reaches as far as that.
private struct Backing: Shape {
    /// Where the pen is, in points from the left.
    var reach: CGFloat
    let radius: CGFloat
    var animatableData: CGFloat { get { reach } set { reach = newValue } }
    func path(in rect: CGRect) -> Path {
        let width = max(min(rect.height, radius * 2), min(rect.width, reach))
        return Path(roundedRect: CGRect(x: rect.minX, y: rect.minY, width: width, height: rect.height), cornerRadius: min(radius, rect.height / 2), style: .continuous)
    }
}

struct WrittenText: View {
    struct Back {
        let color: Color
        let radius: CGFloat, side: CGFloat
        let grows: Bool
    }
    let text: String
    let color: Color
    /// Another color is written again from the start.
    var style = ""
    /// Characters a second.
    var pace = 52.0
    var tip: CGFloat = 2.5
    var single = true
    var back: Back?
    var done: (Bool) -> Void = { _ in }
    @State private var count = 0.0
    @State private var writing = false
    @State private var turn = 0
    @State private var width: CGFloat = 0
    /// Where the pen started and when, so words that arrive later join in.
    @State private var began = (count: 0.0, at: Date.distantPast)

    var body: some View {
        let part = text.isEmpty ? 1 : count / Double(text.count)
        Text(text)
            .foregroundStyle(color)
            .textRenderer(Writing(count: count, dot: color, showsDot: writing, tip: tip, ticks: ticks, room: single ? 30 : 0))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .padding(.horizontal, back?.side ?? 0)
            .padding(.vertical, (back?.side ?? 0) * 0.62)
            .background {
                if let back {
                    // Room for the caret while it writes.
                    let reach = back.grows && writing ? 2 * back.side + width * part + tip + 2 : 1e4
                    Backing(reach: reach, radius: back.radius).fill(back.color)
                        .padding(.trailing, back.grows && writing ? -tip - 2 : 0)
                }
            }
            .onAppear { write(from: 0) }
            .onChange(of: text) { old, new in
                // A new score or a tick only writes from where it differs.
                let reached = began.count + Date().timeIntervalSince(began.at) * pace
                write(from: min(old.commonPrefix(with: new).count, Int(min(reached, 1e6))))
            }
            .onChange(of: style) { write(from: 0) }
            .accessibilityLabel(text)
    }
    private var ticks: Set<Int> {
        Set(text.filter { !$0.isNewline }.enumerated().filter { "✓✔".contains($0.element) }.map(\.offset))
    }
    private func write(from start: Int) {
        turn += 1
        let mine = turn, total = Double(text.count)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            count = total
            return done(true)
        }
        // A long text would take forever at the speed of a hand.
        let left = max(0, total - Double(start)), time = min(left / pace, 2.5)
        count = Double(start)
        began = (Double(start), .now)
        writing = true
        done(false)
        withAnimation(.linear(duration: time)) {
            count = total
        } completion: {
            guard mine == turn else { return }
            withAnimation(.easeOut(duration: 0.12)) { writing = false }
            done(true)
        }
    }
}
