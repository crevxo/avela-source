import AppKit
import SwiftUI

/// Shows every state over test backgrounds and photographs only that area.
/// Avela --gallery FOLDER
@MainActor
final class Gallery {
    private let host: AppDelegate
    private var area = CGRect.zero
    init(_ host: AppDelegate) { self.host = host }

    func run(_ folder: String) {
        Task { @MainActor in
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let screen = NSScreen.screens[0]
            host.bar.follow(CGPoint(x: screen.frame.midX, y: screen.frame.midY))
            let visible = screen.visibleFrame
            area = CGRect(x: visible.midX - 400, y: visible.maxY - 480, width: 800, height: 480)
            let back = FloatingPanel(size: area.size)
            back.level = .floating
            back.setFrameOrigin(area.origin)
            // The two windows the person sets things up in.
            back.contentView = NSHostingView(rootView: Self.backgrounds[0].1)
            back.orderFrontRegardless()
            for (name, view) in [("setup", AnyView(Setup(shortcut: "⌃Space") {})), ("live", AnyView(LiveSetup { _ in })), ("settings", AnyView(Settings(desk: .init(models: { [("a", "GPT-6.3 Astra"), (Mind.recommended, "GPT-6.1 Terra")] }, model: { Mind.recommended }, live: { Live.Model.mini.rawValue }))))] {
                let host = NSHostingView(rootView: view.background(.black.opacity(0.45), in: .rect(cornerRadius: 26)).glassEffect(.regular, in: .rect(cornerRadius: 26)).environment(\.colorScheme, .dark).environment(\.controlActiveState, .key))
                let window = FloatingPanel(size: host.fittingSize)
                window.contentView = host
                window.appearance = NSAppearance(named: .darkAqua)
                window.setFrameOrigin(CGPoint(x: area.midX - window.frame.width / 2, y: area.maxY - window.frame.height - 6))
                window.orderFrontRegardless()
                await photo("\(folder)/window-\(name)")
                window.close()
            }
            for need in [DragHelp.Need.hands, .screen] {
                for side in [DragHelp.Side.below, .right] {
                    let state = DragHelp.State(need)
                    if need == .screen { state.got = [.hands] }
                    let sizes = DragHelp.sizes(state), size = side == .below ? sizes.wide : sizes.tall
                    state.side = side
                    let window = FloatingPanel(size: size)
                    let view = NSHostingView(rootView: DragHelpView(state: state) {})
                    view.sizingOptions = []
                    window.contentView = view
                    window.setFrameOrigin(CGPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2))
                    window.orderFrontRegardless()
                    await photo("\(folder)/card-\(need)-\(side)")
                    window.close()
                }
            }
            for (name, view) in Self.backgrounds {
                back.contentView = NSHostingView(rootView: view)
                back.orderFrontRegardless()
                host.bar.panel.orderFrontRegardless()
                await states("\(folder)/\(name)", screen)
            }
            NSApp.terminate(nil)
        }
    }
    private func states(_ path: String, _ screen: NSScreen) async {
        let agent = host.agent, board = host.board
        let visible = screen.visibleFrame
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: area.minX + x, y: area.maxY - y) }
        agent.phase = .idle
        await photo(path + "-1-idle")
        agent.phase = .connecting
        await photo(path + "-2-connecting", 0.16)
        agent.phase = .listening
        agent.level = 0.8
        await photo(path + "-3-listening")
        agent.name("closing unrelated tabs")
        agent.phase = .thinking
        await photo(path + "-4-thinking")
        agent.name("find the flight confirmation from last Tuesday, check the seat and put the times in my calendar with a reminder")
        await photo(path + "-7-long")
        agent.name("closing unrelated tabs")
        agent.phase = .acting
        board.show(.init(kind: .note(text: "Yes, I can hear you", background: nil, color: nil, size: nil), at: CGPoint(x: visible.midX, y: visible.maxY - 92), centered: true), id: "answer", on: screen)
        await photo(path + "-5-answer", 0.28)
        await photo(path + "-5b-answer", 0.1)
        board.restyle("answer", text: "Yes, I can hear you", background: nil, color: "#ec2342", size: 40, on: screen)
        await photo(path + "-5c-big", 0.5)
        board.close("answer")
        await photo(path + "-5d-wipe", 0.02)
        board.show(.init(kind: .note(text: "Swiss railway ideas\n✓ Bold bars\nBroad black hands", background: "clear#ffffff", color: nil, size: nil), at: at(560, 60)), id: "bare", on: screen)
        board.show(.init(kind: .note(text: "Before you send it\n✓ Fix the date\nAttach the budget\nAsk Sam about June", background: nil, color: nil, size: nil), at: at(40, 160)), id: "plan", on: screen)
        board.show(.init(kind: .arrow(CGSize(width: 190, height: 90), CGPoint(x: 0, y: 0), CGPoint(x: 190, y: 90), color: "#35c2e8"), at: at(250, 230)), id: "arrow", on: screen)
        board.show(.init(kind: .sketch(CGSize(width: 200, height: 200), [
            .init(d: "M0 0H100V100H0Z", fill: "#dcdcdf"),
            .init(d: "M50 6A44 44 0 1 1 49.9 6Z", color: "#1d1d1f", width: 1.5),
            .init(d: "M50 50L36 28M50 50L74 27", color: "#1d1d1f", width: 5),
            .init(d: "M50 50L68 80", color: "#ff3b30", width: 2),
        ]), at: at(470, 220)), id: "clock", on: screen)
        await wait(1.8)
        board.show(.init(kind: .note(text: "Before you send it\n✓ Fix the date\n✓ Attach the budget\nAsk Sam about June", background: nil, color: nil, size: nil), at: at(40, 160)), id: "plan", on: screen)
        await wait(1.6)
        if let card = board.cards["plan"] { board.point(CGPoint(x: card.panel.frame.midX, y: card.panel.frame.midY)) }
        await photo(path + "-6-notes")
        board.close()
        let review = Review()
        review.show(.init(words: "Tab to submit", keyOnly: false) { _ in }, at: at(420, 300), below: .zero)
        await photo(path + "-8-review", 3)
        review.close()
        await wait(0.3)
    }
    private func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
    private func photo(_ path: String, _ after: Double = 0.8) async {
        await wait(after)
        let top = NSScreen.screens[0].frame.maxY
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-x", "-R", "\(area.minX),\(top - area.maxY),\(area.width),\(area.height)", path + ".png"]
        try? task.run()
        task.waitUntilExit()
    }
    private static let words = String(repeating: "Quarterly budget notes and a long page of ordinary text. ", count: 40)
    private static let backgrounds: [(String, AnyView)] = [
        ("photo", AnyView(LinearGradient(colors: [.orange, .pink, .cyan, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing).overlay(Text(words).foregroundStyle(.black).font(.system(size: 15)).padding(12), alignment: .topLeading).clipped())),
        ("white", AnyView(Color.white.overlay(Text(words).foregroundStyle(.black).font(.system(size: 15)).padding(12), alignment: .topLeading).clipped())),
        ("black", AnyView(Color(white: 0.1).overlay(Text(words).foregroundStyle(.white).font(.system(size: 15)).padding(12), alignment: .topLeading).clipped())),
    ]
}
