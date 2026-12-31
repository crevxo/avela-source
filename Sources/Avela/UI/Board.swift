import SwiftUI

/// Something the AI put on the screen.
struct Drawing: Equatable {
    struct Stroke: Equatable {
        var d: String
        var color: String?
        var fill: String?
        var width: Double?
    }
    enum Kind: Equatable {
        case note(text: String, background: String?, color: String?, size: Double?)
        case sketch(CGSize, [Stroke])
        /// A file, as large as it is shown.
        case picture(URL, CGSize)
        /// From and to, inside its own frame.
        case arrow(CGSize, CGPoint, CGPoint, color: String?)
    }
    var kind: Kind
    /// Top left in screen points, or the top middle for an answer.
    var at: CGPoint
    var centered = false
    /// As wide as an answer gets, from the first word on.
    var wide = false
}

@MainActor @Observable
final class Card {
    var drawing: Drawing
    var over = false
    /// The mouse is on the round button.
    var near = false
    var pressed = false
    var leaving = false
    @ObservationIgnored let panel = FloatingPanel(size: CGSize(width: 40, height: 40))
    /// The close button, in screen points.
    @ObservationIgnored var knob = CGPoint.zero
    @ObservationIgnored var close: () -> Void = {}
    init(_ drawing: Drawing) {
        self.drawing = drawing
        panel.level = .notes
    }
    /// How long it takes to fade.
    nonisolated static let fade = 0.2
}

/// Notes, sketches and arrows. Clicks go through them to the app below, except
/// on the round button that shows up when you point at one.
@MainActor
final class Board {
    static let margin: CGFloat = 34
    private static let most = 24
    private(set) var cards: [String: Card] = [:]
    private var order: [String] = []
    private var count = 0
    private var monitors: [Any?] = []
    private var watch: Task<Void, Never>?
    /// Colors somebody asked for on an answer also go for the answers that follow.
    private var style: (background: String?, color: String?)

    private func monitorMouse() {
        let see: (NSEvent) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.point(NSEvent.mouseLocation) }
        }
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: see),
            NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { see($0); return $0 },
        ]
    }

    @discardableResult
    func show(_ drawing: Drawing, id: String? = nil, on screen: NSScreen) -> String {
        count += 1
        let id = id ?? "auto-\(count)"
        var drawing = drawing
        if drawing.centered, case .note(let text, let paper, let ink, let size) = drawing.kind {
            drawing.kind = .note(text: text, background: paper ?? style.background, color: ink ?? style.color, size: size)
        }
        let card: Card
        if let old = cards[id] {
            card = old
            card.drawing = drawing
        } else {
            if order.count >= Self.most { close(order[0]) }
            card = Card(drawing)
            if case .note = drawing.kind { Sounds.shared.play(.note) }
            if cards.isEmpty { monitorMouse() }
            cards[id] = card
            order.append(id)
            let view = CardHost(rootView: CardView(card: card))
            view.card = card
            card.close = { [weak self] in self?.close(id) }
            view.sizingOptions = []
            card.panel.contentView = view
            card.panel.ignoresMouseEvents = true
        }
        place(card, on: screen)
        card.panel.orderFrontRegardless()
        return id
    }
    /// What is on the screen, for the AI. Its pictures leave it out.
    var ledger: String {
        let lines = order.compactMap { id -> String? in
            switch cards[id]?.drawing.kind {
            case .note(let text, _, _, _): "note \(id): \(text.replacing("\n", with: " / ").prefix(300))"
            case .sketch: "sketch \(id)"
            case .arrow: "arrow \(id)"
            case .picture(let file, _): "\(id): a picture, \(file.lastPathComponent)"
            case nil: nil
            }
        }
        return lines.isEmpty ? "" : "\n\n(Yours on the screen now, not said by the user)\n" + lines.joined(separator: "\n")
    }
    /// “Make that red” changes the answer that is there. It stays in its place.
    func restyle(_ id: String, text: String, background: String?, color: String?, size: Double?, on screen: NSScreen) {
        guard var drawing = cards[id]?.drawing, case .note(_, let oldPaper, let oldInk, let oldSize) = drawing.kind else { return }
        style = (background ?? style.background, color ?? style.color)
        drawing.kind = .note(text: text, background: background ?? oldPaper, color: color ?? oldInk, size: size ?? oldSize)
        drawing.wide = false
        show(drawing, id: id, on: screen)
    }
    func close(_ id: String? = nil) {
        for name in id.map({ [$0] }) ?? order {
            guard let card = cards.removeValue(forKey: name) else { continue }
            order.removeAll { $0 == name }
            card.leaving = true
            // Nothing to click any more while it fades.
            card.panel.ignoresMouseEvents = true
            Task {
                try? await Task.sleep(for: .seconds(Card.fade + 0.05))
                card.panel.close()
            }
        }
        if cards.isEmpty {
            for case let monitor? in monitors { NSEvent.removeMonitor(monitor) }
            monitors = []
        }
    }

    private func place(_ card: Card, on screen: NSScreen) {
        let area = screen.visibleFrame
        let fit = NSHostingController(rootView: CardView(card: card)).sizeThatFits(in: CGSize(width: area.width, height: area.height))
        let size = CGSize(width: ceil(fit.width), height: ceil(fit.height))
        let m = Self.margin
        var x = card.drawing.centered ? card.drawing.at.x - size.width / 2 : card.drawing.at.x - m
        var top = card.drawing.at.y + m
        if case .note = card.drawing.kind {
            x = max(area.minX - m, min(x, area.maxX - size.width + m))
            top = min(area.maxY + m, max(top, area.minY + size.height - m))
            if !card.drawing.centered {
                // Below a note that is already there, if there's room.
                let others = cards.values.filter { other in
                    if case .note = other.drawing.kind { other !== card } else { false }
                }
                for _ in others {
                    let here = CGRect(x: x + m, y: top - size.height + m, width: size.width - 2 * m, height: size.height - 2 * m)
                    guard let hit = others.first(where: { $0.panel.frame.insetBy(dx: m, dy: m).intersects(here) }) else { break }
                    let next = hit.panel.frame.minY + 2 * m - 8
                    if next - size.height < area.minY - m { break }
                    top = next
                }
            }
        }
        card.panel.setFrame(CGRect(x: x, y: top - size.height, width: size.width, height: size.height), display: true)
        if case .arrow(_, let from, _, _) = card.drawing.kind {
            card.knob = CGPoint(x: x + m + from.x, y: top - m - from.y)
        } else {
            card.knob = CGPoint(x: x + m, y: top - m)
        }
    }
    /// Clicks pass through, so the views never hear the mouse. Look instead.
    func point(_ mouse: CGPoint) {
        for card in cards.values {
            let far = hypot(mouse.x - card.knob.x, mouse.y - card.knob.y)
            let over = if case .arrow = card.drawing.kind { far < 26 } else {
                far < 14 || card.panel.frame.insetBy(dx: Self.margin, dy: Self.margin).contains(mouse)
            }
            if card.over != over { card.over = over }
            if card.near != (over && far < 13) { card.near = over && far < 13 }
            // A picture opens with a click.
            let opens = if case .picture = card.drawing.kind { true } else { false }
            let through = !(over && (opens || far < 13))
            if card.panel.ignoresMouseEvents != through { card.panel.ignoresMouseEvents = through }
        }
        // Over a window of ours no monitor is sure to hear the mouse leave.
        guard watch == nil, cards.values.contains(where: { !$0.panel.ignoresMouseEvents }) else { return }
        watch = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(50))
            self?.watch = nil
            self?.point(NSEvent.mouseLocation)
        }
    }
}

/// Takes the click on the round button itself, anywhere on it. SwiftUI only counts what is
/// drawn, and of glass that is no more than the X.
private final class CardHost: NSHostingView<CardView> {
    weak var card: Card?

    private func isOnKnob(_ place: CGPoint, within reach: CGFloat) -> Bool {
        guard let card, let window, !card.leaving else { return false }
        let at = window.convertPoint(toScreen: place)
        return hypot(at.x - card.knob.x, at.y - card.knob.y) < reach
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let place = superview?.convert(point, to: nil) ?? point
        return isOnKnob(place, within: 14) ? self : super.hitTest(point)
    }
    override func mouseDown(with event: NSEvent) {
        guard isOnKnob(event.locationInWindow, within: 14) else { return super.mouseDown(with: event) }
        card?.pressed = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let card, card.pressed else { return super.mouseUp(with: event) }
        card.pressed = false
        // Let go somewhere else, it was a change of mind.
        if isOnKnob(event.locationInWindow, within: 20) { card.close() }
    }
}

private struct CardView: View {
    let card: Card

    var body: some View {
        content
            .overlay(alignment: .topLeading) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .lightsUp()
                    .frame(width: 20, height: 20)
                    .glassEffect(.regular.tint(.black.opacity(0.5)), in: .circle)
                    .environment(\.colorScheme, .dark)
                    .environment(\.isLit, card.near || card.pressed)
                    .scaleEffect(card.pressed ? 1.08 : 1)
                    .animation(.easeOut(duration: 0.15), value: card.near)
                    .animation(.easeOut(duration: 0.08), value: card.pressed)
                    .allowsHitTesting(false)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel("Close")
                    // For VoiceOver. The mouse goes through the host.
                    .accessibilityAction { card.close() }
                    .position(knob)
                    .opacity(card.over ? 1 : 0)
                    .animation(.easeOut(duration: 0.12), value: card.over)
            }
            .padding(Board.margin)
            .opacity(card.leaving ? 0 : 1)
            .animation(.easeOut(duration: Card.fade), value: card.leaving)
    }
    private var knob: CGPoint {
        if case .arrow(_, let from, _, _) = card.drawing.kind { from } else { .zero }
    }
    @ViewBuilder private var content: some View {
        switch card.drawing.kind {
        case .note(let text, let background, let color, let size):
            NoteView(text: text, background: background, color: color, size: size, answer: card.drawing.centered, wide: card.drawing.wide)
        case .sketch(let size, let strokes):
            SketchView(size: size, strokes: strokes)
        case .picture(let file, let size):
            PictureView(file: file, size: size)
        case .arrow(let size, let from, let to, let color):
            ArrowView(from: from, to: to, color: Color(hex: color) ?? Mark.hue)
                .frame(width: size.width, height: size.height)
        }
    }
}

/// Words on the screen. An answer is a black capsule that grows out of a dot as it
/// is written. A note on a plain spot has no box at all.
private struct NoteView: View {
    let text: String
    let background: String?, color: String?
    let size: Double?
    let answer: Bool
    let wide: Bool
    @State private var written = false
    @State private var sizing = false
    @State private var lingers = false

    var body: some View {
        // “clear#rrggbb” is what lies below, for the color of the ink.
        let bare = background?.hasPrefix("clear") == true
        let paper = bare ? String(background!.dropFirst(5)) : background ?? "#050507"
        let points = max(11, min(size ?? 19, 72))
        let back = Color(hex: paper) ?? .black
        let ink = Color(hex: Ink.on(paper, wanted: color)) ?? .white
        // Only one line can grow with the pen. More need their room at once.
        // The pen has one size, however large the words are.
        let tip = min(17, points * 0.88)
        let grows = answer && !wide && !text.contains("\n") && Bar.width(text, points) < 400
        let most = wide ? 400 : max(400, points * 14)
        let long = wide || text.split(separator: "\n").contains { Bar.width(String($0), points) > most - points * 1.5 }
        WrittenText(
            text: text, color: ink, style: color ?? "", pace: answer ? 52 : 100, tip: tip, single: !long && !text.contains("\n"),
            back: bare ? nil : .init(color: back, radius: points * 1.1, side: points * 0.75, grows: grows)
        ) { done in
            written = done
            guard done, answer else { return }
            lingers = true
            Task {
                try? await Task.sleep(for: .seconds(1.45))
                lingers = false
            }
        }
        .font(.system(size: points))
        .lineSpacing(points * 0.16)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        // Without a width of its own, a long one would be measured as a single line.
        .frame(width: long ? most : nil, alignment: .leading)
        .fixedSize()
        // The pen steps out when the words are done, waits, and goes.
        .overlay(alignment: .trailing) {
            Circle().fill(back)
                .frame(width: tip, height: tip)
                .scaleEffect(lingers ? 1 : 0.2)
                .opacity(lingers && !bare ? 1 : 0)
                .offset(x: lingers ? tip + 9 : 0)
        }
        // A larger size is picked up and pulled, not written again.
        .overlay {
            Rectangle().strokeBorder(style: .init(lineWidth: 1, dash: [4, 3])).foregroundStyle(.white)
                .background(Rectangle().strokeBorder(.black.opacity(0.6), lineWidth: 1))
                .padding(-10)
                .opacity(sizing ? 1 : 0)
        }
        .animation(.easeOut(duration: 0.2), value: lingers)
        .animation(.easeOut(duration: 0.1), value: points)
        .animation(.easeOut(duration: 0.1), value: sizing)
        .onChange(of: size) {
            sizing = true
            Task {
                try? await Task.sleep(for: .seconds(0.9))
                sizing = false
            }
        }
    }
}

/// A picture that came with a chat. A click opens it in the app for it.
private struct PictureView: View {
    let file: URL
    let size: CGSize
    @State private var image: CGImage?
    @State private var there = false

    var body: some View {
        ZStack {
            Color(white: 0.1)
            if let image { Image(decorative: image, scale: 1).resizable().interpolation(.high) }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
        .scaleEffect(there ? 1 : 0.92)
        .opacity(there ? 1 : 0)
        .onTapGesture { NSWorkspace.shared.open(file) }
        .help("Open")
        .accessibilityLabel("Picture, " + file.lastPathComponent)
        .accessibilityAddTraits(.isButton)
        .task(id: file) {
            let file = file
            image = await Task.detached { Picture.thumbnail(file) }.value
            withAnimation(.easeOut(duration: 0.18)) { there = true }
        }
    }
}

/// One line after the other, the way a hand would.
private struct SketchView: View {
    let size: CGSize
    let strokes: [Drawing.Stroke]
    @State private var drawn = 0.0
    @State private var turn = 0

    var body: some View {
        let side = min(size.width, size.height)
        ZStack {
            ForEach(strokes.indices, id: \.self) { i in
                let stroke = strokes[i]
                if let path = SVGPath.parse(stroke.d)?.applying(.init(scaleX: side / 100, y: side / 100)) {
                    let part = max(0, min(1, drawn - Double(i)))
                    if let fill = Color(hex: stroke.fill) { path.fill(fill).opacity(part) }
                    if stroke.fill == nil || stroke.color != nil {
                        path.trimmedPath(from: 0, to: part).stroke(
                            Color(hex: stroke.color) ?? Mark.hue,
                            style: .init(lineWidth: (stroke.width ?? 1.5) * side / 100, lineCap: .round, lineJoin: .round)
                        )
                    }
                }
            }
        }
        .frame(width: side, height: side)
        .modifier(Counting(value: drawn))
        .onAppear {
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return drawn = Double(strokes.count) }
            trace(from: 0)
        }
        .onChange(of: strokes) { old, new in
            // Only what is new or different is drawn again.
            trace(from: zip(old, new).prefix { $0 == $1 }.count)
        }
    }
    private func trace(from first: Int) {
        turn += 1
        let mine = turn
        // Many small lines go by in a run. One long line takes its time.
        let pace = max(0.03, min(0.28, 0.9 / Double(max(1, strokes.count - first))))
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return drawn = Double(strokes.count) }
        drawn = Double(first)
        Task { @MainActor in
            for i in strokes.indices.dropFirst(first) {
                drawn = Double(i) + 0.001
                let start = Date()
                while drawn < Double(i + 1) {
                    try? await Task.sleep(for: .milliseconds(12))
                    guard mine == turn else { return }
                    drawn = Double(i) + min(1, Date().timeIntervalSince(start) / pace)
                }
            }
        }
    }
}
private struct Counting: ViewModifier {
    let value: Double
    func body(content: Content) -> some View { content.accessibilityLabel("Drawing") }
}

private struct ArrowView: View {
    let from: CGPoint, to: CGPoint
    let color: Color
    @State private var drawn = 0.0

    var body: some View {
        let flat = abs(to.x - from.x) >= abs(to.y - from.y)
        let middle = flat ? (from.x + to.x) / 2 : (from.y + to.y) / 2
        let line = Path {
            $0.move(to: from)
            $0.addCurve(
                to: to,
                control1: flat ? CGPoint(x: middle, y: from.y) : CGPoint(x: from.x, y: middle),
                control2: flat ? CGPoint(x: middle, y: to.y) : CGPoint(x: to.x, y: middle)
            )
        }
        let way: CGFloat = flat ? (to.x < from.x ? -1 : 1) : (to.y < from.y ? -1 : 1)
        let head = Path {
            $0.move(to: flat ? CGPoint(x: to.x - 8 * way, y: to.y - 5) : CGPoint(x: to.x - 5, y: to.y - 8 * way))
            $0.addLine(to: to)
            $0.addLine(to: flat ? CGPoint(x: to.x - 8 * way, y: to.y + 5) : CGPoint(x: to.x + 5, y: to.y - 8 * way))
        }
        let style = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
        ZStack {
            Trimmed(path: line, end: drawn).stroke(color, style: style)
            head.stroke(color, style: style).opacity(drawn > 0.95 ? 1 : 0)
        }
        .onAppear { withAnimation(.easeInOut(duration: 0.22)) { drawn = 1 } }
        .accessibilityLabel("Arrow")
    }
}
private struct Trimmed: Shape {
    let path: Path
    var end: Double
    var animatableData: Double { get { end } set { end = newValue } }
    func path(in rect: CGRect) -> Path { path.trimmedPath(from: 0, to: end) }
}

/// Text on a note stays readable, whatever colors are asked for.
enum Ink {
    static func rgb(_ hex: String?) -> [Double]? {
        guard let hex, hex.count == 7, hex.first == "#", let n = Int(hex.dropFirst(), radix: 16) else { return nil }
        return [16, 8, 0].map { Double(n >> $0 & 255) / 255 }
    }
    static func on(_ paper: String, wanted: String?) -> String {
        if let wanted, let c = contrast(paper, wanted), c >= 3 { return wanted }
        return (contrast(paper, "#ffffff") ?? 21) >= (contrast(paper, "#1d1d1f") ?? 0) ? "#ffffff" : "#1d1d1f"
    }
    static func contrast(_ a: String, _ b: String) -> Double? {
        guard let a = rgb(a), let b = rgb(b) else { return nil }
        func light(_ c: [Double]) -> Double {
            let v = c.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]
        }
        let (x, y) = (light(a), light(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}
extension Color {
    init?(hex: String?) {
        guard let c = Ink.rgb(hex) else { return nil }
        self.init(red: c[0], green: c[1], blue: c[2])
    }
}
