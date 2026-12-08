// MacGameFix in the background: an agent that keeps the fixes the user marked
// applied, a catalog of fixes that updates itself from the releases, and a
// report the user can send when a fix does not take.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import UserNotifications

// MARK: - What the agent remembers

struct AgentEvent: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var game: String
    var message: String
    var failed: Bool
    /// GitHub's new-issue page, filled in, for a failure.
    var report: String?

    /// Something the user would want to look at: new fixes, or a failure.
    var asksForALook: Bool { failed || game.isEmpty }
}

struct GameMemory: Codable {
    var build = ""
    var catalog = 0
    var checked = Date.distantPast
    var state = ""

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        build = try c.decodeIfPresent(String.self, forKey: .build) ?? ""
        catalog = try c.decodeIfPresent(Int.self, forKey: .catalog) ?? 0
        checked = try c.decodeIfPresent(Date.self, forKey: .checked) ?? .distantPast
        state = try c.decodeIfPresent(String.self, forKey: .state) ?? ""
    }
}

struct AgentState: Codable {
    var games: [String: GameMemory] = [:]
    var events: [AgentEvent] = []
    var lastUpdateCheck = Date.distantPast
    var lastUpdate = ""
    /// A newer, verified catalog the user was asked about and has not installed; 0 for none.
    var available = 0
    /// The same three for the Wine modules' catalog.
    var lastModulesCheck = Date.distantPast
    var lastModulesUpdate = ""
    var availableModules = 0
    /// And for the NotProton plugins' catalog.
    var lastPluginsCheck = Date.distantPast
    var lastPluginsUpdate = ""
    var availablePlugins = 0
    /// The same for the app itself: when the releases were last asked, what was said,
    /// and the newer MacGameFix found, with its release's page; "" for none.
    var lastAppCheck = Date.distantPast
    var lastApp = ""
    var availableApp = ""
    var availableAppPage = ""
    /// What each thing that waits brings, as its publisher wrote it (Notes): the two
    /// catalogs asked about first, and the newer MacGameFix.
    var availableNotes = ""
    var availableModulesNotes = ""
    var availablePluginsNotes = ""
    var availableAppNotes = ""
    /// The CrossOver folders the agent has seen, to tell a new NotProton runner
    /// from one the user simply never chose; and what it last said of each.
    var engineSeen: [String]?
    var engineNoted: [String: String] = [:]
    /// The catalog of fixes whose games on this Mac were last looked at (Agent.noteGames),
    /// and the fixes it had, by name: nil until the first look, which only learns them.
    var gamesCatalog = 0
    var fixesKnown: [String]?

    init() {}

    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        games = try c.decodeOrDefault(.games, games)
        events = try c.decodeOrDefault(.events, events)
        lastUpdateCheck = try c.decodeOrDefault(.lastUpdateCheck, lastUpdateCheck)
        lastUpdate = try c.decodeOrDefault(.lastUpdate, lastUpdate)
        available = try c.decodeOrDefault(.available, available)
        lastModulesCheck = try c.decodeOrDefault(.lastModulesCheck, lastModulesCheck)
        lastPluginsCheck = try c.decodeOrDefault(.lastPluginsCheck, lastPluginsCheck)
        lastPluginsUpdate = try c.decodeOrDefault(.lastPluginsUpdate, lastPluginsUpdate)
        availablePlugins = try c.decodeOrDefault(.availablePlugins, availablePlugins)
        availablePluginsNotes = try c.decodeOrDefault(.availablePluginsNotes, availablePluginsNotes)
        lastModulesUpdate = try c.decodeOrDefault(.lastModulesUpdate, lastModulesUpdate)
        availableModules = try c.decodeOrDefault(.availableModules, availableModules)
        lastAppCheck = try c.decodeOrDefault(.lastAppCheck, lastAppCheck)
        lastApp = try c.decodeOrDefault(.lastApp, lastApp)
        availableApp = try c.decodeOrDefault(.availableApp, availableApp)
        availableAppPage = try c.decodeOrDefault(.availableAppPage, availableAppPage)
        availableNotes = try c.decodeOrDefault(.availableNotes, availableNotes)
        availableModulesNotes = try c.decodeOrDefault(.availableModulesNotes, availableModulesNotes)
        availableAppNotes = try c.decodeOrDefault(.availableAppNotes, availableAppNotes)
        engineSeen = try c.decodeIfPresent([String].self, forKey: .engineSeen)
        engineNoted = try c.decodeOrDefault(.engineNoted, engineNoted)
        gamesCatalog = try c.decodeOrDefault(.gamesCatalog, gamesCatalog)
        fixesKnown = try c.decodeIfPresent([String].self, forKey: .fixesKnown)
    }

    var waiting: Int? {
        available > (Catalog.active().manifest?.version ?? 0) ? available : nil
    }
    var waitingModules: Int? {
        availableModules > (Catalog.active(.modules).manifest?.version ?? 0) ? availableModules : nil
    }
    var waitingPlugins: Int? {
        availablePlugins > (Catalog.active(.plugins).manifest?.version ?? 0) ? availablePlugins : nil
    }
    /// Whether a catalog of any kind waits.
    var catalogsWait: Bool { waiting != nil || waitingModules != nil || waitingPlugins != nil }
    var waitingApp: String? {
        !availableApp.isEmpty && Catalog.versionLess(Catalog.appVersion, availableApp) ? availableApp : nil
    }

    var lastLook: Date? {
        let latest = max(lastUpdateCheck, lastModulesCheck, lastPluginsCheck, lastAppCheck)
        return latest > Date(timeIntervalSince1970: 0) ? latest : nil
    }

    var updateSummary: String {
        var parts: [String] = []
        if let version = waitingApp { parts.append("MacGameFix \(version)") }
        if waiting != nil { parts.append("new fixes") }
        if waitingModules != nil { parts.append("new Wine modules") }
        if waitingPlugins != nil { parts.append("new NotProton plugins") }
        if !parts.isEmpty { return "An update is available: " + parts.joined(separator: ", ") + "." }
        if let failed = [lastUpdate, lastModulesUpdate, lastPluginsUpdate, lastApp].first(where: { $0.hasPrefix("Update check failed") }) {
            return failed
        }
        return "MacGameFix \(Catalog.appVersion) and its fixes are up to date."
    }

    mutating func note(app offer: AppUpdate.Offer?, at now: Date) {
        lastAppCheck = now
        availableApp = offer?.version ?? ""
        availableAppPage = offer?.page?.absoluteString ?? ""
        availableAppNotes = offer?.notes ?? ""
        lastApp = offer.map { "MacGameFix \($0.version) is available." }
            ?? "MacGameFix is up to date (\(Catalog.appVersion))."
    }

    static func checked(_ kind: CatalogKind) -> WritableKeyPath<AgentState, Date> {
        switch kind {
        case .fixes: return \.lastUpdateCheck
        case .modules: return \.lastModulesCheck
        case .plugins: return \.lastPluginsCheck
        }
    }
    static func line(_ kind: CatalogKind) -> WritableKeyPath<AgentState, String> {
        switch kind {
        case .fixes: return \.lastUpdate
        case .modules: return \.lastModulesUpdate
        case .plugins: return \.lastPluginsUpdate
        }
    }
    static func offered(_ kind: CatalogKind) -> WritableKeyPath<AgentState, Int> {
        switch kind {
        case .fixes: return \.available
        case .modules: return \.availableModules
        case .plugins: return \.availablePlugins
        }
    }
    static func offeredNotes(_ kind: CatalogKind) -> WritableKeyPath<AgentState, String> {
        switch kind {
        case .fixes: return \.availableNotes
        case .modules: return \.availableModulesNotes
        case .plugins: return \.availablePluginsNotes
        }
    }

    mutating func noteCatalogCheck(_ kind: CatalogKind, at date: Date, line message: String,
                                   version: Int? = nil, notes: String? = nil) {
        self[keyPath: Self.checked(kind)] = date
        self[keyPath: Self.line(kind)] = message
        if let version { self[keyPath: Self.offered(kind)] = version }
        if let notes { self[keyPath: Self.offeredNotes(kind)] = notes }
    }

    static func read() throws -> AgentState {
        try FileLock.readJSON(Paths.state, defaultValue: AgentState())
    }

    static func load() -> AgentState {
        do { return try read() }
        catch {
            NSLog("Could not read MacGameFix state: %@", error.localizedDescription)
            return AgentState()
        }
    }

    static func loadAsync() async throws -> AgentState {
        try await FileLock.performIO { try read() }
    }

    @discardableResult
    static func updateAsync(_ mutate: @Sendable @escaping (inout AgentState) -> Void) async throws -> AgentState {
        try await FileLock.performIO {
            try FileLock.updateJSON(Paths.state, defaultValue: AgentState(), mutate)
        }
    }

    func news(since seen: Date) -> Bool { events.contains { $0.date > seen && $0.asksForALook } }

    mutating func record(_ event: AgentEvent) {
        events.append(event)
        if events.count > 50 { events.removeFirst(events.count - 50) }
    }
}

/// What the agent knows of one game marked "Keep it applied". The menu counts
/// these; the window shows them.
struct KeptLine: Equatable {
    var key: String
    var name: String
    var word: String
    /// The verdict, the failure, or the folder that is gone.
    var detail: String?
    var report: String?

    enum Condition: CaseIterable { case inPlace, review, recipe, waiting }

    var condition: Condition {
        switch word {
        // A game that needs no fix where it runs now is as well off as one with it in place.
        case "In place", "Not needed here": return .inPlace
        case "Failed", "Folder not found", "Cannot be installed here": return .review
        case "Waiting for a recipe": return .recipe
        default: return .waiting
        }
    }

    /// The user has something to see or do about this game.
    var needsUser: Bool { condition == .review }

    static func all(settings: AutoSettings, state: AgentState) -> [KeptLine] {
        settings.kept.map { kept in
            func line(_ word: String, _ detail: String? = nil, _ report: String? = nil) -> KeptLine {
                KeptLine(key: kept.key, name: kept.name, word: word, detail: detail, report: report)
            }
            guard FileManager.default.fileExists(atPath: kept.folder) else { return line("Folder not found", kept.folder) }
            guard let memory = state.games[kept.key], !memory.state.isEmpty else { return line("Not looked at yet") }
            switch memory.state {
            case "installed": return line("In place")
            case "norecipe": return line("Waiting for a recipe")
            // A fix the installer says the game does not need where it runs now.
            case "notneeded":
                let last = state.events.last { $0.game == kept.name && !$0.failed }
                return line("Not needed here", last?.message)
            case "blocked":
                let last = state.events.last { $0.game == kept.name && !$0.failed }
                return line("Cannot be installed here", last?.message)
            case "failed":
                let last = state.events.last { $0.game == kept.name && $0.failed }
                return line("Failed", last?.message, last?.report)
            default: return line("Not looked at yet")
            }
        }
    }

    /// One line of the menu's summary: how many games are in one condition.
    struct Group: Equatable {
        var condition: Condition
        var text: String
        var symbol: String
    }

    /// The menu's summary, in this order, leaving out what no game is in.
    static func summary(_ lines: [KeptLine]) -> [Group] {
        Condition.allCases.compactMap { condition in
            let n = lines.filter { $0.condition == condition }.count
            guard n > 0 else { return nil }
            switch condition {
            case .inPlace: return Group(condition: condition, text: "\(n) in place", symbol: "checkmark.circle")
            case .review: return Group(condition: condition, text: "\(n) to review", symbol: "eye")
            case .recipe: return Group(condition: condition, text: "\(n) waiting for a recipe", symbol: "hourglass")
            case .waiting: return Group(condition: condition, text: "\(n) not looked at yet", symbol: "clock")
            }
        }
    }
}

// MARK: - The agent

enum Agent {
    /// Looks again at a game that has not changed after this long anyway.
    static let recheck: TimeInterval = 6 * 3600

    private static func updateCatalog(_ kind: CatalogKind, now: Date, force: Bool, on: Bool, ask: Bool, every: TimeInterval,
                                      state: inout AgentState, events: inout [AgentEvent]) async throws {
        guard force || (on && now.timeIntervalSince(state[keyPath: AgentState.checked(kind)]) > every)
        else { return }
        let what = kind.news
        var version: Int?
        var notes: String?
        let line: String
        do {
            if ask && !force {
                if let offer = try await Updater.check(kind) {
                    version = offer.version
                    notes = offer.notes ?? ""
                    line = "\(what) are ready: catalog \(offer.version)."
                    if state[keyPath: AgentState.offered(kind)] != offer.version {
                        let brings = Notes.line(offer.notes)
                        events.append(AgentEvent(date: now, game: "",
                                                 message: "\(what) are ready (catalog \(offer.version)). Install them from the "
                                                     + "menu bar or MacGameFix's Settings." + (brings.isEmpty ? "" : " " + brings),
                                                 failed: false))
                    }
                } else {
                    version = 0
                    notes = ""
                    line = "The \(kind.noun) are up to date (catalog \(Catalog.active(kind).manifest?.version ?? 0))."
                }
            } else {
                let before = kind == .fixes ? Set(Catalog.games(in: Catalog.active().dir).map(\.name)) : []
                line = try await Updater.update(kind)
                version = 0
                notes = ""
                let added = kind == .fixes
                    ? Catalog.games(in: Catalog.active().dir).map(\.name).filter { !before.contains($0) } : []
                let brings = line.hasPrefix(what) ? Notes.line(Catalog.active(kind).manifest?.notes) : ""
                if !added.isEmpty {
                    events.append(AgentEvent(date: now, game: "", message: "New fixes: " + added.joined(separator: ", ")
                                                 + (brings.isEmpty ? "" : ". " + brings), failed: false))
                } else if line.hasPrefix(what) {
                    events.append(AgentEvent(date: now, game: "",
                                             message: "The \(kind.noun) were updated."
                                                 + (brings.isEmpty ? "" : " " + brings),
                                             failed: false))
                }
            }
        } catch {
            line = "Update check failed: \(error.localizedDescription)"
        }
        let offeredVersion = version, offeredNotes = notes
        state = try await AgentState.updateAsync {
            $0.noteCatalogCheck(kind, at: now, line: line, version: offeredVersion, notes: offeredNotes)
        }
    }

    private static func lookForApp(now: Date, force: Bool, on: Bool, every: TimeInterval,
                                   state: inout AgentState, events: inout [AgentEvent]) async throws {
        guard force || (on && now.timeIntervalSince(state.lastAppCheck) > every) else { return }
        let offer: AppUpdate.Offer?
        do {
            offer = try await AppUpdate.check()
        } catch {
            let message = "Update check failed: \(error.localizedDescription)"
            state = try await AgentState.updateAsync {
                $0.lastAppCheck = now
                $0.lastApp = message
            }
            return
        }
        if let offer, state.availableApp != offer.version {
            let brings = Notes.line(offer.notes)
            events.append(AgentEvent(date: now, game: "",
                                     message: "MacGameFix \(offer.version) is available. Open MacGameFix to update."
                                         + (brings.isEmpty ? "" : " " + brings), failed: false))
        }
        state = try await AgentState.updateAsync { $0.note(app: offer, at: now) }
    }

    private static func noteGames(_ games: [Game], catalog dir: URL, version: Int, settings: AutoSettings,
                                  state: inout AgentState, now: Date) async throws -> [AgentEvent] {
        guard version != state.gamesCatalog else { return [] }
        let known = state.fixesKnown.map { Set($0) }
        let gameNames = games.map(\.name)
        state = try await AgentState.updateAsync {
            $0.gamesCatalog = version
            $0.fixesKnown = gameNames
        }
        guard let known else { return [] }
        let kept = Set(settings.kept.map(\.key))
        var behind: [String] = [], added: [String] = []
        for hit in Libraries.find(games, extra: Libraries.extraFolders).hits where !kept.contains(hit.key) {
            if let steam = SteamApp.of(folder: hit.folder), !steam.settled { continue }
            if hit.game.needsPrefix && hit.chosen.isEmpty { continue }
            let word = await Fixer.status(hit.game, folder: hit.folder, prefixes: hit.chosen.map(\.path.path), catalog: dir)
            let name = hit.game.name
            if word == .outdated, !behind.contains(name) { behind.append(name) }
            if word == .absent, !known.contains(name), !added.contains(name) { added.append(name) }
        }
        var events: [AgentEvent] = []
        if !behind.isEmpty {
            events.append(AgentEvent(date: now, game: "", message: UpdateWords.behind(behind)
                + " Install it from MacGameFix's Games tab; a game marked Keep gets it by itself.", failed: false))
        }
        if !added.isEmpty {
            events.append(AgentEvent(date: now, game: "", message: UpdateWords.added(added)
                + " Install it from MacGameFix's Games tab.", failed: false))
        }
        return events
    }

    static func pass(now: Date = Date(), notify: Bool, everything: Bool = false,
                     updateNow: Bool = false, modulesNow: Bool = false, appNow: Bool = false) async -> [AgentEvent] {
        do {
            return try await runPass(now: now, notify: notify, everything: everything,
                                     updateNow: updateNow, modulesNow: modulesNow, appNow: appNow)
        } catch {
            let event = AgentEvent(date: now, game: "", message: "Automation could not access its settings or state: \(error.localizedDescription)", failed: true)
            NSLog("%@", event.message)
            if notify { Notifier.post(event) }
            return [event]
        }
    }

    private static func runPass(now: Date, notify: Bool, everything: Bool,
                                updateNow: Bool, modulesNow: Bool, appNow: Bool) async throws -> [AgentEvent] {
        var settings = try await AutoSettings.loadAsync()
        var state = try await AgentState.loadAsync()
        var events: [AgentEvent] = []

        let every = settings.updateEvery
        try await updateCatalog(.fixes, now: now, force: updateNow, on: settings.updates, ask: settings.askFirst,
                            every: every, state: &state, events: &events)
        try await updateCatalog(.modules, now: now, force: modulesNow, on: settings.modulesUpdates,
                            ask: settings.modulesAskFirst, every: every, state: &state, events: &events)
        // The NotProton plugins' catalog follows the fixes' setting: the pass further down puts
        // what it brings into NotProton.
        try await updateCatalog(.plugins, now: now, force: updateNow, on: settings.updates, ask: settings.askFirst,
                                every: every, state: &state, events: &events)
        try await lookForApp(now: now, force: appNow, on: settings.appUpdates, every: every, state: &state, events: &events)
        var kept = settings
        var engineState = state
        let initialNoted = engineState.engineNoted
        events += await Engine.keep(&kept, state: &engineState, now: now)
        let addedControls = Set(kept.modulesKept).subtracting(settings.modulesKept)
        let addedRosetta = Set(kept.rosettaKept).subtracting(settings.rosettaKept)
        if !addedControls.isEmpty || !addedRosetta.isEmpty {
            settings = try await AutoSettings.updateAsync { current in
                for path in addedControls where !current.declined(.controls, path) && !current.kept(.controls, path) {
                    current.setKept(.controls, path, true)
                }
                for path in addedRosetta where !current.declined(.rosetta, path) && !current.kept(.rosetta, path) {
                    current.setKept(.rosetta, path, true)
                }
            }
        } else {
            settings = try await AutoSettings.loadAsync()
        }
        if engineState.engineSeen != state.engineSeen || engineState.engineNoted != initialNoted {
            let finalSeen = engineState.engineSeen
            let finalNoted = engineState.engineNoted
            state = try await AgentState.updateAsync { current in
                current.engineSeen = finalSeen
                for k in Set(initialNoted.keys).union(finalNoted.keys) {
                    if finalNoted[k] != initialNoted[k] {
                        current.engineNoted[k] = finalNoted[k]
                    }
                }
            }
        }
        if settings.gameMode { (await GameMode.keepAsync(ifEnabled: true)).forEach { print($0) } }
        if settings.shaderCache { ShaderCache.keepAll().forEach { print($0) } }
        if PadStore.exists {
            let scanContext = Libraries.ScanContext()
            let extra = LocalGames.folders
            let libraries = Libraries.all(extra: extra, context: scanContext)
            let shortcuts = CrossOverShortcuts.installed(directory: scanContext.programsFolder, bottles: scanContext.bottles)
            PadExes.keep(libraries: libraries, shortcuts: shortcuts)
            let installed = SteamGames.installed(extra: extra, context: scanContext)
            let nameLookup = Dictionary(installed.map { ($0.appid, $0.name) }, uniquingKeysWith: { a, _ in a })
            if var pad = try? await PadStore.updateAsync({ _ = $0.absorbLog(names: { nameLookup }) }) {
                pad.writeConfig(presets: PadPresets.load())
                _ = await LocalBottleProfiles.syncAsync(store: pad, games: installed, bottles: scanContext.bottles)
                if await pad.learnStore(installed) {
                    pad.writeConfig(presets: PadPresets.load())
                }
            }
        }

        let (catalogDir, manifest) = Catalog.active()
        let games = Catalog.games(in: catalogDir)
        events += try await noteGames(games, catalog: catalogDir, version: manifest?.version ?? 0, settings: settings,
                                  state: &state, now: now)
        let processSnapshot = settings.kept.isEmpty ? nil : ProcessRunner.runningCommands()
        for kept in settings.kept {
            guard let game = games.first(where: { $0.name == kept.name }) else { continue }
            guard game.byHand == nil else { continue }
            guard !(game.needsPrefix && kept.prefixes.isEmpty) else { continue }
            let folder = URL(fileURLWithPath: kept.folder)
            guard game.isRooted(at: folder) else { continue }
            var memory = state.games[kept.key] ?? GameMemory()
            let steam = SteamApp.of(folder: folder)
            if let steam, !steam.settled { continue }
            let build = steam?.buildid ?? ""
            let catalog = manifest?.version ?? 0
            let changed = memory.build != build || memory.catalog != catalog
            guard changed || everything || now.timeIntervalSince(memory.checked) > recheck else { continue }
            if isRunning(game, processSnapshot: processSnapshot) { continue }

            let look = await Fixer.look(game, folder: folder, prefixes: kept.prefixes, catalog: catalogDir)
            let word = look.state
            let refused = word == .blocked || (word == .half && game.inApp)
            var event: AgentEvent?
            if word == .installed {
                if memory.state != "installed" && !memory.state.isEmpty {
                    event = AgentEvent(date: now, game: game.name, message: "The fix is in place.", failed: false)
                }
                memory.state = "installed"
            } else if word == .noCarrier {
                event = failure(game, now, "The installer found nothing in the game folder for the fix to ride on.",
                                output: [], catalog: catalog)
                memory.state = "failed"
            } else if refused {
                if memory.state != "blocked" || memory.build != build {
                    event = AgentEvent(date: now, game: game.name,
                                       message: look.note ?? "The installer cannot install the fix here.", failed: false)
                }
                memory.state = "blocked"
            } else if word == .notNeeded {
                // The installer says the game needs no fix where it runs now (a codec-only fix
                // where the Video codecs row plays its videos): said once a build.
                if memory.state != "notneeded" || memory.build != build {
                    event = AgentEvent(date: now, game: game.name,
                                       message: look.note ?? "The fix is not needed where the game runs now.", failed: false)
                }
                memory.state = "notneeded"
            } else if word == .noRecipe {
                if memory.state != "norecipe" || memory.build != build {
                    event = AgentEvent(date: now, game: game.name,
                                       message: "No recipe for this build yet; MacGameFix puts it back when one arrives.",
                                       failed: false)
                }
                memory.state = "norecipe"
            } else {
                let out = Collected()
                let code = await Fixer.run(game, folder: folder, prefixes: kept.prefixes, catalog: catalogDir, []) {
                    out.add($0)
                }
                let after = await Fixer.status(game, folder: folder, prefixes: kept.prefixes, catalog: catalogDir)
                if code == 0 && (after == .installed || after == .notNeeded) {
                    let message = after == .notNeeded
                        ? "The fix is not needed where the game runs now and was taken out."
                        : word == .outdated
                        ? "The fix is updated to the newer build."
                        : memory.state == "norecipe"
                            ? "A recipe for this build arrived; the fix is in place."
                            : changed && !memory.build.isEmpty && memory.build != build
                                ? "Steam changed the game; the fix is back in place."
                                : "The fix was missing and is back in place."
                    event = AgentEvent(date: now, game: game.name, message: message, failed: false)
                } else {
                    event = failure(game, now,
                                    code != 0 ? "The installer failed (status \(code))." : "The fix did not take.",
                                    output: out.all, catalog: catalog)
                }
                memory.state = after == .installed ? "installed" : after == .notNeeded ? "notneeded" : "failed"
            }
            memory.build = build
            memory.catalog = catalog
            memory.checked = now
            let gameKey = kept.key
            let updatedMemory = memory
            state = try await AgentState.updateAsync { $0.games[gameKey] = updatedMemory }
            if let event { events.append(event) }
        }
        if !events.isEmpty {
            let recorded = events
            _ = try await AgentState.updateAsync { current in
                for e in recorded { current.record(e) }
            }
        }
        _ = NotProtonRow.keepAll()
        _ = RowsByGame.pass()
        _ = Fans.keepNotProtonRow()
        if notify { for e in events { Notifier.post(e) } }
        return events
    }

    static func failure(_ game: Game, _ now: Date, _ problem: String, output: [String], catalog: Int) -> AgentEvent {
        AgentEvent(date: now, game: game.name, message: problem, failed: true,
                   report: Report.url(game: game.name, problem: problem, output: output, catalog: catalog).absoluteString)
    }

    @MainActor
    static func runForever() -> Never {
        MenuBarAgent.runApp(showWindow: false, review: false)
    }
}

// MARK: - Notifications

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    static func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = shared
        let report = UNNotificationAction(identifier: "report", title: "Report on GitHub…", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "failure", actions: [report], intentIdentifiers: [], options: [])
        ])
        center.requestAuthorization(options: [.alert]) { _, _ in }
    }

    static func post(_ event: AgentEvent) {
        let content = UNMutableNotificationContent()
        content.title = event.game.isEmpty ? "MacGameFix" : event.game
        content.body = event.message
        if event.failed, let report = event.report {
            content.categoryIdentifier = "failure"
            content.userInfo = ["report": report]
        }
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: event.id.uuidString, content: content, trigger: nil))
    }

    static func say(_ game: String, _ message: String) async {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert])) == true else { return }
        let content = UNMutableNotificationContent()
        content.title = game
        content.body = message
        try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        if response.actionIdentifier == "report",
           let s = response.notification.request.content.userInfo["report"] as? String, let url = URL(string: s) {
            NSWorkspace.shared.open(url)
        }
        done()
    }
}

// MARK: - The LaunchAgent

enum LaunchAgent {
    static var label: String { "\(Paths.bundleID).agent" }
    private static var domain: String { "gui/\(getuid())" }
    private static var service: String { "\(domain)/\(label)" }

    static var plist: URL { Paths.home.appendingPathComponent("Library/LaunchAgents/\(label).plist") }
    static var enabled: Bool { FileManager.default.fileExists(atPath: plist.path) }

    static func job(executable: String) -> NSDictionary {
        let log = Paths.home.appendingPathComponent("Library/Logs/MacGameFix-agent.log").path
        return [
            "Label": label,
            "ProgramArguments": [executable, "--agent"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "LimitLoadToSessionType": "Aqua",
            "ThrottleInterval": 60,
            "ProcessType": "Interactive",
            "StandardOutPath": log,
            "StandardErrorPath": log,
        ]
    }

    static func isCurrent(executable: String) -> Bool {
        NSDictionary(contentsOf: plist) == job(executable: executable)
    }

    static func enable(executable: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try job(executable: executable).write(to: plist)
    }

    static func start() {
        // Single-process app runs the menu bar in-process; no separate launchctl kickstart needed.
    }

    static func disable() {
        try? FileManager.default.removeItem(at: plist)
    }

    @discardableResult
    private static func launchctl(_ args: [String]) -> Int32 {
        ProcessRunner.runSilent("/bin/launchctl", args)
    }
}
