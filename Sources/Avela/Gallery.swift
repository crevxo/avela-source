import AppKit
import SwiftUI

/// Shows every state over test backgrounds and photographs only that area.
/// Avela --gallery FOLDER, or only the picture for the website with --site after it.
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
            if CommandLine.arguments.contains("--site") {
                await site("\(folder)/avela-1", back, screen)
                return NSApp.terminate(nil)
            }
            // The two windows the person sets things up in.
            back.contentView = NSHostingView(rootView: Self.backgrounds[0].1)
            back.orderFrontRegardless()
            for (name, view) in [("setup", AnyView(Setup(shortcut: "⌃Space") {})), ("live", AnyView(LiveSetup { _ in })), ("maker-key", AnyView(MakerSetup(.claude) { _ in })), ("guide", AnyView(Guide(shortcut: "⌃Space"))), ("maker-code", AnyView(MakerSetup(.claudeCode) { _ in })), ("maker-local", AnyView(MakerSetup(.local) { _ in })), ("settings", AnyView(Settings(desk: .init(models: { [("a", "GPT-6.3 Astra"), (Mind.recommended, "GPT-6.1 Terra")] }, model: { Mind.recommended }, live: { Live.Model.mini.rawValue })))), ("settings-code", AnyView(Settings(desk: .init(maker: { .claudeCode }, models: { [("claude-sonnet-5-6", "Sonnet 5.6")] }, model: { "claude-sonnet-5-6" }))))] {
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
    /// Avela at work in an email, filling the whole picture.
    private func site(_ path: String, _ back: FloatingPanel, _ screen: NSScreen) async {
        let agent = host.agent, visible = screen.visibleFrame
        area = CGRect(x: visible.midX - 380, y: visible.maxY - 428, width: 760, height: 428)
        back.setFrame(area, display: true)
        back.contentView = NSHostingView(rootView: Desk())
        back.orderFrontRegardless()
        host.bar.panel.orderFrontRegardless()
        agent.name("checking your email")
        agent.phase = .acting
        let top = NSScreen.screens[0].frame.maxY, pointer = Pointer(), review = Review()
        // The Send button of the window below, from the top left of the screen.
        let send = CGPoint(x: area.minX + 600, y: top - area.maxY + 374)
        await pointer.go(to: CGPoint(x: send.x - 90, y: send.y - 60))
        await pointer.go(to: send)
        review.show(.init(words: "Tab to send", keyOnly: false) { _ in }, at: CGPoint(x: send.x - 22, y: top - send.y + 6), below: .zero)
        await photo(path, 1.4)
        review.close()
        pointer.leave()
    }
    /// An email that is ready to go. All of it is made up.
    private struct Desk: View {
        var body: some View {
            ZStack(alignment: .top) {
                MeshGradient(width: 3, height: 3, points: [[0, 0], [0.5, 0], [1, 0], [0, 0.5], [0.55, 0.45], [1, 0.5], [0, 1], [0.5, 1], [1, 1]], colors: [
                    Color(red: 0.07, green: 0.16, blue: 0.40), Color(red: 0.12, green: 0.30, blue: 0.66), Color(red: 0.20, green: 0.44, blue: 0.82),
                    Color(red: 0.14, green: 0.32, blue: 0.70), Color(red: 0.36, green: 0.62, blue: 0.94), Color(red: 0.48, green: 0.74, blue: 0.97),
                    Color(red: 0.30, green: 0.54, blue: 0.90), Color(red: 0.60, green: 0.80, blue: 0.98), Color(red: 0.80, green: 0.90, blue: 1.00),
                ])
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 7) {
                        ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.79, blue: 0.25)], id: \.self) { Circle().fill($0).frame(width: 11, height: 11) }
                        Text("New Message").font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity).padding(.trailing, 47)
                    }
                    .padding(.horizontal, 14).frame(height: 38)
                    Divider()
                    line("To", "Sam Ortiz")
                    line("Subject", "Budget for June")
                    Text("Hi Sam,\n\nThe June budget is attached. I moved the review to Thursday at 3.\n\nThanks!")
                        .font(.system(size: 13.5)).lineSpacing(3).padding(16)
                    HStack(spacing: 7) {
                        Image(systemName: "tablecells.fill").foregroundStyle(.green)
                        Text("June budget.xlsx").font(.system(size: 12, weight: .medium))
                    }
                    .padding(.horizontal, 10).frame(height: 28).background(.black.opacity(0.06), in: .rect(cornerRadius: 7)).padding(.leading, 16)
                    Spacer(minLength: 0)
                    HStack {
                        Spacer()
                        Text("Send").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).frame(width: 72, height: 28).background(Color(red: 0.04, green: 0.48, blue: 1), in: .capsule)
                    }
                    .padding(14)
                }
                .foregroundStyle(.black)
                .frame(width: 500, height: 292)
                .background(.white, in: .rect(cornerRadius: 14))
                .clipShape(.rect(cornerRadius: 14))
                .shadow(color: .black.opacity(0.35), radius: 26, y: 14)
                .padding(.top, 104)
            }
            .environment(\.colorScheme, .light)
        }
        private func line(_ name: String, _ value: String) -> some View {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text(name).foregroundStyle(.black.opacity(0.5))
                    Text(value)
                    Spacer()
                }
                .font(.system(size: 13)).padding(.horizontal, 16).frame(height: 30)
                Divider()
            }
        }
    }
    private func states(_ path: String, _ screen: NSScreen) async {
        let agent = host.agent, board = host.board
        let visible = screen.visibleFrame
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: area.minX + x, y: area.maxY - y) }
        agent.phase = .idle
        await photo(path + "-1-idle")
        // As if the mouse were on the bar.
        func near(_ view: NSView?) -> NearbyView? { view as? NearbyView ?? view?.subviews.lazy.compactMap(near).first }
        near(host.bar.panel.contentView)?.changed(true)
        await photo(path + "-1b-near", 0.4)
        // And right on its buttons.
        func all(_ view: NSView?) -> [NearbyView] { (view as? NearbyView).map { [$0] } ?? (view?.subviews ?? []).flatMap(all) }
        all(host.bar.panel.contentView).forEach { $0.changed(true) }
        await photo(path + "-1c-lit", 0.4)
        all(host.bar.panel.contentView).forEach { $0.changed(false) }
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
        if let i = CommandLine.arguments.firstIndex(of: "--picture"), CommandLine.arguments.count > i + 1, let size = Picture.size(URL(filePath: CommandLine.arguments[i + 1]), within: CGSize(width: 360, height: 320)) {
            board.show(.init(kind: .picture(URL(filePath: CommandLine.arguments[i + 1]), size), at: at(800 - size.width - 16, 16)), id: "picture-1", on: screen)
            await photo(path + "-5f-picture", 0.9)
            board.close("picture-1")
        }
        board.show(.init(kind: .note(text: "The school profile is open. Two assignments are due this week: the statistics packet on Thursday and the English essay on Friday. Do you want me to open the packet first?", background: nil, color: nil, size: nil), at: CGPoint(x: visible.midX, y: visible.maxY - Bar.below - agent.pillHeight), centered: true, wide: true), id: "answer", on: screen)
        await photo(path + "-5e-long", 3.4)
        board.close("answer")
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
