// App/catalog updates, agent lifecycle, and background status.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension Model {
    func refreshEvents() {
        Task {
            do { showEvents(try await AgentState.loadAsync()) }
            catch { settingsError = "Agent state could not be read: \(error.localizedDescription)" }
        }
    }

    func showEvents(_ state: AgentState) {
        events = state.events.reversed()
        keptLines = KeptLine.all(settings: settings, state: state)
        if updateLine.isEmpty { updateLine = state.updateSummary }
        lastLook = state.lastLook
        waitingCatalog = state.waiting
        waitingModules = state.waitingModules
        waitingPlugins = state.waitingPlugins
        waitingPluginsNotes = state.availablePluginsNotes
        waitingPlugins = state.waitingPlugins
        waitingNotes = state.availableNotes
        waitingModulesNotes = state.availableModulesNotes
        waitingPluginsNotes = state.availablePluginsNotes
    }

    func keptLine(_ hit: Hit) -> KeptLine? { keptLines.first { $0.key == hit.key } }
    var toReview: [KeptLine] { keptLines.filter(\.needsUser) }

    func setBatteryIcon(_ icon: String) {
        mutateSettings({ $0.batteryIcon = icon }) {
            DistributedNotificationCenter.default().postNotificationName(Self.settingsNotification, object: nil,
                                                                         deliverImmediately: true)
        }
    }

    func setPadBattery(_ on: Bool) {
        mutateSettings({ $0.padBattery = on }) {
            DistributedNotificationCenter.default().postNotificationName(Self.settingsNotification, object: nil,
                                                                         deliverImmediately: true)
        }
    }

    func setAgent(_ on: Bool) {
        if on, let me = Bundle.main.executablePath {
            do {
                try LaunchAgent.enable(executable: me)
                MenuBarAgent.shared?.setMenuBarEnabled(true)
                logEvent("Menu bar agent enabled.")
            } catch {
                logEvent("Could not enable the menu bar agent: \(error.localizedDescription)")
            }
        } else {
            LaunchAgent.disable()
            MenuBarAgent.shared?.setMenuBarEnabled(false)
            logEvent("Menu bar agent disabled.")
        }
        agentOn = LaunchAgent.enabled
    }

    enum UpdateMode: String, CaseIterable, Identifiable {
        case automatic, ask, off
        var id: String { rawValue }
        var label: String {
            switch self {
            case .automatic: return "Automatic"
            case .ask: return "Ask first"
            case .off: return "Off"
            }
        }
    }

    var updateMode: UpdateMode {
        if settings.updatesOff { return .off }
        return settings.askFirst || settings.modulesAskFirst ? .ask : .automatic
    }

    func setUpdateMode(_ mode: UpdateMode) {
        mutateSettings({
            $0.updates = mode != .off
            $0.modulesUpdates = mode != .off
            $0.appUpdates = mode != .off
            $0.askFirst = mode == .ask
            $0.modulesAskFirst = mode == .ask
        }) {
            if mode == .off {
                self.appOffer = nil
                self.appReady = nil
            } else {
                self.lookForApp()
            }
        }
    }

    var updateChoicesAgree: Bool {
        let mode = updateMode
        return settings.updates == (mode != .off) && settings.modulesUpdates == (mode != .off)
            && settings.appUpdates == (mode != .off)
            && settings.askFirst == (mode == .ask) && settings.modulesAskFirst == (mode == .ask)
    }

    var waitingParts: [String] {
        (appOffer.map { ["MacGameFix \($0.version)"] } ?? [])
            + (waitingCatalog != nil ? ["new fixes"] : []) + (waitingModules != nil ? ["new Wine modules"] : [])
            + (waitingPlugins != nil ? ["new NotProton plugins"] : [])
    }

    var hasBanner: Bool { !waitingParts.isEmpty }

    var whatsNew: [String] {
        (appOffer == nil ? [] : Notes.highlights(appOffer?.notes))
            + (waitingCatalog == nil ? [] : Notes.highlights(waitingNotes))
            + (waitingModules == nil ? [] : Notes.highlights(waitingModulesNotes))
            + (waitingPlugins == nil ? [] : Notes.highlights(waitingPluginsNotes))
    }

    var catalogLines: String {
        "Fixes: \(UpdateWords.catalog(catalogVersion))\nWine modules: \(UpdateWords.catalog(modulesVersion))\nNotProton plugins: \(UpdateWords.catalog(pluginsVersion))"
    }

    var noticeStep: UpdateWords.Step {
        UpdateWords.step(catalogsWait: waitingCatalog != nil || waitingModules != nil || waitingPlugins != nil,
                         appReady: appReady != nil, appCannot: appCannot != nil)
    }
    var noticeLine: String { UpdateWords.notice(noticeStep, parts: waitingParts, ready: appReady?.version) }

    var looksEvery: String { updateMode == .off ? "never" : settings.updateWords }

    var updateIntervals: [Int] {
        let now = max(10, settings.updateMinutes)
        return (AutoSettings.intervals + (AutoSettings.intervals.contains(now) ? [] : [now])).sorted()
    }

    func setUpdateMinutes(_ minutes: Int) {
        mutateSettings { $0.updateMinutes = minutes }
        objectWillChange.send()
    }

    func updateNow() {
        guard !busy else { return }
        busy = true
        status = "Looking for updates…"
        logEvent("Checking for updates…")
        Task {
            var taken: [String] = [], failed: [String] = []
            for kind in CatalogKind.allCases {
                do {
                    let line = try await Updater.update(kind)
                    let checkedAt = Date()
                    try await AgentState.updateAsync {
                        $0.noteCatalogCheck(kind, at: checkedAt, line: line, version: 0)
                    }
                    if line.hasPrefix("New") { taken.append(line) }
                } catch {
                    failed.append("The \(kind.noun) could not be updated: \(error.localizedDescription).")
                }
            }
            loadCatalog()
            refreshEvents()
            // A plugins catalog just taken: the section says what it brings, and the next pass puts it in.
            refreshNotProtonPlugins()
            await askForApp(force: true)
            busy = false
            if let offer = appOffer {
                taken.append("MacGameFix \(offer.version) is available.")
                if appCannot == nil && appReady == nil { downloadApp() }
            }
            let results = taken + failed
            updateLine = results.isEmpty ? "Everything is up to date." : results.joined(separator: " ")
            status = updateLine
            logEvent("Updates: \(updateLine)")
            scan()
            scanEngine()
        }
    }

    func lookForApp(force: Bool = false) {
        guard force || settings.appUpdates else { return }
        Task {
            do {
                let state = try await AgentState.loadAsync()
                guard force || settings.appUpdates else { return }
                if !state.availableApp.isEmpty, state.waitingApp == nil {
                    try await AgentState.updateAsync { current in
                        if current.waitingApp == nil { current.note(app: nil, at: current.lastAppCheck) }
                    }
                }
                guard force || state.waitingApp != nil
                        || Date().timeIntervalSince(state.lastAppCheck) > settings.updateEvery else { return }
                await askForApp(force: force)
                if updateMode == .automatic, appOffer != nil, appCannot == nil, appReady == nil { downloadApp() }
            } catch {
                settingsError = "Agent state could not be accessed: \(error.localizedDescription)"
            }
        }
    }

    func askForApp(force: Bool) async {
        guard !appLooking else { return }
        appLooking = true
        do {
            let offer = try await AppUpdate.check()
            let checkedAt = Date()
            let state = try await AgentState.updateAsync { $0.note(app: offer, at: checkedAt) }
            lastLook = state.lastLook
            if offer != appOffer { appReady = nil }
            appOffer = offer
        } catch {
            if force { appError = "MacGameFix could not ask for a newer version: \(error.localizedDescription)." }
            else { NSLog("MacGameFix update check failed: %@", error.localizedDescription) }
            logEvent("App update check failed: \(error.localizedDescription)")
        }
        appLooking = false
    }

    func downloadApp() {
        guard let offer = appOffer, !appWorking else { return }
        appWorking = true
        appError = ""
        Task {
            do {
                appReady = try await AppUpdate.prepare(offer)
            } catch {
                appError = appProblem(error, offer.version)
                logEvent(appError)
            }
            appWorking = false
        }
    }

    func installAppAndRelaunch() {
        guard let ready = appReady, !busy else { return }
        do {
            try AppUpdate.install(ready)
        } catch {
            appReady = nil
            appError = appProblem(error, ready.version)
            logEvent(appError)
            return
        }
        AppUpdate.relaunch()
    }

    func appProblem(_ error: Error, _ version: String) -> String {
        if case AppUpdate.Failure.place(let why) = error { return why }
        return "MacGameFix \(version) was not installed: \(error.localizedDescription)."
    }
}
