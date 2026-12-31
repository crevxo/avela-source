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
    private var makerSetup: NSWindow?
    private var settings: NSWindow?
    private var guide: NSWindow?
    private var memory: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if SideTrial.start() { return }
        if let i = CommandLine.arguments.firstIndex(of: "--gallery"), CommandLine.arguments.count > i + 1 {
            Sounds.shared.quiet = true
            Gallery(self).run(CommandLine.arguments[i + 1])
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--icon"), CommandLine.arguments.count > i + 1 {
            Slot.draw(into: CommandLine.arguments[i + 1])
            return NSApp.terminate(nil)
        }
        agent.close = { [weak self] in self?.tuck() }
        agent.menu = { [weak self] in self?.dropMenu() }
        session.currentScreen = { [weak self] in self?.bar.screen }
        session.stepAside = { [weak self] in self?.bar.yields = $0 }
        session.previousApp = { [weak self] in self?.bar.before?.processIdentifier }
        session.letGo = { [weak self] in self?.bar.letGo() }
        session.pointer.home = { [weak self] in self?.bar.drop }
        session.showSettings = { [weak self] in self?.showSettings() }
        session.showGuide = { [weak self] in self?.showGuide() }
        session.showMemory = { [weak self] in self?.showMemory() }
        session.needsSetup = { [weak self] in self?.showSetup() }
        let saved = UserDefaults.standard
        session.mind.fast = saved.object(forKey: "fast") as? Bool ?? true
        session.live.model = saved.string(forKey: "liveModel").flatMap(Live.Model.init) ?? .full
        makeEditMenu()
        if let i = CommandLine.arguments.firstIndex(of: "--try"), CommandLine.arguments.count > i + 1 {
            if CommandLine.arguments.contains("--drop") { BarWindow.aside = -470 }
            bar.start()
            bar.panel.orderFrontRegardless()
            return Trial(self, session).run(CommandLine.arguments[i + 1])
        }
        if Move.offer() { return NSApp.terminate(nil) }
        hotkey = Hotkey { [weak self] in MainActor.assumeIsolated { self?.toggle() } }
        NSApp.setActivationPolicy(.regular)
        makeMenu()
        bar.start()
        if Session.ready {
            session.warm()
            // After an update it stays in the Dock if it was there before.
            if !CommandLine.arguments.contains("--tucked") { bar.open() }
            bar.stepBack()
        } else {
            showSetup()
            // Goes on with what is still missing.
            if DragHelp.wasGuiding, let next = DragHelp.Need.allCases.first(where: { !$0.given }) { DragHelp.shared.show(next) }
        }
        Updater.shared.isOut = { [weak self] in self?.bar.flight.isOut ?? false }
        Updater.shared.free = { [weak self] in
            guard let self else { return false }
            return !agent.working && agent.draft.isEmpty && board.cards.isEmpty && !DragHelp.shared.isOpen
                && ![setup, liveSetup, makerSetup, settings, guide, memory].contains { $0?.isVisible == true }
        }
        Updater.shared.start()
    }
    /// A click on the Dock icon: out and listening, or back in.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard Session.ready else {
            showSetup()
            return false
        }
        if let settings, settings.isVisible {
            settings.makeKeyAndOrderFront(nil)
            return false
        }
        if bar.flight.isOut {
            bar.close()
            session.stop()
        } else {
            // Straight out as the drop, ready to listen.
            session.listen()
            bar.open(asDrop: true)
            hint()
        }
        bar.stepBack()
        return false
    }
    func applicationWillTerminate(_ notification: Notification) {
        session.close()
        // A good moment for one that is waiting.
        if Updater.on { Updater.shared.install(opens: false) }
    }

    /// The shortcut starts it, and ends it again, like the stop button.
    private func toggle() {
        settings?.close()
        if agent.working, !session.canJoin { return session.stop() }
        session.listen()
        if Session.ready {
            bar.open(asDrop: true)
            hint()
        }
    }
    /// Once, for everybody who had Avela before there was a guide.
    private func hint() {
        guard !UserDefaults.standard.bool(forKey: "guideSeen") else { return }
        UserDefaults.standard.set(true, forKey: "guideSeen")
        session.say("New: ask me “What can you do?”")
    }

    /// For its shortcuts. Without an Edit menu, copy, paste and select all don't work in the bar.
    private func makeEditMenu() {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll), keyEquivalent: "a")
        let main = NSMenu()
        let own = NSMenu()
        add("Settings", #selector(showSettings), to: own, key: ",")
        add("Quit Avela", #selector(quit), to: own, key: "q")
        main.addItem(withTitle: "Avela", action: nil, keyEquivalent: "").submenu = own
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = main
    }
    /// Only for those who want it there.
    private func makeMenu() {
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
        guard Self.inMenuBar else { return }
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
        add(agent.working && !session.canJoin ? "Stop" : "Talk", #selector(talk), to: menu)
        fill(menu)
        menu.addItem(.separator())
        add("Settings", #selector(showSettings), to: menu, key: ",")
        add("Quit Avela", #selector(quit), to: menu, key: "q")
    }
    /// A right click on the Dock icon. macOS adds Quit itself.
    func applicationDockMenu(_ app: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        fill(menu)
        if menu.numberOfItems > 0 { menu.addItem(.separator()) }
        add("Settings", #selector(showSettings), to: menu)
        return menu
    }
    /// The same for a right click on the drop, with the Quit that the Dock adds.
    func dropMenu() -> NSMenu? {
        let menu = applicationDockMenu(NSApp)
        menu?.addItem(.separator())
        if let menu { add("Quit Avela", #selector(quit), to: menu) }
        return menu
    }
    private func fill(_ menu: NSMenu) {
        if bar.flight.isOut { add("Put Away", #selector(tuck), to: menu) }
        if !board.cards.isEmpty { add("Clear Notes", #selector(clear), to: menu) }
        add("What You Can Say", #selector(showGuide), to: menu)
    }
    private func add(_ title: String, _ action: Selector, to menu: NSMenu, key: String = "") {
        menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self
    }
    @objc private func talk() { toggle() }
    @objc private func tuck() {
        bar.close()
        session.stop()
    }
    @objc private func clear() { board.close() }

    // MARK: Settings

    @objc private func showSettings() {
        session.pauseListeningForSettings()
        bar.settingsOpen = true
        settings?.close()
        settings = glassWindow(Settings(desk: desk))
    }
    @objc private func showGuide() {
        UserDefaults.standard.set(true, forKey: "guideSeen")
        guide?.close()
        guide = glassWindow(Guide(shortcut: hotkey?.name ?? "the microphone"))
    }
    private func showMemory() {
        memory?.close()
        memory = glassWindow(MemoryList())
    }
    private var desk: Settings.Desk {
        .init(
            done: { [weak self] in self?.settings?.close() },
            memory: { [weak self] in self?.showMemory() },
            maker: { Maker.chosen },
            pickMaker: { [weak self] in self?.pick($0) },
            editMaker: { [weak self] in self?.showMaker(.chosen) },
            models: { [weak self] in self?.session.mind.models ?? [] },
            model: { [weak self] in self?.session.mind.model },
            pickModel: { [weak self] in
                self?.session.mind.model = $0
                Maker.chosen.savedModel = $0
                self?.session.warm()
            },
            setFallback: { [weak self] enabled in
                UserDefaults.standard.set(enabled, forKey: "claudeToChatGPT")
                (self?.session.mind as? ClaudeCode)?.fallbackEnabled = enabled
            },
            fast: session.mind.fast,
            setFast: { [weak self] in
                self?.session.mind.fast = $0
                UserDefaults.standard.set($0, forKey: "fast")
            },
            live: { [weak self] in Session.wantsLive && LiveKey.live.exists ? self?.session.live.model.rawValue ?? "" : "" },
            setLive: { [weak self] in self?.pickLive($0) },
            editLive: { [weak self] in self?.showLive() },
            login: SMAppService.mainApp.status == .enabled,
            setLogin: {
                let service = SMAppService.mainApp
                try? $0 ? service.register() : service.unregister()
                return service.status == .enabled
            },
            menuBar: Self.inMenuBar,
            setMenuBar: { [weak self] in
                Self.inMenuBar = $0
                self?.makeMenu()
            },
            permissions: { [weak self] in self?.showSetup() },
            updates: Updater.on,
            setUpdates: { Updater.on = $0 },
            newer: { Updater.shared.ready?.version },
            update: { Updater.shared.install() }
        )
    }
    private static var inMenuBar: Bool {
        get { UserDefaults.standard.bool(forKey: "menuBar") }
        set { UserDefaults.standard.set(newValue, forKey: "menuBar") }
    }
    private func pick(_ maker: Maker) {
        guard maker != .chosen else { return }
        if maker.isSetUp { use(maker) } else { showMaker(maker) }
    }
    private func use(_ maker: Maker) {
        session.use(maker)
        // It has other rows now, and another height.
        if settings?.isVisible == true { showSettings() }
    }
    private func showMaker(_ maker: Maker) {
        makerSetup?.close()
        makerSetup = glassWindow(MakerSetup(maker) { [weak self] works in
            if works { self?.use(maker) }
            self?.makerSetup?.close()
        })
    }
    private func pickLive(_ choice: String) {
        let model = Live.Model(rawValue: choice)
        session.stop()
        // Not on before it has a key.
        Session.wantsLive = model != nil && LiveKey.live.exists
        guard let model else { return }
        session.live.model = model
        UserDefaults.standard.set(model.rawValue, forKey: "liveModel")
        if !LiveKey.live.exists { showLive() }
    }
    @objc private func showLive() {
        liveSetup?.close()
        liveSetup = glassWindow(LiveSetup { [weak self] new in
            if new { Session.wantsLive = true }
            self?.liveSetup?.close()
        })
    }
    /// A window of glass in the middle of the screen.
    func glassWindow(_ view: some View, show: Bool = true) -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Avela"
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        let host = NSHostingView(rootView: view.background(.black.opacity(0.45), in: .rect(cornerRadius: 26)).glassEffect(.regular, in: .rect(cornerRadius: 26)).environment(\.colorScheme, .dark))
        // Or it leaves room for the title bar, and the margin on top is larger.
        host.safeAreaRegions = []
        window.contentView = host
        for button in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
        window.appearance = NSAppearance(named: .darkAqua)
        // It has to have its size before it can be put in the middle.
        window.layoutIfNeeded()
        if let size = window.contentView?.fittingSize { window.setContentSize(size) }
        window.center()
        var closing: NSObjectProtocol?
        closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            if let closing { NotificationCenter.default.removeObserver(closing) }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.closed() } }
        }
        guard show else { return window }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        return window
    }
    /// The keyboard goes to the next of our windows, or back to the app before.
    private func closed() {
        if settings?.isVisible == false { settings = nil; bar.settingsOpen = false }
        // It is hidden while the card is there, and comes back after that.
        if setup?.isVisible == false, !DragHelp.shared.isOpen { setup = nil }
        if let next = [makerSetup, liveSetup, memory, settings, guide, setup].compactMap({ $0 }).first(where: \.isVisible) { return next.makeKeyAndOrderFront(nil) }
        bar.stepBack()
    }
    @objc private func quit() { NSApp.terminate(nil) }

    private func start() {
        DragHelp.shared.close(back: false)
        setup?.close()
        session.warm()
        bar.open()
        // Once, so that people know what there is to say.
        if UserDefaults.standard.bool(forKey: "guideSeen") { bar.stepBack() } else { showGuide() }
    }
    @objc private func showSetup() {
        if DragHelp.shared.goOn() { return }
        if setup == nil {
            setup = glassWindow(Setup(shortcut: hotkey?.name ?? "the microphone", visible: { [weak self] in self?.setup?.isVisible == true }) { [weak self] in self?.start() })
        }
        // Out of the way while the card is there, then back to what is still missing.
        DragHelp.shared.began = { [weak self] in self?.setup?.orderOut(nil) }
        DragHelp.shared.done = { [weak self] in
            // Nothing is missing any more.
            if Session.ready { self?.start() ?? () ; return }
            self?.showSetup()
        }
        NSApp.activate()
        setup?.makeKeyAndOrderFront(nil)
    }
}
