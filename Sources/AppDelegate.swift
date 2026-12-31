import AppKit
import ServiceManagement
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let pulser = Pulser()
    private let agents = [AgentTracker(.claude), AgentTracker(.chatGPT)]
    private let watchQueue = DispatchQueue(label: "caps-pulse.watch", qos: .utility)
    private var statusItem: NSStatusItem!
    private var signals: [DispatchSourceSignal] = []
    private var timer: Timer?
    private var code = TerminalAgents.Status()
    private var testMode: Pulser.Mode?
    private let model = PanelModel()
    private let statusMenu = NSMenu()
    private var panelView: MenuHostingView<PanelView>?
    private var menuIsOpen = false
    private var aboutWindow: NSWindow?
    private var setupWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var settingsHost: MenuHostingView<SettingsPanel>?
    private var whatsNewWindow: NSWindow?
    private static let menuGap: CGFloat = 1      // between the menu bar and the menu
    private var testNumber = 0
    private var testStarted = Date.distantPast
    private var testTimer: Timer?
    private var currentTestLength = 8.0
    private static let previewLength = 8.0
    private var turnedOn = true
    private var turnedOnAt = Date.distantPast
    private var checkingCode = false
    private var lastCodeCheck = Date.distantPast
    private let accessQueue = DispatchQueue(label: "caps-pulse.access", qos: .utility)
    private var checkingAccess = false
    private var connected: Set<String> = []      // names of the apps it may look at
    private var accessTimer: Timer?
    private var lastToggle = Date.distantPast
    private var showInDock = false
    private var showInMenuBar = true
    private var lightOptions = LightOptions()
    private var signalSince: [LightSignal: Date] = [:]      // when each active signal began
    private var durationTimer: Timer?
    private var shortcut: Shortcut?
    private var updates: Updates?
    private var updateAnswer: Updates.Answer?       // to a check you asked for
    private var askingForUpdates = false
    private var updateCameByItself = false

    /// Where terminal agents usually run.
    private static let codeApps: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "com.github.wez.wezterm",
        "org.alacritty", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92",
        "dev.zed.Zed", "com.apple.dt.Xcode", "com.superlogical.rex", "ai.opencode.desktop",
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The launch event is only available while launching.
        let loginLaunch = Self.isLoginItemLaunch(NSAppleEventManager.shared().currentAppleEvent)

        let saved = UserDefaults.standard
        if let value = saved.object(forKey: "turnedOn") as? Bool { turnedOn = value }
        showInDock = saved.bool(forKey: "showInDock")
        if let value = saved.object(forKey: "showInMenuBar") as? Bool { showInMenuBar = value }
        lightOptions = LightOptions.load()
        pulser.setOptions(lightOptions)
        makeStatusItem()
        updateMenuBarIcon()

        // Only visible while the app is in the Dock.
        let appMenu = NSMenu()
        appMenu.delegate = self
        let mainMenu = NSMenu()
        mainMenu.addItem(withTitle: "Caps Pulse", action: nil, keyEquivalent: "").submenu = appMenu
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        mainMenu.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = windowMenu
        NSApp.mainMenu = mainMenu
        NSApp.setActivationPolicy(showInDock ? .regular : .accessory)
        shortcut = Shortcut { [weak self] in self?.toggleOn() }
        let updates = Updates(changed: { [weak self] in self?.showUpdate() },
                              found: { [weak self] in self?.announce($0) })
        self.updates = updates
        setUpMenu()
        // At login, a hidden icon stays hidden; opening the app by hand shows the settings.
        if !showInMenuBar && !loginLaunch { showSettingsWindow() }
        updates.start()

        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signals.append(source)
        }

        watchQueue.async {
            TerminalAgents.clearAllWaiting()       // from before this launch
            TerminalAgents.connectAll()
        }
        let timer = Timer(timeInterval: 0.1, target: self, selector: #selector(check),
                          userInfo: nil, repeats: true)
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        checkAccess()
    }

    func applicationWillTerminate(_ notification: Notification) {
        durationTimer?.invalidate()
        durationTimer = nil
        pulser.shutDown()
        agents.forEach { $0.shutDown() }
    }

    /// Clicking the Dock icon, or opening the app again, opens the menu in the
    /// menu bar, or the settings window when the icon is hidden.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if showInMenuBar {
            revealMenu()
        } else {
            showSettingsWindow()
        }
        return false
    }

    /// Shows the icon, then opens the menu from it. macOS needs a moment to
    /// place an icon that was hidden before the menu can hang from it.
    private func revealMenu() {
        let hidden = !statusItem.isVisible
        if hidden {
            makeStatusItem()
        } else {
            statusItem.isVisible = true
        }
        // Not through the main queue: the open menu would hold it up, and the
        // light and the menu itself would stop updating.
        perform(#selector(openMenu), with: nil, afterDelay: hidden ? 0.3 : 0)   // macOS places it first
    }

    /// A fresh item attached to the settings menu, so macOS opens it and shows
    /// the icon as active by itself. A hidden item can stay parked off screen,
    /// which is why showing the icon again replaces it.
    private func makeStatusItem() {
        if statusItem != nil {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = MenuIcon.make()
        item.button?.appearsDisabled = !turnedOn
        item.menu = statusMenu
        statusItem = item
    }

    /// Whether macOS opened the app at login, with no one asking for it.
    private static func isLoginItemLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event,
              event.eventID == kAEOpenApplication,
              let data = event.paramDescriptor(forKeyword: keyAEPropData) else { return false }
        // AppKit does not export kAELaunchedAsLogInItem, so its OSType is spelled out.
        let launchedAsLoginItem: OSType = 0x6C6F6769      // 'logi'
        return data.enumCodeValue == launchedAsLoginItem
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menuNeedsUpdate(menu)
        return menu
    }

    // MARK: Watching

    @objc private func check() {
        guard turnedOn else { return }
        let front = Self.frontApp
        for agent in agents {
            agent.check(inFront: agent.agent.owns(front)) { [weak self] in self?.updateLight() }
        }
        checkCode(front)
    }

    private func checkCode(_ front: String) {
        guard !checkingCode, Date().timeIntervalSince(lastCodeCheck) >= 0.25 else { return }
        lastCodeCheck = Date()
        checkingCode = true
        watchQueue.async {
            let latest = TerminalAgents.status()
            DispatchQueue.main.async {
                self.checkingCode = false
                guard self.turnedOn else { return }
                var status = latest
                let seen = status.finished.filter { Self.isLooking(at: $0, in: front) }
                if !seen.isEmpty {
                    status.finished.removeAll { seen.contains($0) }
                    self.watchQueue.async { TerminalAgents.clearFinished(seen) }
                }
                let gone = Set(status.finished + status.asking).filter { !Self.canRun($0) }
                if !gone.isEmpty {
                    status.finished.removeAll { gone.contains($0) }
                    status.asking.removeAll { gone.contains($0) }
                    self.watchQueue.async { TerminalAgents.clearWaiting(Array(gone)) }
                }
                self.code = status
                self.updateLight()
            }
        }
    }

    private static func isLooking(at prefix: String, in front: String) -> Bool {
        if codeApps.contains(front) { return true }
        return (prefix == TerminalAgent.codex.prefix ? Agent.chatGPT : Agent.claude).owns(front)
    }

    /// Whether any app is open that this terminal agent could be running in.
    /// Without one, whatever it was waiting for is over.
    private static func canRun(_ prefix: String) -> Bool {
        let app = prefix == TerminalAgent.codex.prefix ? Agent.chatGPT : Agent.claude
        return !app.running.isEmpty || NSWorkspace.shared.runningApplications.contains {
            codeApps.contains($0.bundleIdentifier ?? "")
        }
    }

    /// The app in use. Clicking the Dock icon makes Caps Pulse itself the front
    /// app, which must not count as leaving an agent.
    private static var lastFront = ""
    private static var frontApp: String {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        if front != Bundle.main.bundleIdentifier { lastFront = front }
        return lastFront
    }

    private var asking: [String] {
        agents.filter { $0.asking }.map { $0.agent.name }
            + TerminalAgent.all.filter { code.asking.contains($0.prefix) }.map { $0.name }
    }
    private var thinking: Bool { agents.contains { $0.thinking } || code.working }
    private var finished: [String] {
        var names = agents.filter { $0.finished }.map { $0.agent.name }
        names += TerminalAgent.all.filter { code.finished.contains($0.prefix) }.map { $0.name }
        return names
    }

    // MARK: Connections

    @objc private func checkAccess() {
        guard !checkingAccess else { return }
        checkingAccess = true
        let list = agents.map { $0.agent }
        accessQueue.async {
            let found = list.filter { Access.check($0) == .connected }.map { $0.name }
            DispatchQueue.main.async {
                self.checkingAccess = false
                self.connected = Set(found)
                for index in self.model.apps.indices where !self.model.apps[index].isOpenCode {
                    let connected = found.contains(self.model.apps[index].name)
                    if self.model.apps[index].connected != connected {
                        self.model.apps[index].connected = connected
                    }
                }
            }
        }
    }

    private func connectOpenCode() {
        let already = TerminalAgents.openCodeConnected
        let installed = !already && TerminalAgents.installOpenCodePlugin()
        refreshPanel()
        let alert = NSAlert()
        if already {
            alert.messageText = "OpenCode is connected"
            alert.informativeText = "Caps Pulse's OpenCode plugin is at "
                + "~/.config/opencode/plugins/caps-pulse.js. Quit and reopen OpenCode to load it. "
                + "Caps Pulse only receives turn, permission and form events; it never reads prompts or answers."
        } else if installed {
            alert.messageText = "OpenCode connected"
            alert.informativeText = "Caps Pulse installed its OpenCode plugin at "
                + "~/.config/opencode/plugins/caps-pulse.js. Quit and reopen OpenCode to load it. "
                + "Caps Pulse only receives turn, permission and form events; it never reads prompts or answers."
        } else {
            alert.messageText = "Couldn't connect OpenCode"
            alert.informativeText = "Caps Pulse couldn't write its OpenCode plugin at "
                + "~/.config/opencode/plugins/caps-pulse.js. Check that the file can be written, then try again."
        }
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func updateLight(instantly: Bool = false) {
        let finished = self.finished, asking = self.asking
        let now = Date()
        let active: [LightSignal: Bool] = [
            .thinking: thinking,
            .waiting: !asking.isEmpty,
            .finished: !finished.isEmpty,
        ]
        // A signal's timer starts when the underlying state begins, not when
        // the light becomes free to show it.
        for signal in LightSignal.allCases {
            if active[signal] == true {
                if signalSince[signal] == nil { signalSince[signal] = now }
            } else {
                signalSince.removeValue(forKey: signal)
            }
        }
        // An expired signal stops lighting up, but its state stays until the
        // agent moves on.
        func showing(_ signal: LightSignal) -> Bool {
            guard active[signal] == true, let since = signalSince[signal] else { return false }
            let limit = lightOptions.settings(for: signal).durationSeconds
            return limit <= 0 || now.timeIntervalSince(since) < limit
        }
        let mode = lightOptions.mode(asking: showing(.waiting), finished: showing(.finished),
                                     thinking: showing(.thinking))
        scheduleDurationCheck(active: active, now: now)
        // Turning the app on takes effect at once, without the fade.
        let fresh = Date().timeIntervalSince(turnedOnAt) < 1
        pulser.setMode(testMode ?? mode, instantly: instantly || fresh)
        var resize = false
        if model.finished != finished {
            model.finished = finished
            resize = true
        }
        if model.asking != asking {
            model.asking = asking
            resize = true
        }
        if menuIsOpen, resize {
            DispatchQueue.main.async { self.fitPanel() }     // a row came or went
        }
    }

    /// Wakes up once when the next active signal reaches its duration limit.
    /// Already expired signals are left alone so the timer can't fire in a loop.
    private func scheduleDurationCheck(active: [LightSignal: Bool], now: Date) {
        durationTimer?.invalidate()
        durationTimer = nil
        var earliest: Date?
        for signal in LightSignal.allCases where active[signal] == true {
            let limit = lightOptions.settings(for: signal).durationSeconds
            guard limit > 0, let since = signalSince[signal] else { continue }
            let deadline = since.addingTimeInterval(limit)
            guard deadline > now else { continue }
            if earliest == nil || deadline < earliest! { earliest = deadline }
        }
        guard let earliest else { return }
        let timer = Timer(timeInterval: max(0.001, earliest.timeIntervalSince(now)), target: self,
                          selector: #selector(durationEnded), userInfo: nil, repeats: false)
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        durationTimer = timer
    }

    @objc private func durationEnded() {
        durationTimer = nil
        updateLight()
    }

    // MARK: Light settings

    /// Applies a change to the settings, then saves and plays it.
    private func changeLight(_ change: (inout LightOptions) -> Void) {
        change(&lightOptions)
        commitLight()
    }

    private func commitLight() {
        lightOptions = lightOptions.normalized()
        lightOptions.save()
        pulser.setOptions(lightOptions)
        refreshPanel()
        updateLight()
    }

    // MARK: Menu

    /// The actions shared by the status menu and the settings window.
    private func makePanelActions() -> PanelActions {
        PanelActions(
            toggleOn: { [weak self] in self?.toggleOn() },
            changeShortcut: { [weak self] in self?.changeShortcut() },
            stopBlinking: { [weak self] in self?.stopBlinking() },
            test: { [weak self] in self?.test($0) },
            updateSignal: { [weak self] signal, settings in
                self?.changeLight { $0.set(settings, for: signal) }
            },
            toggleLogin: { [weak self] in self?.toggleLogin() },
            toggleDock: { [weak self] in self?.toggleDock() },
            toggleMenuBar: { [weak self] in self?.toggleMenuBar() },
            checkForUpdates: { [weak self] in
                self?.afterMenuCloses { [weak self] in self?.checkForUpdates() }
            },
            toggleAutomaticUpdates: { [weak self] in
                self?.updates?.isAutomatic.toggle()
                self?.refreshPanel()
            },
            download: { [weak self] in
                self?.afterMenuCloses { [weak self] in self?.updates?.openPage() }
            },
            setUp: { [weak self] in
                self?.afterMenuCloses { [weak self] in self?.showSetup() }
            },
            connectOpenCode: { [weak self] in
                self?.afterMenuCloses { [weak self] in self?.connectOpenCode() }
            },
            about: { [weak self] in
                self?.afterMenuCloses { [weak self] in self?.showAbout() }
            },
            quit: { [weak self] in self?.afterMenuCloses { NSApp.terminate(nil) } })
    }

    /// A real menu, so its look and behavior are the system's own. The controls
    /// are one custom item in it.
    private func setUpMenu() {
        let view = MenuHostingView(rootView: PanelView(model: model, actions: makePanelActions()))
        view.wantedTop = { [weak self] in
            (self?.statusItem.button?.window?.frame.minY).map { $0 - Self.menuGap }
        }
        view.keyPressed = { [weak self] in self?.shortcut?.handle($0) ?? false }
        panelView = view
        let item = NSMenuItem()
        item.view = view
        statusMenu.addItem(item)
        // The visible Quit row is part of the view. This one is for the keyboard.
        let quitItem = add(statusMenu, "Quit Caps Pulse", #selector(quit), key: "q")
        quitItem.isHidden = true
        quitItem.allowsKeyEquivalentWhenHidden = true
        statusMenu.delegate = self
        refreshPanel()
        fitPanel()
    }

    @objc private func openMenu() {
        statusItem.button?.performClick(nil)
        updateMenuBarIcon()         // in case the menu didn't open
    }

    /// From the Dock menu, which is still closing when the action runs.
    @objc private func showSettings() {
        if showInMenuBar {
            revealMenu()
        } else {
            showSettingsWindow()
        }
    }

    /// The panel in a window of its own, for when the menu bar icon is hidden.
    private func showSettingsWindow() {
        if let window = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let height = min(908, max(200, visible.height - 40))
        let panel = SettingsPanel(model: model, actions: makePanelActions(), height: height)
        let host = MenuHostingView(rootView: panel)
        host.safeAreaRegions = []
        host.keyPressed = { [weak self] in self?.shortcut?.handle($0) ?? false }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 372, height: height),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.contentView = host
        window.title = "Caps Pulse Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        var frame = window.frame
        frame.origin.x = min(max(visible.midX - frame.width / 2, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(visible.midY - frame.height / 2, visible.minY), visible.maxY - frame.height)
        window.setFrame(frame, display: false)
        settingsHost = host
        settingsWindow = window
        refreshPanel()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// The open menu hangs from the icon, so the icon stays until it closes.
    /// A hidden status item can stay parked off screen, so showing the icon
    /// again replaces it with a fresh one.
    @objc private func updateMenuBarIcon() {
        let show = showInMenuBar || menuIsOpen
        if show && !statusItem.isVisible {
            makeStatusItem()
        } else {
            statusItem.isVisible = show
        }
    }

    private func fitPanel() {
        guard let view = panelView else { return }
        view.layoutSubtreeIfNeeded()
        let size = view.fittingSize
        if view.frame.size != size { view.setFrameSize(size) }
    }

    private func refreshPanel() {
        model.turnedOn = turnedOn
        model.shortcut = shortcut?.combo.text ?? ""
        model.shortcutWorks = shortcut?.isWorking ?? false
        model.recording = shortcut?.isRecording ?? false
        var apps = agents.map { tracker in
            AppRow(name: tracker.agent.name,
                   icon: tracker.agent.location.map { NSWorkspace.shared.icon(forFile: $0.path) },
                   connected: connected.contains(tracker.agent.name))
        }
        if TerminalAgents.openCodeInstalled {
            let bundle = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "ai.opencode.desktop")
            apps.append(AppRow(name: "OpenCode",
                               icon: bundle.map { NSWorkspace.shared.icon(forFile: $0.path) },
                               connected: TerminalAgents.openCodeConnected,
                               isOpenCode: true))
        }
        model.apps = apps
        model.launchAtLogin = SMAppService.mainApp.status == .enabled
        model.showInDock = showInDock
        model.showInMenuBar = showInMenuBar
        model.lightOptions = lightOptions
        model.automaticUpdates = updates?.isAutomatic ?? true
        model.newVersion = updates?.available
    }

    private func afterMenuCloses(_ action: @escaping @MainActor () -> Void) {
        statusMenu.cancelTrackingWithoutAnimation()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { action() }
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === statusMenu {
            menuIsOpen = true
            checkAccess()
            let timer = Timer(timeInterval: 2, target: self, selector: #selector(checkAccess),
                              userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)       // the open menu holds up the usual mode
            accessTimer?.invalidate()
            accessTimer = timer
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === statusMenu {
            menuIsOpen = false
            accessTimer?.invalidate()
            accessTimer = nil
            shortcut?.cancel()
            perform(#selector(updateMenuBarIcon), with: nil, afterDelay: 0)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === statusMenu {
            refreshPanel()
            fitPanel()
            return
        }
        // The short menus of the Dock icon and the app itself.
        menu.removeAllItems()
        add(menu, "Show Settings…", #selector(showSettings))
        menu.addItem(.separator())
        add(menu, "Check for Updates…", #selector(checkForUpdates))
        add(menu, "About Caps Pulse", #selector(showAbout))
        add(menu, "Connect Apps…", #selector(showSetup))
        menu.addItem(.separator())
        add(menu, turnedOn ? "Turn Off" : "Turn On", #selector(toggleOn))
        menu.addItem(.separator())
        add(menu, "Quit Caps Pulse", #selector(quit), key: "q")
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector,
                     key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
        return item
    }

    // MARK: Choices

    /// Off means fully off: Claude is no longer checked and the light is left alone.
    @objc private func toggleOn() {
        // With the list open, one key press can arrive twice.
        guard Date().timeIntervalSince(lastToggle) > 0.3 else { return }
        lastToggle = Date()
        turnedOn.toggle()
        UserDefaults.standard.set(turnedOn, forKey: "turnedOn")
        statusItem.button?.appearsDisabled = !turnedOn
        agents.forEach { $0.reset() }
        code = TerminalAgents.Status()
        if turnedOn { watchQueue.async { TerminalAgents.clearAllWaiting() } }
        testMode = nil
        testNumber += 1
        testTimer?.invalidate()
        durationTimer?.invalidate()
        durationTimer = nil
        signalSince.removeAll()
        model.testing = false
        model.testingSignal = nil
        turnedOnAt = turnedOn ? Date() : .distantPast
        updateLight(instantly: true)
        refreshPanel()
    }

    private func changeShortcut() {
        guard let shortcut = shortcut else { return }
        if shortcut.isRecording {
            shortcut.cancel()
            return
        }
        shortcut.record { [weak self] in
            self?.refreshPanel()
            self?.fitPanel()
        }
        let host: NSView?
        if panelView?.window?.isVisible == true {
            host = panelView
        } else if settingsHost?.window?.isVisible == true {
            host = settingsHost
        } else {
            host = panelView
        }
        host?.window?.makeFirstResponder(host)
        refreshPanel()
    }

    @objc private func toggleDock() {
        showInDock.toggle()
        UserDefaults.standard.set(showInDock, forKey: "showInDock")
        NSApp.setActivationPolicy(showInDock ? .regular : .accessory)
        refreshPanel()
    }

    private func toggleMenuBar() {
        showInMenuBar.toggle()
        UserDefaults.standard.set(showInMenuBar, forKey: "showInMenuBar")
        updateMenuBarIcon()
        refreshPanel()
        fitPanel()                  // a line of help came or went
    }

    @objc private func checkForUpdates() {
        guard let updates = updates, !askingForUpdates else { return }
        askingForUpdates = true
        Task {
            updateAnswer = await updates.check()
            // Not from here: an open window would hold up the main queue, and the
            // light would stop updating.
            perform(#selector(showUpdateAnswer), with: nil, afterDelay: 0, inModes: [.common])
        }
    }

    /// For an update that the daily check found.
    private func announce(_ version: String) {
        guard !askingForUpdates else { return }
        askingForUpdates = true
        updateCameByItself = true
        updateAnswer = .newer(version)
        // Waits until the menu is closed.
        perform(#selector(showUpdateAnswer), with: nil, afterDelay: 0, inModes: [.default])
    }

    @objc private func showUpdateAnswer() {
        let byItself = updateCameByItself
        updateCameByItself = false
        defer { askingForUpdates = false }
        guard let updates = updates, let answer = updateAnswer else { return }
        updateAnswer = nil
        let alert = NSAlert()
        switch answer {
        case .newer(let version):
            updates.markAnnounced(version)
            alert.messageText = "A new version is available!"
            alert.informativeText = "Caps Pulse \(version) is out! Your current version is: \(Updates.present)."
            alert.addButton(withTitle: "Download")
            alert.addButton(withTitle: "Later").keyEquivalent = "\u{1b}"      // Escape
            alert.addButton(withTitle: "What’s New?")
        case .upToDate:
            alert.messageText = "You’re up to date!"
            alert.informativeText = "Caps Pulse \(Updates.present) is currently the newest version available."
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "What’s New?")
        case .failed:
            alert.messageText = "Couldn’t check for updates"
            alert.informativeText = "Check your internet connection, then try again."
            alert.addButton(withTitle: "OK")
        }
        if byItself {
            // In sight, but without taking the keyboard from what you are typing.
            alert.window.level = .floating
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        let choice = alert.runModal()
        switch (answer, choice) {
        case (.newer, .alertFirstButtonReturn): updates.openPage()
        case (.newer, .alertThirdButtonReturn), (.upToDate, .alertSecondButtonReturn): showWhatsNew()
        default: break
        }
    }

    private func showWhatsNew() {
        guard let release = updates?.latest else { return }
        whatsNewWindow?.close()
        let window = NSWindow.plain("What’s New?", WhatsNewView(
            release: release,
            viewChangelog: { [weak self] in self?.updates?.openChangelog() },
            download: { [weak self] in
                self?.whatsNewWindow?.close()
                self?.updates?.openPage()
            },
            done: { [weak self] in self?.whatsNewWindow?.close() }))
        whatsNewWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func showUpdate() {
        refreshPanel()
        if menuIsOpen { DispatchQueue.main.async { self.fitPanel() } }
    }

    @objc private func stopBlinking() {
        agents.forEach { $0.markSeen() }
        code.finished = []
        code.asking = []
        watchQueue.async { TerminalAgents.clearAllWaiting() }
        updateLight()
    }

    @objc private func moveRing() {
        model.testProgress = min(Date().timeIntervalSince(testStarted) / currentTestLength, 1)
    }

    private func test(_ mode: Pulser.Mode) {
        testNumber += 1                 // a newer test replaces an older one
        let number = testNumber
        let limit = mode.signal.map { lightOptions.settings(for: $0).durationSeconds } ?? 0
        let length = limit > 0 ? limit : Self.previewLength
        currentTestLength = length
        testMode = mode
        testStarted = Date()
        model.testProgress = 0
        model.testing = true
        model.testingSignal = mode.signal
        testTimer?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 30, target: self, selector: #selector(moveRing),
                          userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)       // also runs while the menu is open
        testTimer = timer
        updateLight()
        DispatchQueue.main.asyncAfter(deadline: .now() + length) {
            guard number == self.testNumber else { return }
            self.testMode = nil
            self.testTimer?.invalidate()
            self.model.testProgress = 1
            self.model.testing = false
            self.model.testingSignal = nil
            self.updateLight()
        }
    }

    @objc private func allowAccess() {
        AgentWatcher.askForAccess()
        if let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func toggleLogin() {
        let app = SMAppService.mainApp
        if app.status == .enabled {
            do { try app.unregister() } catch { askForLoginItem() }
        } else {
            do { try app.register() } catch {
                // macOS can hold on to an older copy of the app. Removing that
                // takes it a moment.
                try? app.unregister()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    do { try app.register() } catch { self.askForLoginItem() }
                    self.refreshPanel()
                }
            }
        }
        refreshPanel()
    }

    /// For when macOS leaves this choice to System Settings.
    private func askForLoginItem() {
        statusMenu.cancelTrackingWithoutAnimation()
        // Not from the main queue, which an open window would hold up.
        perform(#selector(showLoginHelp), with: nil, afterDelay: 0.05, inModes: [.common])
    }

    @objc private func showLoginHelp() {
        let alert = NSAlert()
        alert.messageText = "Change this in System Settings"
        alert.informativeText = "macOS didn’t let Caps Pulse change this itself. In Login Items, "
            + "add Caps Pulse to the Open at Login list with +, or remove it with −."
        alert.addButton(withTitle: "Open Login Items")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
    }

    @objc private func showSetup() {
        setupWindow?.close()
        let window = NSWindow.plain("Connect Apps", SetupView(
            openSettings: { [weak self] in self?.allowAccess() },
            done: { [weak self] in self?.setupWindow?.close() }))
        window.delegate = self
        setupWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Closing the settings window drops its view; closing the setup window also
    /// ends the checks it makes while open.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === settingsWindow {
            shortcut?.cancel()
            settingsHost = nil
            settingsWindow = nil
            return
        }
        guard window === setupWindow else { return }
        window.contentView = nil
        setupWindow = nil
        checkAccess()
    }

    @objc private func showAbout() {
        let window = aboutWindow ?? AboutView.makeWindow()
        aboutWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
