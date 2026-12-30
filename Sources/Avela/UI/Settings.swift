import Combine
import SwiftUI

/// Everything that can be set, in one window.
struct Settings: View {
    /// What the app does with a choice, and what it knows at the moment.
    @MainActor struct Desk {
        var done: () -> Void = {}
        var memory: () -> Void = {}
        var maker: () -> Maker = { .chatGPT }
        var pickMaker: (Maker) -> Void = { _ in }
        var editMaker: () -> Void = {}
        var models: () -> [(id: String, name: String)] = { [] }
        var model: () -> String? = { nil }
        var pickModel: (String) -> Void = { _ in }
        var setFallback: (Bool) -> Void = { _ in }
        var fast = true
        var setFast: (Bool) -> Void = { _ in }
        /// The Live model, or "" when it's off.
        var live: () -> String = { "" }
        var setLive: (String) -> Void = { _ in }
        var editLive: () -> Void = {}
        var login = false
        var setLogin: (Bool) -> Bool = { $0 }
        var menuBar = false
        var setMenuBar: (Bool) -> Void = { _ in }
        var permissions: () -> Void = {}
        var updates = true
        var setUpdates: (Bool) -> Void = { _ in }
        /// The version that is ready to be put in place.
        var newer: () -> String? = { nil }
        var update: () -> Void = {}
    }
    let desk: Desk
    @State private var maker = Maker.chatGPT
    @State private var models: [(id: String, name: String)] = []
    @State private var model = ""
    @State private var fast = true
    @AppStorage("background") private var background = true
    @State private var speed = Hands.Speed.chosen
    @State private var rest = Session.Rest.chosen
    @State private var live = ""
    @State private var money = ""
    @State private var sounds = Sounds.shared.on
    @State private var login = false
    @State private var menuBar = false
    @State private var updates = true
    @State private var chats = Chats.on
    @State private var fallback = UserDefaults.standard.bool(forKey: "claudeToChatGPT")
    @State private var early = ClaudeCode.startsEarly
    /// Some copies can't replace themselves.
    @State private var works = Updater.works
    @State private var newer: String?
    private let look = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(desk: Desk) {
        self.desk = desk
        let maker = desk.maker(), live = desk.live()
        (_maker, _models, _model, _live) = (State(initialValue: maker), State(initialValue: Self.sorted(desk.models(), maker)), State(initialValue: desk.model() ?? ""), State(initialValue: live))
        (_newer, _money) = (State(initialValue: desk.newer()), State(initialValue: Self.spent))
    }
    var body: some View {
        ViewThatFits(in: .vertical) {
            rows.windowMargins(flexible: true)
            ScrollView { rows.windowMargins(flexible: true) }.fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxHeight: max(1, (NSScreen.main?.visibleFrame.height ?? 800) - 16))
        .fixedSize(horizontal: true, vertical: true)
        .onAppear {
            (fast, login, menuBar, updates) = (desk.fast, desk.login, desk.menuBar, desk.updates)
            refresh()
        }
        .onReceive(look) { _ in refresh() }
    }
    var rows: some View {
        SettingsRows(limit: min(776, (NSScreen.main?.visibleFrame.height ?? 800) - 16) - 64) {
            HStack {
                Text("Settings").font(.system(size: 24, weight: .bold))
                Spacer()
                Button("Done", action: desk.done).buttonStyle(.bordered).keyboardShortcut("w", modifiers: .command)
            }
            row("AI", maker == .chatGPT ? maker.takes : nil) {
                Picker("AI", selection: Binding { maker } set: { desk.pickMaker($0); refresh() }) {
                    ForEach(Maker.allCases, id: \.self) { Text($0 == .chatGPT ? "\($0.name) (Recommended)" : $0.name).tag($0) }
                }
            }
            // In a row of its own. Beside the list of AIs there is no room for it.
            if maker != .chatGPT {
                row(maker == .claudeCode ? "Account" : maker.hasOwnAddress ? "Address" : "Key", maker.takes) { Button("Change…", action: desk.editMaker).buttonStyle(.bordered) }
            }
            row("Model") {
                if models.isEmpty {
                    Text("Not connected yet").foregroundStyle(.white.opacity(0.75))
                } else {
                    Picker("Model", selection: Binding { model } set: { model = $0; desk.pickModel($0) }) {
                        ForEach(models, id: \.id) { Text($0.id == maker.recommended ? "\($0.name) (Recommended)" : $0.name).tag($0.id) }
                    }
                }
            }
            if maker == .chatGPT {
                row("Fast answers", "Uses more of your plan") {
                    Toggle("Fast answers", isOn: Binding { fast } set: { fast = $0; desk.setFast($0) })
                }
            }
            if maker == .claudeCode {
                row("Use ChatGPT at Claude’s limit", ClaudeCode.backupUntil.map { "Using ChatGPT until \($0.formatted(date: .omitted, time: .shortened))" } ?? "Sends your requests, screen and memories to ChatGPT") {
                    Toggle("Use ChatGPT at Claude’s limit", isOn: Binding { fallback } set: { fallback = $0; desk.setFallback($0) })
                }
                if fallback {
                    row("Fallback model", "ChatGPT plan") { FallbackPicker() }
                }
            }
            row("Live", live.isEmpty ? "Reacts while you’re still talking" : money) {
                if !live.isEmpty { Button("Key and limit…", action: desk.editLive).buttonStyle(.bordered) }
                Picker("Live", selection: Binding { live } set: { live = $0; desk.setLive($0) }) {
                    Text("Off").tag("")
                    Text("On").tag(Live.Model.full.rawValue)
                    Text("On, lower cost").tag(Live.Model.mini.rawValue)
                }
            }
            Divider().frame(maxWidth: .infinity)
            row("Work in the background", "Some steps still bring a window forward") {
                Toggle("Work in the background", isOn: $background)
            }
            row("Mouse speed") {
                Picker("Mouse speed", selection: Binding { speed } set: { speed = $0; Hands.Speed.chosen = $0 }) {
                    ForEach(Hands.Speed.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if maker == .claudeCode {
                row("Start before I finish", "Faster, but uses more of your plan") {
                    Toggle("Start before I finish", isOn: Binding { early } set: { early = $0; ClaudeCode.startsEarly = $0 })
                }
            }
            row("Stop listening", "Choose when Avela stops listening") {
                Picker("Stop listening", selection: Binding { rest } set: { rest = $0; Session.Rest.chosen = $0 }) {
                    ForEach(Session.Rest.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            Divider().frame(maxWidth: .infinity)
            row("Memory", Memory.shared.facts.isEmpty ? "Nothing yet" : Memory.shared.facts.count == 1 ? "1 thing" : "\(Memory.shared.facts.count) things") { Button("Show…", action: desk.memory).buttonStyle(.bordered) }
            if hasChats {
                row("Claude Code chats", "Lets your AI read them") { Toggle("Claude Code chats", isOn: Binding { chats } set: { chats = $0; Chats.on = $0 }) }
            }
            Divider().frame(maxWidth: .infinity)
            row("Sounds") { Toggle("Sounds", isOn: Binding { sounds } set: { sounds = $0; Sounds.shared.on = $0 }) }
            row("Open at login") { Toggle("Open at login", isOn: Binding { login } set: { login = desk.setLogin($0) }) }
            row("Show in menu bar") { Toggle("Show in menu bar", isOn: Binding { menuBar } set: { menuBar = $0; desk.setMenuBar($0) }) }
            row("Permissions") { Button("Review…", action: desk.permissions).buttonStyle(.bordered) }
            let version = "\(Updater.version) · Build \(Updater.build)"
            if works {
                let ready = newer.map { " · Version \($0) is ready" } ?? ""
                row("Automatic updates", "Version \(version)\(ready)") {
                    if newer != nil { Button("Update now", action: desk.update).buttonStyle(.bordered) }
                    Toggle("Automatic updates", isOn: Binding { updates } set: { updates = $0; desk.setUpdates($0) })
                }
            } else {
                row("Version") { Text(version).foregroundStyle(.white.opacity(0.75)) }
            }
        }
        .labelsHidden()
        .toggleStyle(SwitchToggleStyle(tint: Mark.hue))
        .font(.system(size: 13))
        .foregroundStyle(.white)
    }
    private let hasChats = FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.claude/projects")
    private func refresh() {
        maker = desk.maker()
        models = Self.sorted(desk.models(), maker)
        model = desk.model() ?? ""
        live = desk.live()
        newer = desk.newer()
        money = Self.spent
    }
    private static var spent: String { String(format: "$%.2f of $%.0f used", Budget.spent, Budget.limit) }
    /// The recommended one comes first. The others keep their order.
    private static func sorted(_ all: [(id: String, name: String)], _ maker: Maker) -> [(id: String, name: String)] {
        all.filter { $0.id == maker.recommended } + all.filter { $0.id != maker.recommended }
    }
    private func row(_ title: String, _ detail: String? = nil, @ViewBuilder _ control: () -> some View) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                if let detail { Text(detail).font(.callout).foregroundStyle(.white.opacity(0.75)).fixedSize() }
            }
            Spacer(minLength: 20)
            HStack { control() }.fixedSize()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The name the AI opens them by. Plain “Settings” is the Mac's.
    nonisolated static func isOwn(_ name: String) -> Bool {
        ["avela settings", "avela's settings", "the avela settings", "avela preferences"].contains(Session.bare(name))
    }
    /// Asked for by name. “Open settings” alone could also mean the Mac's.
    nonisolated static func wanted(_ words: String) -> Bool {
        var said = Session.bare(words)
        for extra in ["please ", "can you ", "could you ", "hey avela ", "avela "] where said.hasPrefix(extra) && said != "avela settings" {
            said = String(said.dropFirst(extra.count))
        }
        if said.hasSuffix(" please") { said = String(said.dropLast(7)) }
        for start in ["open up ", "open ", "show me ", "show ", "go to ", "change ", "bring up "] where said.hasPrefix(start) {
            said = String(said.dropFirst(start.count))
            break
        }
        return ["settings", "your settings", "avela settings", "avela's settings", "the avela settings", "your preferences", "avela preferences"].contains(said)
            && (said != "settings" || Session.bare(words) == "settings")
    }
}

let windowWidth: CGFloat = 456
extension View {
    /// All windows have the same width, and the same margin on every side. They are
    /// as tall as what is in them.
    func windowMargins(flexible: Bool = false) -> some View {
        padding(32).frame(width: flexible ? nil : windowWidth).fixedSize()
    }
}

/// Measure the actual controls, including the longest picker item.
struct SettingsRows: Layout {
    let limit: CGFloat
    static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .vertical
        return properties
    }

    static func gap(height: CGFloat, count: Int, limit: CGFloat) -> CGFloat {
        min(12, max(0, (limit - height) / CGFloat(max(1, count - 1))))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let height = sizes.reduce(0) { $0 + $1.height }
        let gap = Self.gap(height: height, count: sizes.count, limit: limit)
        return CGSize(width: max(windowWidth - 64, sizes.map(\.width).max() ?? 0),
                      height: height + gap * CGFloat(max(0, sizes.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let heights = subviews.map { $0.sizeThatFits(.unspecified).height }
        let gap = Self.gap(height: heights.reduce(0, +), count: heights.count, limit: limit)
        var y = bounds.minY
        for (row, height) in zip(subviews, heights) {
            row.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading,
                      proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height + gap
        }
    }
}

private struct FallbackPicker: View {
    @AppStorage(ClaudeCode.fallbackModelKey) private var choice = ""
    @State private var models: [(id: String, name: String)] = []
    @State private var problem: String?
    @State private var attempt = 0

    var body: some View {
        HStack {
            if let problem {
                Button("Retry") { attempt += 1 }.help(problem)
            }
            Picker("Fallback model", selection: $choice) {
                Text("ChatGPT default").tag("")
                if !choice.isEmpty && !models.contains(where: { $0.id == choice }) {
                    Text(models.isEmpty ? choice : "Unavailable (\(choice))").tag(choice)
                }
                ForEach(models, id: \.id) { Text($0.name).tag($0.id) }
            }
            .disabled(models.isEmpty && choice.isEmpty)
        }
        .task(id: attempt) {
            problem = nil
            let client = Mind(instructions: "", tool: [:])
            defer { client.close() }
            do {
                let list = try await client.listModels()
                try Task.checkCancellation()
                models = list
                if list.isEmpty { problem = "No compatible ChatGPT models available." }
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
        }
    }
}
