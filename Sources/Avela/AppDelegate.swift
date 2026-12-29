import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let agent = Agent()
    lazy var bar = BarWindow(agent)
    lazy var board = Board()
    private lazy var session = Session(agent, board)
    private var hotkey: Hotkey?
    private var item: NSStatusItem?
    private var setup: NSWindow?
    private var liveSetup: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let i = CommandLine.arguments.firstIndex(of: "--gallery"), CommandLine.arguments.count > i + 1 {
            Sounds.shared.quiet = true
            Gallery(self).run(CommandLine.arguments[i + 1])
            return
        }
        session.currentScreen = { [weak self] in self?.bar.screen }
        session.stepAside = { [weak self] in self?.bar.panel.ignoresMouseEvents = $0 }
        session.letGo = { [weak self] in self?.bar.letGo() }
        session.pointer.home = { [weak self] in self?.bar.drop }
        session.needsSetup = { [weak self] in self?.showSetup() }
        let saved = UserDefaults.standard
        session.mind.model = saved.string(forKey: "model") ?? session.mind.model
        session.mind.fast = saved.object(forKey: "fast") as? Bool ?? true
        session.live.model = saved.string(forKey: "liveModel").flatMap(Live.Model.init) ?? .full
        makeEditMenu()
        if let i = CommandLine.arguments.firstIndex(of: "--try"), CommandLine.arguments.count > i + 1 {
            bar.start()
            bar.panel.orderFrontRegardless()
            return Trial(self, session).run(CommandLine.arguments[i + 1])
        }
        hotkey = Hotkey { [weak self] in MainActor.assumeIsolated { self?.toggle() } }
        NSApp.setActivationPolicy(.regular)
        makeMenu()
        bar.start()
        if Session.ready {
            session.warm()
            bar.open()
            bar.stepBack()
        } else {
            showSetup()
        }
    }
    /// A click on the Dock icon: out and listening, or back in.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard Session.ready else {
            showSetup()
            return false
        }
        if bar.flight.isOut {
            session.stop()
            bar.close()
        } else {
            // Straight out as the drop, ready to listen.
            session.listen()
            bar.open(asDrop: true)
        }
        bar.stepBack()
        return false
    }
    func applicationWillTerminate(_ notification: Notification) { session.close() }

    /// The shortcut starts it, and ends it again, like the stop button.
    private func toggle() {
        if agent.working { return session.stop() }
        session.listen()
        if Session.ready { bar.open(asDrop: true) }
    }

    /// Without one, copy, paste and select all don't work in the bar.
    private func makeEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        let main = NSMenu()
        main.addItem(NSMenuItem())
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main
    }
    private func makeMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { box in
            NSColor.black.setFill()
            NSBezierPath(cgPath: Mark().path(in: box).cgPath).fill()
            return true
        }
        image.isTemplate = true
        item.button?.image = image
        item.button?.setAccessibilityLabel("Avela")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.item = item
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector, key: String = "") {
            menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
        }
        add(agent.working ? "Stop" : "Talk", #selector(talk))
        add("Type…", #selector(type))
        if bar.flight.isOut { add("Put Away", #selector(tuck)) }
        if !board.cards.isEmpty { add("Clear Notes", #selector(clear)) }
        menu.addItem(.separator())
        let models = NSMenu()
        for model in session.mind.models {
            let entry = models.addItem(withTitle: model.name, action: #selector(pick), keyEquivalent: "")
            entry.target = self
            entry.representedObject = model.id
            entry.state = model.id == session.mind.model ? .on : .off
        }
        if models.items.isEmpty { models.addItem(withTitle: "Not connected yet", action: nil, keyEquivalent: "") }
        menu.addItem(withTitle: "Model", action: nil, keyEquivalent: "").submenu = models
        let speeds = NSMenu()
        for speed in Hands.Speed.allCases {
            let entry = speeds.addItem(withTitle: speed.rawValue, action: #selector(mouse), keyEquivalent: "")
            entry.target = self
            entry.state = speed == .chosen ? .on : .off
        }
        menu.addItem(withTitle: "Mouse Speed", action: nil, keyEquivalent: "").submenu = speeds
        add("Fast Answers (uses more of your plan)", #selector(fast))
        menu.items.last?.state = session.mind.fast ? .on : .off
        let lives = NSMenu()
        for (title, value) in [("Off", ""), ("Live", Live.Model.full.rawValue), ("Live, cheaper", Live.Model.mini.rawValue)] {
            let entry = lives.addItem(withTitle: title, action: #selector(pickLive), keyEquivalent: "")
            entry.target = self
            entry.representedObject = value
            entry.state = value == (Session.wantsLive ? session.live.model.rawValue : "") ? .on : .off
        }
        lives.addItem(.separator())
        lives.addItem(withTitle: String(format: "$%.2f of $%.0f this month", Budget.spent, Budget.limit), action: nil, keyEquivalent: "")
        lives.addItem(withTitle: "Key and Limit…", action: #selector(showLive), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Live", action: nil, keyEquivalent: "").submenu = lives
        add("Sounds", #selector(sounds))
        menu.items.last?.state = Sounds.shared.on ? .on : .off
        add("Open at Login", #selector(login))
        menu.items.last?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        add("Permissions…", #selector(showSetup))
        menu.addItem(.separator())
        add("Quit Avela", #selector(quit), key: "q")
    }
    @objc private func talk() { toggle() }
    @objc private func type() {
        bar.open()
        // Once it has arrived.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in self?.bar.focus() }
    }
    @objc private func tuck() {
        session.stop()
        bar.close()
    }
    @objc private func clear() { board.close() }
    @objc private func pick(_ item: NSMenuItem) {
        session.mind.model = item.representedObject as? String
        UserDefaults.standard.set(session.mind.model, forKey: "model")
        session.warm()
    }
    @objc private func mouse(_ item: NSMenuItem) {
        if let speed = Hands.Speed(rawValue: item.title) { Hands.Speed.chosen = speed }
    }
    @objc private func fast() {
        session.mind.fast.toggle()
        UserDefaults.standard.set(session.mind.fast, forKey: "fast")
    }
    @objc private func pickLive(_ item: NSMenuItem) {
        let model = (item.representedObject as? String).flatMap(Live.Model.init)
        session.stop()
        Session.wantsLive = model != nil
        guard let model else { return }
        session.live.model = model
        UserDefaults.standard.set(model.rawValue, forKey: "liveModel")
        if !LiveKey.exists { showLive() }
    }
    @objc private func showLive() {
        liveSetup?.close()
        liveSetup = glassWindow(LiveSetup { [weak self] new in
            if new { Session.wantsLive = true }
            self?.liveSetup?.close()
            self?.bar.stepBack()
        })
    }
    /// A window of glass in the middle of the screen.
    private func glassWindow(_ view: some View) -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Avela"
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        window.contentView = NSHostingView(rootView: view.background(.black.opacity(0.45), in: .rect(cornerRadius: 26)).glassEffect(.regular, in: .rect(cornerRadius: 26)).environment(\.colorScheme, .dark))
        window.appearance = NSAppearance(named: .darkAqua)
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        return window
    }
    @objc private func sounds() { Sounds.shared.on.toggle() }
    @objc private func login() {
        let service = SMAppService.mainApp
        try? service.status == .enabled ? service.unregister() : service.register()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func showSetup() {
        if setup == nil {
            setup = glassWindow(Setup(shortcut: hotkey?.name ?? "the microphone") { [weak self] in
                self?.setup?.close()
                self?.session.warm()
                self?.bar.open()
                self?.bar.stepBack()
            })
        }
        NSApp.activate()
        setup?.makeKeyAndOrderFront(nil)
    }
}
