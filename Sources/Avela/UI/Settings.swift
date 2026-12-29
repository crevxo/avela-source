import SwiftUI

/// Everything that can be set, in one window.
struct Settings: View {
    /// What the app does with a choice, and what it knows at the moment.
    @MainActor struct Desk {
        var models: () -> [(id: String, name: String)] = { [] }
        var model: () -> String? = { nil }
        var pickModel: (String) -> Void = { _ in }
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
    }
    let desk: Desk
    @State private var models: [(id: String, name: String)] = []
    @State private var model = ""
    @State private var fast = true
    @State private var speed = Hands.Speed.chosen
    @State private var live = ""
    @State private var money = ""
    @State private var sounds = Sounds.shared.on
    @State private var login = false
    @State private var menuBar = false
    private let look = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Settings").font(.system(size: 24, weight: .bold)).padding(.bottom, 14)
            row("Model") {
                if models.isEmpty {
                    Text("Not connected yet").foregroundStyle(.white.opacity(0.75))
                } else {
                    Picker("Model", selection: Binding { model } set: { model = $0; desk.pickModel($0) }) {
                        ForEach(models, id: \.id) { Text($0.name).tag($0.id) }
                    }
                }
            }
            row("Fast answers", "Uses more of your plan") {
                Toggle("Fast answers", isOn: Binding { fast } set: { fast = $0; desk.setFast($0) })
            }
            row("Mouse speed") {
                Picker("Mouse speed", selection: Binding { speed } set: { speed = $0; Hands.Speed.chosen = $0 }) {
                    ForEach(Hands.Speed.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Divider().padding(.vertical, 8)
            row("Live", live.isEmpty ? "Reacts while you’re still talking" : money) {
                if !live.isEmpty { Button("Key and limit…", action: desk.editLive).buttonStyle(.bordered) }
                Picker("Live", selection: Binding { live } set: { live = $0; desk.setLive($0) }) {
                    Text("Off").tag("")
                    Text("On").tag(Live.Model.full.rawValue)
                    Text("On, cheaper").tag(Live.Model.mini.rawValue)
                }
            }
            Divider().padding(.vertical, 8)
            row("Sounds") { Toggle("Sounds", isOn: Binding { sounds } set: { sounds = $0; Sounds.shared.on = $0 }) }
            row("Open at login") { Toggle("Open at login", isOn: Binding { login } set: { login = desk.setLogin($0) }) }
            row("Show in menu bar") { Toggle("Show in menu bar", isOn: Binding { menuBar } set: { menuBar = $0; desk.setMenuBar($0) }) }
            row("Permissions") { Button("Review…", action: desk.permissions).buttonStyle(.bordered) }
        }
        .labelsHidden()
        .toggleStyle(SwitchToggleStyle(tint: Mark.hue))
        .font(.system(size: 13))
        .foregroundStyle(.white)
        .padding(26)
        .frame(width: 440)
        .onAppear {
            (fast, login, menuBar) = (desk.fast, desk.login, desk.menuBar)
            refresh()
        }
        .onReceive(look) { _ in refresh() }
    }
    private func refresh() {
        models = desk.models()
        model = desk.model() ?? ""
        live = desk.live()
        money = String(format: "$%.2f of $%.0f used", Budget.spent, Budget.limit)
    }
    private func row(_ title: String, _ detail: String? = nil, @ViewBuilder _ control: () -> some View) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                if let detail { Text(detail).font(.callout).foregroundStyle(.white.opacity(0.75)).fixedSize() }
            }
            Spacer(minLength: 20)
            control().fixedSize()
        }
        .frame(minHeight: 38)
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
