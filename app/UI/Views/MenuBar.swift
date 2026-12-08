// MacGameFix in the menu bar: the agent with a face. The LaunchAgent starts
// this binary with --agent at login; that process keeps the marked fixes
// applied (Automation.swift) and shows, from a menu bar item, a summary of
// them: how many are in place or to review. Which games,
// and why, is in the window. The window stays its own process of the
// same app, opened from the menu, so closing it never stops the agent.
// Beside the raccoon it also shows the battery of a connected controller,
// the lowest of them, and the menu lists each one.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

@MainActor
final class MenuBarAgent: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    static weak var shared: MenuBarAgent?

    private let showWindowOnLaunch: Bool
    private let reviewOnLaunch: Bool
    private var mainWindow: NSWindow?
    private var item: NSStatusItem?
    private var timer: Timer?
    private var batteryTimer: Timer?
    private var termSource: DispatchSourceSignal?
    private(set) var looking = false
    private(set) var quitWaiting = false
    private var lastLook: Date?
    private let startedAt = Date()
    private let bundleFD: Int32 = open(Bundle.main.bundleURL.path, O_RDONLY | O_CLOEXEC)
    var onTerminateReplyForTesting: (() -> Void)?

    init(showWindowOnLaunch: Bool = false, reviewOnLaunch: Bool = false) {
        self.showWindowOnLaunch = showWindowOnLaunch
        self.reviewOnLaunch = reviewOnLaunch
        super.init()
    }

    /// Launches the single-process MacGameFix app. When `showWindow` is false
    /// (`--agent` at login), stays `.accessory` with only the menu bar item until
    /// the user opens the window; when true, opens the window as `.regular`.
    static func runApp(showWindow: Bool, review: Bool) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(showWindow ? .regular : .accessory)
        let delegate = MenuBarAgent(showWindowOnLaunch: showWindow, reviewOnLaunch: review)
        app.delegate = delegate
        app.run()
        exit(0)
    }

    deinit {
        if bundleFD >= 0 { close(bundleFD) }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        NSApp.setActivationPolicy(showWindowOnLaunch ? .regular : .accessory)
        installMainMenu()
        AppLifetime.listenForPeerQuit(processStartedAt: startedAt)
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
        source.resume()
        termSource = source
        AWDL.start()
        BackgroundLimit.startFrontmostTracking()
        Notifier.start()

        DistributedNotificationCenter.default().addObserver(forName: Model.seenNotification, object: nil,
                                                            queue: .main) { _ in
            MainActor.assumeIsolated { self.refreshIcon() }
        }
        DistributedNotificationCenter.default().addObserver(forName: Model.settingsNotification, object: nil,
                                                            queue: .main) { _ in
            MainActor.assumeIsolated { self.batterySetting() }
        }
        DistributedNotificationCenter.default().addObserver(forName: AppLifetime.openWindowNotification, object: nil,
                                                            queue: .main) { note in
            let review = (note.userInfo?["review"] as? Bool) == true
            MainActor.assumeIsolated { self.openWindow(review: review) }
        }

        if LaunchAgent.enabled || !showWindowOnLaunch {
            setMenuBarEnabled(true)
        }
        if showWindowOnLaunch {
            openWindow(review: reviewOnLaunch)
        }
    }

    func setMenuBarEnabled(_ on: Bool) {
        if on {
            guard item == nil else { return }
            let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.delegate = self
            statusItem.menu = menu
            self.item = statusItem
            refreshIcon()
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 120, repeats: true) { _ in
                    MainActor.assumeIsolated { self.look() }
                }
            }
            batterySetting()
            look()
        } else {
            timer?.invalidate()
            timer = nil
            batteryTimer?.invalidate()
            batteryTimer = nil
            PadBattery.stop()
            if let existing = item {
                NSStatusBar.system.removeStatusItem(existing)
                item = nil
            }
            if mainWindow == nil {
                NSApp.terminate(nil)
            }
        }
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu(title: "MacGameFix")
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettingsFromMenu), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Hide MacGameFix", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""))
        appMenu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit MacGameFix", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        appMenu.addItem(quitItem)
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu

        let windowItem = NSMenuItem()
        mainMenu.addItem(windowItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    @objc private func openSettingsFromMenu() {
        openWindow()
        NotificationCenter.default.post(name: .mgfOpenSettings, object: nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        mainWindow = nil
        if item != nil {
            // Keep running cleanly in the menu bar with 0 Dock icons.
            NSApp.setActivationPolicy(.accessory)
        } else {
            NSApp.terminate(nil)
        }
    }

    /// A pad's battery beside the raccoon, while the setting says so: on
    /// connecting and leaving, and every minute. Off, the controllers are not
    /// asked at all.
    private func batterySetting() {
        if AutoSettings.load().padBattery {
            PadBattery.start { MainActor.assumeIsolated { self.refreshIcon() } }
            if batteryTimer == nil {
                batteryTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
                    MainActor.assumeIsolated {
                        PadBattery.refresh()
                        self.refreshIcon()
                    }
                }
            }
        } else {
            batteryTimer?.invalidate()
            batteryTimer = nil
            PadBattery.stop()
        }
        refreshIcon()
    }

    /// Opening the app while the agent runs lands here: the window opens.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openWindow()
        return false
    }

    /// A pass of the agent. `everything` looks at every marked game even when
    /// Steam has not changed it; `updates` asks now for everything the releases
    /// bring, takes the newer catalogs, and says in one notification how it stands.
    func look(everything: Bool = false, updates: Bool = false) {
        runPass {
            let events = await Agent.pass(notify: true, everything: everything, updateNow: updates, modulesNow: updates,
                                          appNow: updates)
            for e in events { print("\(e.date) \(e.game): \(e.message)") }
            if updates { Notifier.post(AgentEvent(date: Date(), game: "", message: AgentState.load().updateSummary, failed: false)) }
        }
    }

    func performPassForTesting(_ work: @escaping @MainActor () async -> Void) {
        runPass(work)
    }

    private func runPass(_ work: @escaping @MainActor () async -> Void) {
        guard !looking, !quitWaiting else { return }
        looking = true
        Task {
            await work()
            lastLook = Date()
            looking = false
            if !quitWaiting { refreshIcon() }
            completePendingTerminationIfIdle()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        timer?.invalidate()
        timer = nil
        batteryTimer?.invalidate()
        batteryTimer = nil
        PadBattery.stop()
        BackgroundLimit.stopFrontmostTracking()
        guard waitingForWork else {
            stopListeningForTermination()
            return .terminateNow
        }
        quitWaiting = true
        InstallLock.notifyWhenReleasedInProcess { [weak self] in
            Task { @MainActor in self?.completePendingTerminationIfIdle() }
        }
        return .terminateLater
    }

    private var waitingForWork: Bool { looking || InstallLock.isHeldInProcess || WindowApp.busy }

    func notifyWindowIdle() {
        completePendingTerminationIfIdle()
    }

    private func stopListeningForTermination() {
        termSource?.cancel()
        termSource = nil
    }

    private func completePendingTerminationIfIdle() {
        guard quitWaiting, !waitingForWork else { return }
        quitWaiting = false
        stopListeningForTermination()
        if let reply = onTerminateReplyForTesting {
            onTerminateReplyForTesting = nil
            reply()
        } else {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    /// The raccoon, with a dot while something the agent did asks for a look
    /// and the window has not been opened since.
    private func refreshIcon() {
        let settings = AutoSettings.load()
        let news = AgentState.load().news(since: settings.seen)
        let lowest = batteryTimer == nil ? nil : PadBattery.readings().min { $0.level < $1.level }
        // The battery's icon as the settings say; with no pad, the gamepad stays
        // if it was chosen and anything else shows the raccoon, so the item is there.
        switch (settings.padBattery ? settings.batteryIcon : "raccoon", lowest) {
        case ("gamepad", let pad):
            item?.button?.image = RaccoonIcon.gamepad(dot: news)
            item?.button?.title = pad.map { " \($0.level)%" } ?? ""
        case ("none", let pad?):
            item?.button?.image = nil
            item?.button?.title = (news ? "• " : "") + "\(pad.level)%"
        case (_, let pad):
            item?.button?.image = RaccoonIcon.image(dot: news, pad: pad != nil)
            item?.button?.title = pad.map { " \($0.level)%" } ?? ""
        }
        item?.button?.imagePosition = .imageLeading
        item?.button?.setAccessibilityLabel((news ? "MacGameFix: something new to look at" : "MacGameFix")
            + (lowest.map { ", \($0.name) battery \($0.level) percent" } ?? ""))
    }

    // MARK: The menu, built fresh each time it opens

    /// A summary, however many games are marked: how many are in place, to
    /// review, waiting for a recipe for a new game build, or waiting for a first
    /// look. The games themselves are in the window.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let state = AgentState.load()
        let lines = KeptLine.all(settings: .load(), state: state)

        menu.addItem(note("MacGameFix", bold: true))
        // A newer MacGameFix the agent found: the window is where it is installed.
        if let version = state.waitingApp {
            menu.addItem(action("Update to MacGameFix \(version)…", #selector(openWindowItem)))
        }
        if lines.isEmpty {
            menu.addItem(note("No game is marked “Keep it applied”."))
        } else {
            menu.addItem(note(lines.count == 1 ? "Keeping 1 fix applied" : "Keeping \(lines.count) fixes applied"))
            for group in KeptLine.summary(lines) {
                let row = group.condition == .review
                    ? action(group.text + "…", #selector(openReview))
                    : note(group.text)
                row.image = NSImage(systemSymbolName: group.symbol, accessibilityDescription: nil)
                row.indentationLevel = 1
                menu.addItem(row)
            }
        }
        if batteryTimer != nil { PadBattery.refresh() }
        let pads = batteryTimer == nil ? [] : PadBattery.readings()
        if !pads.isEmpty {
            menu.addItem(.separator())
            for pad in pads {
                let row = note("\(pad.name): \(pad.level)%" + (pad.state.isEmpty ? "" : ", \(pad.state)"))
                row.image = NSImage(systemSymbolName: pad.symbol, accessibilityDescription: nil)
                menu.addItem(row)
            }
            refreshIcon()
            menu.addItem(.separator())
        }
        if looking {
            menu.addItem(note("Looking at the games…"))
        } else if let lastLook {
            menu.addItem(note("Last look: " + lastLook.formatted(date: .omitted, time: .shortened)))
        }

        menu.addItem(.separator())
        // One line and one command for everything the releases bring. Asked first, the
        // catalogs the agent verified wait for the command; a new MacGameFix waits for
        // the window, above.
        menu.addItem(note(state.updateSummary))
        let lookNow = action("Look at the Games Now", #selector(lookNow))
        let check = action(state.waiting != nil || state.waitingModules != nil ? "Install the Update" : "Check for Updates",
                           #selector(checkNow))
        lookNow.isEnabled = !looking && !lines.isEmpty
        check.isEnabled = !looking
        menu.addItem(lookNow)
        menu.addItem(check)
        menu.addItem(action("Open MacGameFix…", #selector(openWindowItem)))
        menu.addItem(.separator())
        menu.addItem(action("Quit MacGameFix", #selector(quit)))
    }

    private func note(_ text: String, bold: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        if bold {
            item.attributedTitle = NSAttributedString(string: text,
                                                      attributes: [.font: NSFont.menuFont(ofSize: 0).withBold()])
        }
        item.isEnabled = false
        return item
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    @objc private func lookNow() { look(everything: true) }
    @objc private func checkNow() { look(updates: true) }
    @objc private func openWindowItem() { openWindow() }
    @objc private func openReview() { openWindow(review: true) }
    /// Quitting from the menu bar quits the app: the window, its own process of
    /// this bundle, is asked to quit too (one that is installing finishes first).
    @objc func quit() {
        AppLifetime.quitPeers()
        NSApp.terminate(nil)
    }

    static func resolveBundleURL(bundleFD: Int32,
                                 bundleURL: URL = Bundle.main.bundleURL,
                                 fallbackCandidates: [URL]? = nil) -> URL {
        let fm = FileManager.default
        func isValidBundle(_ url: URL) -> Bool {
            !url.path.contains("/.Trash/")
                && fm.isExecutableFile(atPath: url.appendingPathComponent("Contents/MacOS/MacGameFix").path)
        }
        if bundleFD >= 0 {
            var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            if fcntl(bundleFD, F_GETPATH, &buf) == 0 {
                let movedURL = URL(fileURLWithPath: String(cString: buf), isDirectory: true)
                if isValidBundle(movedURL) { return movedURL }
            }
        }
        if isValidBundle(bundleURL) { return bundleURL }
        let defaults: [URL] = [
            URL(fileURLWithPath: "/Applications/MacGameFix.app", isDirectory: true),
            Paths.home.appendingPathComponent("Applications/MacGameFix.app", isDirectory: true),
        ] + (NSWorkspace.shared.urlForApplication(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "io.github.macgamefix")
            .map { [$0] } ?? [])
        for candidate in fallbackCandidates ?? defaults where isValidBundle(candidate) {
            return candidate
        }
        return bundleURL
    }

    /// Opens or focuses the single in-process MacGameFix window and switches the
    /// activation policy to `.regular` (one Dock icon, one Activity Monitor process).
    func openWindow(review: Bool = false) {
        NSApp.setActivationPolicy(.regular)
        if let existing = mainWindow {
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            if review {
                NotificationCenter.default.post(name: .mgfOpenReview, object: nil)
            }
            return
        }
        let host = NSHostingController(rootView: ContentView())
        let window = NSWindow(contentViewController: host)
        window.title = "MacGameFix"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 1080, height: 760))
        window.contentMinSize = NSSize(width: 900, height: 540)
        window.isReleasedWhenClosed = false
        window.delegate = self
        if !window.setFrameUsingName("MacGameFixMainWindow") {
            window.center()
        }
        window.setFrameAutosaveName("MacGameFixMainWindow")
        mainWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if review {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .mgfOpenReview, object: nil)
            }
        }
    }
}

/// Monochromatic template icon derived from AppIcon (app/MenuBarIcon*.png).
/// A dot by the top-right corner says there is something new to look at, and a
/// gamepad beside it that the percentage after it is a controller's battery.
enum RaccoonIcon {
    private static let baseImage: NSImage? = {
        guard let image = Bundle.main.image(forResource: "MenuBarIcon") else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        return image
    }()

    static func image(dot: Bool, pad: Bool = false) -> NSImage {
        let raccoon = image(dot: dot)
        guard pad, let symbol = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)) else { return raccoon }
        let gap: CGFloat = 4, size = symbol.size
        let image = NSImage(size: NSSize(width: 18 + gap + size.width, height: 18), flipped: false) { _ in
            raccoon.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
            symbol.draw(in: NSRect(x: 18 + gap, y: (18 - size.height) / 2, width: size.width, height: size.height))
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The gamepad alone, with the dot by its top corner when something is new.
    static func gamepad(dot: Bool) -> NSImage {
        guard let symbol = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)) else {
            return image(dot: dot)
        }
        let size = symbol.size
        let image = NSImage(size: NSSize(width: size.width + (dot ? 4 : 0), height: 18), flipped: false) { _ in
            symbol.draw(in: NSRect(x: 0, y: (18 - size.height) / 2, width: size.width, height: size.height))
            if dot {
                NSColor.black.setFill()
                NSBezierPath(ovalIn: NSRect(x: size.width - 1, y: 12, width: 5, height: 5)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func image(dot: Bool) -> NSImage {
        let base = baseImage
            ?? NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: 18, height: 18))
        guard dot else { return base }
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            base.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
            if let ctx = NSGraphicsContext.current?.cgContext {
                ctx.setBlendMode(.destinationOut)
                ctx.setFillColor(NSColor.black.cgColor)
                ctx.fillEllipse(in: CGRect(x: 12.2, y: 12.2, width: 5.6, height: 5.6))
                ctx.setBlendMode(.normal)
                ctx.setFillColor(NSColor.black.cgColor)
                ctx.fillEllipse(in: CGRect(x: 13.2, y: 13.2, width: 3.6, height: 3.6))
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

private extension NSFont {
    func withBold() -> NSFont { NSFontManager.shared.convert(self, toHaveTrait: .boldFontMask) }
}
