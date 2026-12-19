import AppKit
import ApplicationServices
import ReachCore

enum Role: String {
    case sender
    case receiver
}

struct Settings {
    private let defaults = UserDefaults.standard

    var role: Role? {
        get { defaults.string(forKey: "role").flatMap(Role.init) }
        nonmutating set { defaults.set(newValue?.rawValue, forKey: "role") }
    }

    var passphrase: String? {
        get { defaults.string(forKey: "passphrase") }
        nonmutating set { defaults.set(newValue, forKey: "passphrase") }
    }

    var target: Target? {
        get { defaults.string(forKey: "target").flatMap(Target.init(stored:)) }
        nonmutating set { defaults.set(newValue?.stored, forKey: "target") }
    }

    /// On until someone switches it off: few people go looking for updates themselves.
    var updatesAutomatically: Bool {
        get { defaults.object(forKey: "automaticUpdates") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "automaticUpdates") }
    }

    /// Off until someone at the shared Mac turns it on: the shared key alone was never
    /// enough to see the screen.
    var showsScreen: Bool {
        get { defaults.bool(forKey: "showsScreen") }
        nonmutating set { defaults.set(newValue, forKey: "showsScreen") }
    }
}

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let settings = Settings()
    private let personName = NSFullUserName().split(separator: " ").first.map(String.init) ?? "Someone"
    private let computerName = Host.current().localizedName ?? "Shared Mac"
    private var sender: Sender?
    private var receiver: Receiver?
    private var viewer: Viewer?
    private var screenAvailable = false
    private var statusText = ""
    private var discovered: [String] = []
    private var activity: NSObjectProtocol?
    private var explainedKeyboard = false
    // REACH_UPDATE_FEED points a test run at a feed of its own.
    private let updater = Updater(
        bundle: Bundle.main.bundleURL,
        feed: ProcessInfo.processInfo.environment["REACH_UPDATE_FEED"].flatMap(URL.init(string:)) ?? Updater.feed
    )
    private var updateTimer: Timer?
    /// Someone is in control through this Mac or watching its screen, so it's the wrong
    /// moment to reopen.
    private var busy = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        SystemShortcuts.restore()
        // Keeps App Nap from coalescing our timers and network wakeups.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Forwarding keyboard and mouse"
        )
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        startRole()
        scheduleUpdates()
    }

    func applicationWillTerminate(_ notification: Notification) {
        sender?.stop()
        receiver?.stop()
        SystemShortcuts.restore()
    }

    // MARK: Roles

    private func startRole() {
        sender?.stop()
        receiver?.stop()
        sender = nil
        receiver = nil
        viewer?.close()
        screenAvailable = false
        discovered = []
        busy = false

        guard let role = settings.role else {
            return show("Choose what this Mac is", dimmed: true)
        }
        guard let passphrase = settings.passphrase, !passphrase.isEmpty else {
            return show("Set the shared key (the same on all three Macs)", dimmed: true)
        }
        let key = Keys.master(passphrase: passphrase)

        switch role {
        case .sender:
            if !CGPreflightListenEventAccess() { CGRequestListenEventAccess() }
            if !AXIsProcessTrusted() {
                AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            }
            let sender = Sender(
                masterKey: key, name: personName,
                onStatus: { [weak self] status in
                    guard let self else { return }
                    let look: Look = status.blocked != nil ? .warning : status.active ? .inControl : .waiting
                    self.show(status.text, look, dimmed: !status.connected)
                    if let blocked = status.blocked { self.explain(blocked) }
                    self.viewer?.inControl = status.active
                    self.busy = status.active
                    self.installWhenIdle()
                },
                onDiscovered: { [weak self] names in self?.discoveredChanged(names) },
                onScreen: { [weak self] available in
                    self?.screenAvailable = available
                    if available { self?.viewer?.screenAvailable() }
                }
            )
            self.sender = sender
            sender.start()
            if let target = settings.target {
                sender.connect(to: target)
                show("Connecting to \(target.label)…", dimmed: true)
            } else {
                show("Looking for the shared Mac…", dimmed: true)
            }

        case .receiver:
            if !CGPreflightPostEventAccess() { CGRequestPostEventAccess() }
            let receiver = Receiver(masterKey: key, name: computerName, showsScreen: canShowScreen) { [weak self] status in
                guard let self else { return }
                let text = !CGPreflightPostEventAccess()
                    ? "Allow Reach under Accessibility in Privacy & Security, then quit and reopen it"
                    : self.settings.showsScreen && !ScreenFeed.isAllowed
                    ? "Allow Reach under Screen Recording in Privacy & Security, then quit and reopen it"
                    : status.text
                let viewers = status.viewers.isEmpty ? nil : "Watched by \(status.viewers.joined(separator: ", "))"
                let title = [status.controller, viewers].compactMap { $0 }.joined(separator: " · ")
                self.show(text, status.controller == nil ? .waiting : .inControl,
                          dimmed: title.isEmpty, title: title.isEmpty ? nil : title)
                self.busy = !title.isEmpty
                self.installWhenIdle()
            }
            self.receiver = receiver
            receiver.start()
            show("Starting…", dimmed: true)
        }
    }

    private func discoveredChanged(_ names: [String]) {
        discovered = names.filter { $0 != computerName }
        // With exactly one shared Mac around, there's nothing to choose.
        if settings.target == nil, discovered.count == 1 {
            connect(to: .service(discovered[0]))
        }
    }

    private func connect(to target: Target) {
        if target != settings.target { viewer?.close() }
        settings.target = target
        sender?.connect(to: target)
    }

    /// What the menu bar icon is saying.
    private enum Look {
        case waiting, inControl, warning
    }

    private func show(_ text: String, _ look: Look = .waiting, dimmed: Bool, title: String? = nil) {
        statusText = text
        guard let button = statusItem.button else { return }
        // A warning borrows the system's triangle: it has to be noticed, not recognised.
        let warning = look == .warning
            ? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "Reach needs attention")
            : nil
        button.image = warning ?? Mark.image(solid: look == .inControl)
        button.appearsDisabled = dimmed
        button.imagePosition = .imageLeading
        button.title = title.map { " \($0)" } ?? ""
        button.toolTip = text
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        menu.addItem(item("This Mac controls the shared Mac", #selector(chooseSender), on: settings.role == .sender))
        menu.addItem(item("This is the shared Mac", #selector(chooseReceiver), on: settings.role == .receiver))

        if settings.role == .sender {
            menu.addItem(.separator())
            let header = NSMenuItem(title: discovered.isEmpty ? "No shared Mac found on this network" : "Shared Macs nearby",
                                    action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for name in discovered {
                let entry = item(name, #selector(pickService(_:)), on: settings.target == .service(name))
                entry.representedObject = name
                entry.indentationLevel = 1
                menu.addItem(entry)
            }
            if let target = settings.target, case .address = target {
                let entry = item(target.label, nil, on: true)
                entry.indentationLevel = 1
                menu.addItem(entry)
            }
            menu.addItem(item("Connect to address…", #selector(enterAddress)))
            menu.addItem(.separator())
            let screen = item("Show Shared Mac's Screen", screenAvailable || viewer != nil ? #selector(showScreen) : nil)
            if screen.action == nil {
                screen.toolTip = "On the shared Mac, turn on Let Others See This Screen in Reach's menu. Both Macs need a version that has it"
            }
            menu.addItem(screen)
        }
        if settings.role == .receiver {
            menu.addItem(.separator())
            menu.addItem(item("Let Others See This Screen", #selector(toggleShowsScreen), on: settings.showsScreen))
        }

        menu.addItem(.separator())
        menu.addItem(item(settings.passphrase == nil ? "Set shared key…" : "Change shared key…", #selector(enterKey)))
        menu.addItem(item("Open Privacy & Security…", #selector(openPrivacy)))
        if updater != nil {
            menu.addItem(.separator())
            menu.addItem(item("Check for Updates…", #selector(checkForUpdates)))
            menu.addItem(item("Update Automatically", #selector(toggleAutomaticUpdates), on: settings.updatesAutomatically))
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Reach", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func item(_ title: String, _ action: Selector?, on: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = on ? .on : .off
        return item
    }

    @objc private func chooseSender() {
        settings.role = .sender
        startRole()
    }

    @objc private func chooseReceiver() {
        settings.role = .receiver
        startRole()
    }

    @objc private func pickService(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String else { return }
        connect(to: .service(name))
    }

    @objc private func enterAddress() {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "192.168.1.20 or macbook.local"
        if case .address? = settings.target { field.stringValue = settings.target?.label ?? "" }
        guard ask("Connect to the shared Mac", "Its address, if it doesn't show up in the list by itself.", field: field),
              let target = Target(typed: field.stringValue) else { return }
        connect(to: target)
    }

    @objc private func enterKey() {
        promptForKey(problem: nil)
    }

    private func promptForKey(problem: String?) {
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "At least 12 characters"
        let help = "Type the same key on all three Macs, at least 12 characters. Only Macs with this key can connect."
        let text = problem.map { "\($0)\n\n\(help)" } ?? help
        guard ask("Shared key", text, field: field) else { return }
        let key = field.stringValue
        if key.isEmpty {
            return promptForKey(problem: "Nothing reached the field. Click in it, then type the key.")
        }
        guard key.count >= 12 else {
            return promptForKey(problem: "That key has \(key.count) characters. It needs at least 12.")
        }
        settings.passphrase = key
        startRole()
    }

    // MARK: Screen

    private var canShowScreen: Bool { settings.showsScreen && ScreenFeed.isAllowed }

    @objc private func toggleShowsScreen() {
        settings.showsScreen = !settings.showsScreen
        // macOS asks the first time only, and applies a yes when the app reopens.
        if settings.showsScreen, !ScreenFeed.isAllowed { CGRequestScreenCaptureAccess() }
        receiver?.setShowsScreen(canShowScreen)
    }

    @objc private func showScreen() {
        if viewer == nil {
            guard let target = settings.target, let passphrase = settings.passphrase else { return }
            let viewer = Viewer(target: target, masterKey: Keys.master(passphrase: passphrase), name: personName) { [weak self] in
                self?.viewer = nil
                NSApp.setActivationPolicy(.accessory)
                self?.installWhenIdle()
            }
            self.viewer = viewer
            viewer.start()
            // A window like any other: in the Dock and under ⌘-Tab while it's open.
            NSApp.mainMenu = NSApp.mainMenu ?? windowMenu()
            NSApp.setActivationPolicy(.regular)
        }
        activate()
        viewer?.window.makeKeyAndOrderFront(nil)
    }

    private func windowMenu() -> NSMenu {
        let app = NSMenu()
        app.addItem(withTitle: "Quit Reach", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        let fullScreen = window.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        let main = NSMenu()
        for menu in [app, window] { main.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu }
        return main
    }

    @objc private func openPrivacy() {
        let pane = settings.role == .sender ? "Privacy_ListenEvent"
            : settings.showsScreen && !ScreenFeed.isAllowed && CGPreflightPostEventAccess() ? "Privacy_ScreenCapture"
            : "Privacy_Accessibility"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Spells out a blocked keyboard once per launch: the menu bar status alone is easy
    /// to miss, and the cure is in System Settings. A password field is left to the
    /// status line, since that passes by itself.
    private func explain(_ block: KeyboardBlock) {
        if case .secureInput = block { return }
        guard !explainedKeyboard else { return }
        explainedKeyboard = true
        let allowed = block == .notArriving
        activate()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Reach can't see your keyboard"
        alert.informativeText = "Your pointer would go to the shared Mac while your typing stayed on this one, so control stays here.\n\n"
            + (allowed
                ? "Reach is allowed under Input Monitoring, but macOS only applies that when the app reopens. If this comes back, turn Reach off and on again there."
                : "Allow Reach under Input Monitoring in Privacy & Security, then quit and reopen it.")
        alert.addButton(withTitle: allowed ? "Quit & Reopen" : "Open Input Monitoring")
        alert.addButton(withTitle: "Not Now")
        alert.window.level = .floating
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if allowed { relaunch() } else { openPrivacy() }
    }

    // MARK: Updates

    private func scheduleUpdates() {
        updateTimer?.invalidate()
        updateTimer = nil
        guard updater != nil, settings.updatesAutomatically else { return }
        // Shortly after opening, then a few times a day for Macs that are never restarted.
        let timer = Timer(fire: Date().addingTimeInterval(15), interval: 6 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.updateQuietly() }
        }
        RunLoop.main.add(timer, forMode: .common)
        updateTimer = timer
    }

    private func updateQuietly() async {
        guard let updater, settings.updatesAutomatically else { return }
        // Being offline or GitHub being down isn't worth a word; the next round tries again.
        _ = try? await updater.stage()
        installWhenIdle()
    }

    /// Reopening takes a second and drops the connection, so it waits until nobody is
    /// in control and no dialog is open.
    private func installWhenIdle() {
        guard let updater, updater.staged != nil, settings.updatesAutomatically,
              !busy, viewer == nil, NSApp.modalWindow == nil else { return }
        // Fails when Reach sits somewhere it can't write to. Check for Updates… says so.
        guard (try? updater.install()) != nil else { return }
        relaunch()
    }

    @objc private func checkForUpdates() {
        guard let updater else { return }
        Task {
            do {
                guard let version = try await updater.stage() else {
                    alert("Reach is up to date", "Version \(updater.current) is the newest.", buttons: "OK")
                    return
                }
                guard alert("Reach \(version) is available",
                            "You have \(updater.current). Reach reopens by itself once it's installed.",
                            buttons: "Install and Reopen", "Not Now") else { return }
                try updater.install()
                relaunch()
            } catch {
                guard alert("Reach couldn't be updated",
                            "\(error.localizedDescription)\n\nYou can download the newest version yourself.",
                            buttons: "Open Download Page", "Not Now"),
                      let page = URL(string: "https://github.com/petterblaasmo/reach/releases/latest") else { return }
                NSWorkspace.shared.open(page)
            }
        }
    }

    @objc private func toggleAutomaticUpdates() {
        settings.updatesAutomatically = !settings.updatesAutomatically
        scheduleUpdates()
    }

    /// Returns whether the first button was chosen.
    @discardableResult
    private func alert(_ title: String, _ text: String, buttons: String...) -> Bool {
        activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        buttons.forEach { alert.addButton(withTitle: $0) }
        alert.window.level = .floating
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private func activate() {
        if #available(macOS 14, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func ask(_ title: String, _ text: String, field: NSTextField) -> Bool {
        // A menu bar app isn't frontmost when its menu is used, so without this the
        // typing goes to whichever app was in front and the field stays empty.
        activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.layout()
        alert.window.level = .floating
        alert.window.initialFirstResponder = field
        // Runs once the modal session is up, when the window can actually take focus.
        DispatchQueue.main.async {
            alert.window.makeKeyAndOrderFront(nil)
            alert.window.makeFirstResponder(field)
        }
        return alert.runModal() == .alertFirstButtonReturn
    }
}
