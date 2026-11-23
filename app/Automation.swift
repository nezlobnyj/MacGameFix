// MacGameFix in the background: an agent that keeps the fixes the user marked
// applied, a catalog of fixes that updates itself from the releases, and a
// report the user can send when a fix does not take.
//
// - The agent (a LaunchAgent running this binary with --agent, which lives in
//   the menu bar: MenuBar.swift) looks at every marked game every two minutes. When Steam has changed the game since the last
//   look (a new build, or a verify that put the original files back), or a new
//   catalog arrived, it asks the installer, and installs again when the fix is
//   gone -- only with the game closed and Steam done writing it.
// - The catalog is the installers and every file they name. A release carries
//   catalog.json (signed, with catalog.json.sig) and catalog.zip; the agent
//   takes a newer one only when the signature verifies with the key built into
//   this app and every file matches its hash, and switches to it at once.
// - Nothing is sent anywhere by itself. A failure becomes a notification whose
//   button opens GitHub's new-issue page, filled in and scrubbed of the user's
//   name, home folder and serial number, for the user to read and send.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CryptoKit
import Foundation
import IOKit
import UserNotifications

// MARK: - Inter-process file locking & atomic writes

enum FileLock {
    enum Failure: LocalizedError {
        case directory(String, Int32)
        case open(String, Int32)
        case lock(String, Int32)
        case io(String, Int32)

        var errorDescription: String? {
            switch self {
            case .directory(let path, let err):
                return "Could not prepare directory for \(path): \(String(cString: strerror(err)))"
            case .open(let path, let err):
                return "Could not open \(path): \(String(cString: strerror(err)))"
            case .lock(let path, let err):
                return "Could not acquire lock \(path): \(String(cString: strerror(err)))"
            case .io(let path, let err):
                return "I/O failure writing \(path): \(String(cString: strerror(err)))"
            }
        }
    }

    private static let ioQueue = DispatchQueue(label: "io.github.macgamefix.file-lock",
                                               qos: .userInitiated,
                                               attributes: .concurrent)
    private static let tableLock = NSLock()
    private static var locks: [String: NSLock] = [:]

    private static func mutex(for path: String) -> NSLock {
        tableLock.lock()
        defer { tableLock.unlock() }
        if let existing = locks[path] { return existing }
        let created = NSLock()
        locks[path] = created
        return created
    }

    static func lockFile(for target: URL) -> URL {
        target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).lock")
    }

    private static func acquireLockFD(at lockPath: URL) throws -> Int32 {
        do {
            try FileManager.default.createDirectory(at: lockPath.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        } catch {
            throw Failure.directory(lockPath.path, errno != 0 ? errno : EIO)
        }
        let fd = open(lockPath.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw Failure.open(lockPath.path, errno)
        }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            let err = errno
            close(fd)
            throw Failure.lock(lockPath.path, err)
        }
        return fd
    }

    /// Acquires both an in-process mutex and an inter-process `flock(LOCK_EX)` on a dedicated
    /// `.lock` sibling file. Throws immediately if directory creation, `open()`, or `flock()` fails;
    /// never silently proceeds unlocked.
    static func withExclusiveLock<T>(for target: URL, lockURL: URL? = nil, _ body: () throws -> T) throws -> T {
        let lockPath = (lockURL ?? lockFile(for: target)).standardizedFileURL
        let m = mutex(for: lockPath.path)
        m.lock()
        defer { m.unlock() }
        let fd: Int32 = try ioQueue.sync {
            try acquireLockFD(at: lockPath)
        }
        defer {
            _ = flock(fd, LOCK_UN)
            close(fd)
        }
        return try body()
    }

    /// Asynchronous variant that waits on `flock(LOCK_EX)` on a dedicated GCD queue so callers
    /// never block Swift's cooperative thread pool.
    static func withExclusiveLockAsync<T>(for target: URL, lockURL: URL? = nil,
                                          _ body: @Sendable @escaping () throws -> T) async throws -> T {
        let lockPath = (lockURL ?? lockFile(for: target)).standardizedFileURL
        return try await withCheckedThrowingContinuation { cont in
            ioQueue.async {
                cont.resume(with: Result {
                    let m = mutex(for: lockPath.path)
                    m.lock()
                    defer { m.unlock() }
                    let fd = try acquireLockFD(at: lockPath)
                    defer {
                        _ = flock(fd, LOCK_UN)
                        close(fd)
                    }
                    return try body()
                })
            }
        }
    }

    /// Atomically replaces `target` via a unique sibling temp file (`O_EXCL | O_NOFOLLOW`),
    /// `fchmod`, `fsync`, and POSIX `rename(2)`.
    static func atomicWrite(_ data: Data, to target: URL, mode: mode_t = 0o600) throws {
        let parent = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let temp = parent.appendingPathComponent(".\(target.lastPathComponent).tmp-\(UUID().uuidString)")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else {
            throw Failure.open(temp.path, errno)
        }
        var cleanup = true
        defer { if cleanup { _ = unlink(temp.path) } }

        let wrote = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return data.isEmpty }
            var offset = 0
            while offset < data.count {
                let n = write(fd, base.advanced(by: offset), data.count - offset)
                if n > 0 { offset += n }
                else if n < 0 && errno == EINTR { continue }
                else { return false }
            }
            return true
        }
        let writeErr = errno
        guard wrote else {
            close(fd)
            throw Failure.io(temp.path, writeErr != 0 ? writeErr : EIO)
        }
        if fchmod(fd, mode) != 0 {
            let err = errno
            close(fd)
            throw Failure.io(temp.path, err)
        }
        if fsync(fd) != 0 {
            let err = errno
            close(fd)
            throw Failure.io(temp.path, err)
        }
        if close(fd) != 0 {
            throw Failure.io(temp.path, errno)
        }
        if rename(temp.path, target.path) != 0 {
            throw Failure.io(target.path, errno)
        }
        cleanup = false
    }
}

// MARK: - Settings the app writes and the agent reads

struct KeptGame: Codable, Hashable {
    var name: String
    var folder: String
    /// The prefixes chosen for a title that writes registry keys.
    var prefixes: [String] = []
    var key: String { gameKey(URL(fileURLWithPath: folder), name) }

    init(name: String, folder: String, prefixes: [String] = []) {
        self.name = name; self.folder = folder; self.prefixes = prefixes
    }

    private enum CodingKeys: String, CodingKey { case name, folder, prefixes, prefix }

    // Before 1.5.1 a game had one prefix, written as "prefix".
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        folder = try c.decode(String.self, forKey: .folder)
        prefixes = try c.decodeIfPresent([String].self, forKey: .prefixes)
            ?? (try c.decodeIfPresent(String.self, forKey: .prefix)).map { [$0] } ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(folder, forKey: .folder)
        if !prefixes.isEmpty { try c.encode(prefixes, forKey: .prefixes) }
    }
}

struct AutoSettings: Codable {
    var kept: [KeptGame] = []
    /// Look for newer catalogs of fixes in the releases.
    var updates = true
    /// With `updates`, ask before installing a newer catalog instead of taking it.
    var askFirst = false
    /// The same two for the Wine modules, which update on their own (Engine.swift).
    var modulesUpdates = true
    var modulesAskFirst = false
    /// Look for a newer MacGameFix in the releases and say so (AppUpdate.swift). It is
    /// never installed without the user asking.
    var appUpdates = true
    /// How often the releases are asked, in minutes, for the two catalogs and the app
    /// alike: Settings › Updates chooses it (AutoSettings.intervals), and any other
    /// value written into this file is kept and said as it is. One pass asks GitHub's
    /// API once (Updater.release), and GitHub gives an address without an account 60
    /// answers an hour, so nothing under ten minutes is taken.
    var updateMinutes = 60
    var updateEvery: TimeInterval { TimeInterval(max(10, updateMinutes) * 60) }
    /// The intervals Settings offers, in minutes.
    static let intervals = [10, 60, 1440]
    /// The same in words, as Settings says it: "every hour", "every 10 minutes", "once a day".
    var updateWords: String { AutoSettings.words(updateMinutes) }
    static func words(_ minutes: Int) -> String {
        let minutes = max(10, minutes)
        if minutes == 60 { return "every hour" }
        if minutes == 1440 { return "once a day" }
        if minutes % 1440 == 0 { return "every \(minutes / 1440) days" }
        if minutes % 60 == 0 { return "every \(minutes / 60) hours" }
        return "every \(minutes) minutes"
    }
    /// Nothing is looked for: either catalog's switch off is the one choice at Off.
    var updatesOff: Bool { !updates || !modulesUpdates }
    /// The CrossOver folders the user put the Wine modules into, which the agent
    /// keeps them in, and those the user took them out of, which it leaves alone.
    var modulesKept: [String] = []
    var modulesDeclined: [String] = []
    /// The same for Rosetta's CPU (EnginePart.rosetta). It came after the controls, and
    /// is on wherever the controls are unless the user took it out: rosettaKept holds
    /// where it was put on its own, rosettaDeclined where it was taken out.
    var rosettaKept: [String] = []
    var rosettaDeclined: [String] = []
    /// On automatic, also put them into a runner NotProton adds for a new CrossOver build.
    var modulesNewBuilds = true
    /// When the user last opened the window: what the agent did before it has been seen.
    var seen = Date.distantPast
    /// The menu bar shows a connected controller's battery.
    var padBattery = true
    /// What stands beside it: "raccoon" (the raccoon and a gamepad), "gamepad", or "none".
    var batteryIcon = "raccoon"
    /// CrossOver's games run from a bundle that says it is a game (GameMode.swift).
    var gameMode = false
    var suppressAWDL = false
    /// Games also lists the fixes still being tested: games.json's "testing" table.
    var testingFixes = false
    /// Each NotProton game's compiled shaders are kept whole (ShaderCache.swift).
    var shaderCache = true

    init() {}

    // Fields a later version added are absent from an older file: read what is there.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kept = try c.decodeIfPresent([KeptGame].self, forKey: .kept) ?? []
        updates = try c.decodeIfPresent(Bool.self, forKey: .updates) ?? true
        askFirst = try c.decodeIfPresent(Bool.self, forKey: .askFirst) ?? false
        modulesUpdates = try c.decodeIfPresent(Bool.self, forKey: .modulesUpdates) ?? true
        modulesAskFirst = try c.decodeIfPresent(Bool.self, forKey: .modulesAskFirst) ?? false
        appUpdates = try c.decodeIfPresent(Bool.self, forKey: .appUpdates) ?? true
        updateMinutes = try c.decodeIfPresent(Int.self, forKey: .updateMinutes) ?? 60
        modulesKept = try c.decodeIfPresent([String].self, forKey: .modulesKept) ?? []
        modulesDeclined = try c.decodeIfPresent([String].self, forKey: .modulesDeclined) ?? []
        rosettaKept = try c.decodeIfPresent([String].self, forKey: .rosettaKept) ?? []
        rosettaDeclined = try c.decodeIfPresent([String].self, forKey: .rosettaDeclined) ?? []
        modulesNewBuilds = try c.decodeIfPresent(Bool.self, forKey: .modulesNewBuilds) ?? true
        seen = try c.decodeIfPresent(Date.self, forKey: .seen) ?? .distantPast
        padBattery = try c.decodeIfPresent(Bool.self, forKey: .padBattery) ?? true
        batteryIcon = try c.decodeIfPresent(String.self, forKey: .batteryIcon) ?? "raccoon"
        gameMode = try c.decodeIfPresent(Bool.self, forKey: .gameMode) ?? false
        suppressAWDL = try c.decodeIfPresent(Bool.self, forKey: .suppressAWDL) ?? false
        testingFixes = try c.decodeIfPresent(Bool.self, forKey: .testingFixes) ?? false
        shaderCache = try c.decodeIfPresent(Bool.self, forKey: .shaderCache) ?? true
    }

    /// Whether the agent keeps an improvement in a CrossOver folder.
    func kept(_ part: EnginePart, _ path: String) -> Bool {
        let key = Engine.resolved(path)
        func has(_ list: [String]) -> Bool { list.contains { Engine.resolved($0) == key } }
        switch part {
        case .controls: return has(modulesKept)
        case .rosetta: return has(rosettaKept) || (has(modulesKept) && !has(rosettaDeclined))
        }
    }

    /// Whether the user took an improvement out of a CrossOver folder, which the agent then leaves alone.
    func declined(_ part: EnginePart, _ path: String) -> Bool {
        let key = Engine.resolved(path)
        return (part == .controls ? modulesDeclined : rosettaDeclined).contains { Engine.resolved($0) == key }
    }

    /// Kept from now on, or taken out and left alone.
    mutating func setKept(_ part: EnginePart, _ path: String, _ on: Bool) {
        let key = Engine.resolved(path)
        switch part {
        case .controls:
            modulesKept.removeAll { Engine.resolved($0) == key }
            modulesDeclined.removeAll { Engine.resolved($0) == key }
            if on { modulesKept.append(key) } else { modulesDeclined.append(key) }
        case .rosetta:
            rosettaKept.removeAll { Engine.resolved($0) == key }
            rosettaDeclined.removeAll { Engine.resolved($0) == key }
            if on { rosettaKept.append(key) } else { rosettaDeclined.append(key) }
        }
    }

    private static func loadUnlocked() -> AutoSettings {
        guard let data = try? Data(contentsOf: Paths.settings),
              let s = try? JSONDecoder().decode(AutoSettings.self, from: data) else { return AutoSettings() }
        return s
    }

    private func saveUnlocked() throws {
        let data = try JSONEncoder().encode(self)
        try FileLock.atomicWrite(data, to: Paths.settings)
    }

    static func load() -> AutoSettings {
        (try? FileLock.withExclusiveLock(for: Paths.settings) { loadUnlocked() }) ?? AutoSettings()
    }

    static func loadAsync() async -> AutoSettings {
        (try? await FileLock.withExclusiveLockAsync(for: Paths.settings) { loadUnlocked() }) ?? AutoSettings()
    }

    @discardableResult
    static func update(_ mutate: (inout AutoSettings) -> Void) -> AutoSettings {
        (try? FileLock.withExclusiveLock(for: Paths.settings) {
            var current = loadUnlocked()
            mutate(&current)
            try current.saveUnlocked()
            return current
        }) ?? {
            var fallback = AutoSettings()
            mutate(&fallback)
            return fallback
        }()
    }

    @discardableResult
    static func updateAsync(_ mutate: @Sendable @escaping (inout AutoSettings) -> Void) async -> AutoSettings {
        (try? await FileLock.withExclusiveLockAsync(for: Paths.settings) {
            var current = loadUnlocked()
            mutate(&current)
            try current.saveUnlocked()
            return current
        }) ?? {
            var fallback = AutoSettings()
            mutate(&fallback)
            return fallback
        }()
    }

    func save() {
        _ = try? FileLock.withExclusiveLock(for: Paths.settings) {
            try saveUnlocked()
        }
    }
}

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

    // Fields a later version added are absent from an older file: read what is there.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        games = try c.decodeIfPresent([String: GameMemory].self, forKey: .games) ?? [:]
        events = try c.decodeIfPresent([AgentEvent].self, forKey: .events) ?? []
        lastUpdateCheck = try c.decodeIfPresent(Date.self, forKey: .lastUpdateCheck) ?? .distantPast
        lastUpdate = try c.decodeIfPresent(String.self, forKey: .lastUpdate) ?? ""
        available = try c.decodeIfPresent(Int.self, forKey: .available) ?? 0
        lastModulesCheck = try c.decodeIfPresent(Date.self, forKey: .lastModulesCheck) ?? .distantPast
        lastModulesUpdate = try c.decodeIfPresent(String.self, forKey: .lastModulesUpdate) ?? ""
        availableModules = try c.decodeIfPresent(Int.self, forKey: .availableModules) ?? 0
        lastAppCheck = try c.decodeIfPresent(Date.self, forKey: .lastAppCheck) ?? .distantPast
        lastApp = try c.decodeIfPresent(String.self, forKey: .lastApp) ?? ""
        availableApp = try c.decodeIfPresent(String.self, forKey: .availableApp) ?? ""
        availableAppPage = try c.decodeIfPresent(String.self, forKey: .availableAppPage) ?? ""
        availableNotes = try c.decodeIfPresent(String.self, forKey: .availableNotes) ?? ""
        availableModulesNotes = try c.decodeIfPresent(String.self, forKey: .availableModulesNotes) ?? ""
        availableAppNotes = try c.decodeIfPresent(String.self, forKey: .availableAppNotes) ?? ""
        engineSeen = try c.decodeIfPresent([String].self, forKey: .engineSeen)
        engineNoted = try c.decodeIfPresent([String: String].self, forKey: .engineNoted) ?? [:]
        gamesCatalog = try c.decodeIfPresent(Int.self, forKey: .gamesCatalog) ?? 0
        fixesKnown = try c.decodeIfPresent([String].self, forKey: .fixesKnown)
    }

    /// The waiting catalog, while it is still newer than the one in use.
    var waiting: Int? {
        available > (Catalog.active().manifest?.version ?? 0) ? available : nil
    }
    var waitingModules: Int? {
        availableModules > (Catalog.active(.modules).manifest?.version ?? 0) ? availableModules : nil
    }
    /// The newer MacGameFix found, while it is still newer than the one running: the
    /// app that took its place no longer has it waiting.
    var waitingApp: String? {
        !availableApp.isEmpty && Catalog.versionLess(Catalog.appVersion, availableApp) ? availableApp : nil
    }

    /// When anything new was last looked for, by the agent or by the window: the latest
    /// of the three questions, which one pass asks together. Nil before the first.
    var lastLook: Date? {
        let latest = max(lastUpdateCheck, lastModulesCheck, lastAppCheck)
        return latest > Date(timeIntervalSince1970: 0) ? latest : nil
    }

    /// Everything the releases bring, in one line: what waits for the user, or that
    /// nothing does. The menu's line, and the notification after Check for Updates.
    var updateSummary: String {
        var parts: [String] = []
        if let version = waitingApp { parts.append("MacGameFix \(version)") }
        if waiting != nil { parts.append("new fixes") }
        if waitingModules != nil { parts.append("new Wine modules") }
        if !parts.isEmpty { return "An update is available: " + parts.joined(separator: ", ") + "." }
        if let failed = [lastUpdate, lastModulesUpdate, lastApp].first(where: { $0.hasPrefix("Update check failed") }) {
            return failed
        }
        return "MacGameFix \(Catalog.appVersion) and its fixes are up to date."
    }

    /// What a look at the releases found of the app, kept for the menu and the window.
    mutating func note(app offer: AppUpdate.Offer?, at now: Date) {
        lastAppCheck = now
        availableApp = offer?.version ?? ""
        availableAppPage = offer?.page?.absoluteString ?? ""
        availableAppNotes = offer?.notes ?? ""
        lastApp = offer.map { "MacGameFix \($0.version) is available." }
            ?? "MacGameFix is up to date (\(Catalog.appVersion))."
    }

    /// Where each kind's check is remembered.
    static func checked(_ kind: CatalogKind) -> WritableKeyPath<AgentState, Date> {
        kind == .fixes ? \.lastUpdateCheck : \.lastModulesCheck
    }
    static func line(_ kind: CatalogKind) -> WritableKeyPath<AgentState, String> {
        kind == .fixes ? \.lastUpdate : \.lastModulesUpdate
    }
    static func offered(_ kind: CatalogKind) -> WritableKeyPath<AgentState, Int> {
        kind == .fixes ? \.available : \.availableModules
    }
    static func offeredNotes(_ kind: CatalogKind) -> WritableKeyPath<AgentState, String> {
        kind == .fixes ? \.availableNotes : \.availableModulesNotes
    }

    private static func loadUnlocked() -> AgentState {
        guard let data = try? Data(contentsOf: Paths.state),
              let s = try? JSONDecoder().decode(AgentState.self, from: data) else { return AgentState() }
        return s
    }

    private func saveUnlocked() throws {
        let data = try JSONEncoder().encode(self)
        try FileLock.atomicWrite(data, to: Paths.state)
    }

    static func load() -> AgentState {
        (try? FileLock.withExclusiveLock(for: Paths.state) { loadUnlocked() }) ?? AgentState()
    }

    static func loadAsync() async -> AgentState {
        (try? await FileLock.withExclusiveLockAsync(for: Paths.state) { loadUnlocked() }) ?? AgentState()
    }

    @discardableResult
    static func update(_ mutate: (inout AgentState) -> Void) -> AgentState {
        (try? FileLock.withExclusiveLock(for: Paths.state) {
            var current = loadUnlocked()
            mutate(&current)
            try current.saveUnlocked()
            return current
        }) ?? {
            var fallback = AgentState()
            mutate(&fallback)
            return fallback
        }()
    }

    @discardableResult
    static func updateAsync(_ mutate: @Sendable @escaping (inout AgentState) -> Void) async -> AgentState {
        (try? await FileLock.withExclusiveLockAsync(for: Paths.state) {
            var current = loadUnlocked()
            mutate(&current)
            try current.saveUnlocked()
            return current
        }) ?? {
            var fallback = AgentState()
            mutate(&fallback)
            return fallback
        }()
    }

    func save() {
        _ = try? FileLock.withExclusiveLock(for: Paths.state) {
            try saveUnlocked()
        }
    }

    /// Whether something the agent did asks for a look and came after `seen`:
    /// the menu bar's dot.
    func news(since seen: Date) -> Bool { events.contains { $0.date > seen && $0.asksForALook } }

    mutating func record(_ event: AgentEvent) {
        events.append(event)
        if events.count > 50 { events.removeFirst(events.count - 50) }
    }
}

// MARK: - The agent

enum Agent {
    /// Looks again at a game that has not changed after this long anyway.
    static let recheck: TimeInterval = 6 * 3600

    /// One kind of catalog, when it is time or when asked: asked first, the
    /// release's catalog is verified and offered once and nothing is installed;
    /// otherwise it is taken. `force` is the user asking, which installs.
    private static func updateCatalog(_ kind: CatalogKind, now: Date, force: Bool, on: Bool, ask: Bool, every: TimeInterval,
                                      state: inout AgentState, events: inout [AgentEvent]) async {
        guard force || (on && now.timeIntervalSince(state[keyPath: AgentState.checked(kind)]) > every)
        else { return }
        let what = kind == .fixes ? "New fixes" : "New Wine modules"
        if ask && !force {
            var offeredVersion: Int?
            var offeredNotes = ""
            var statusLine = ""
            do {
                if let (version, notes) = try await Updater.check(kind) {
                    if state[keyPath: AgentState.offered(kind)] != version {
                        let brings = Notes.line(notes)
                        events.append(AgentEvent(date: now, game: "",
                                                 message: "\(what) are ready (catalog \(version)). Install them from the "
                                                     + "menu bar or MacGameFix's Settings." + (brings.isEmpty ? "" : " " + brings),
                                                 failed: false))
                    }
                    offeredVersion = version
                    offeredNotes = notes ?? ""
                    statusLine = "\(what) are ready: catalog \(version)."
                } else {
                    offeredVersion = 0
                    statusLine = "The \(kind.noun) are up to date (catalog \(Catalog.active(kind).manifest?.version ?? 0))."
                }
            } catch {
                statusLine = "Update check failed: \(error.localizedDescription)"
            }
            let offeredVal = offeredVersion
            let offeredN = offeredNotes
            let statusL = statusLine
            state = await AgentState.updateAsync { current in
                current[keyPath: AgentState.checked(kind)] = now
                if let offeredVal {
                    current[keyPath: AgentState.offered(kind)] = offeredVal
                    current[keyPath: AgentState.offeredNotes(kind)] = offeredN
                }
                current[keyPath: AgentState.line(kind)] = statusL
            }
            return
        }
        let before = Set(Catalog.games(in: Catalog.active().dir).map(\.name))
        var updatedLine: String?
        var errorLine: String?
        do {
            let line = try await Updater.update(kind)
            updatedLine = line
            let added = kind == .fixes
                ? Catalog.games(in: Catalog.active().dir).map(\.name).filter { !before.contains($0) } : []
            // What the catalog taken brings, in its publisher's words, after what is said anyway.
            let brings = line.hasPrefix(what) ? Notes.line(Catalog.active(kind).manifest?.notes) : ""
            if !added.isEmpty {
                events.append(AgentEvent(date: now, game: "", message: "New fixes: " + added.joined(separator: ", ")
                                             + (brings.isEmpty ? "" : ". " + brings), failed: false))
            } else if line.hasPrefix(what) {
                events.append(AgentEvent(date: now, game: "",
                                         message: (kind == .fixes ? "The fixes were updated." : "The Wine modules were updated.")
                                             + (brings.isEmpty ? "" : " " + brings),
                                         failed: false))
            }
        } catch {
            errorLine = "Update check failed: \(error.localizedDescription)"
        }
        let uLine = updatedLine
        let eLine = errorLine
        state = await AgentState.updateAsync { current in
            current[keyPath: AgentState.checked(kind)] = now
            if let uLine {
                current[keyPath: AgentState.offered(kind)] = 0
                current[keyPath: AgentState.offeredNotes(kind)] = ""
                current[keyPath: AgentState.line(kind)] = uLine
            } else if let eLine {
                current[keyPath: AgentState.line(kind)] = eLine
            }
        }
    }

    /// A newer MacGameFix, when it is time or when asked: said once for each version,
    /// and never installed from here. The window does that, when the user asks.
    private static func lookForApp(now: Date, force: Bool, on: Bool, every: TimeInterval,
                                   state: inout AgentState, events: inout [AgentEvent]) async {
        guard force || (on && now.timeIntervalSince(state.lastAppCheck) > every) else { return }
        do {
            let offer = try await AppUpdate.check()
            if let offer, state.availableApp != offer.version {
                let brings = Notes.line(offer.notes)
                events.append(AgentEvent(date: now, game: "",
                                         message: "MacGameFix \(offer.version) is available. Open MacGameFix to update."
                                             + (brings.isEmpty ? "" : " " + brings), failed: false))
            }
            state = await AgentState.updateAsync { $0.note(app: offer, at: now) }
        } catch {
            let message = "Update check failed: \(error.localizedDescription)"
            state = await AgentState.updateAsync {
                $0.lastAppCheck = now
                $0.lastApp = message
            }
        }
    }

    /// The games on this Mac that a catalog of fixes coming into use touches, said once
    /// for each catalog: a fix that is installed and has a newer build in it, and a fix
    /// it did not have before for a game that is here. However the catalog came: taken
    /// by the agent, by Update in the window, or inside a new MacGameFix. A game marked
    /// Keep is left to the look after this one, which installs the newer build and says
    /// so. The first look only learns which fixes there are, so a MacGameFix that starts
    /// doing this does not begin with a notification about what was there all along.
    /// Each game's installer is asked with --status, which changes nothing; a game Steam
    /// is still writing is not asked.
    private static func noteGames(_ games: [Game], catalog dir: URL, version: Int, settings: AutoSettings,
                                  state: inout AgentState, now: Date) async -> [AgentEvent] {
        guard version != state.gamesCatalog else { return [] }
        let known = state.fixesKnown.map { Set($0) }
        let gameNames = games.map(\.name)
        state = await AgentState.updateAsync {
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

    /// One look at every marked game, and at the releases when it is time.
    /// `everything` looks at each marked game even when nothing changed it, and
    /// `updateNow` asks the releases at once; the menu's two commands.
    /// Returns what it did, for the log and the tests.
    static func pass(now: Date = Date(), notify: Bool, everything: Bool = false,
                     updateNow: Bool = false, modulesNow: Bool = false, appNow: Bool = false) async -> [AgentEvent] {
        var settings = await AutoSettings.loadAsync()
        var state = await AgentState.loadAsync()
        var events: [AgentEvent] = []

        let every = settings.updateEvery
        await updateCatalog(.fixes, now: now, force: updateNow, on: settings.updates, ask: settings.askFirst,
                            every: every, state: &state, events: &events)
        await updateCatalog(.modules, now: now, force: modulesNow, on: settings.modulesUpdates,
                            ask: settings.modulesAskFirst, every: every, state: &state, events: &events)
        await lookForApp(now: now, force: appNow, on: settings.appUpdates, every: every, state: &state, events: &events)
        var kept = settings
        var engineState = state
        let initialNoted = engineState.engineNoted
        events += await Engine.keep(&kept, state: &engineState, now: now)
        let addedControls = Set(kept.modulesKept).subtracting(settings.modulesKept)
        let addedRosetta = Set(kept.rosettaKept).subtracting(settings.rosettaKept)
        if !addedControls.isEmpty || !addedRosetta.isEmpty {
            settings = await AutoSettings.updateAsync { current in
                for path in addedControls where !current.declined(.controls, path) && !current.kept(.controls, path) {
                    current.setKept(.controls, path, true)
                }
                for path in addedRosetta where !current.declined(.rosetta, path) && !current.kept(.rosetta, path) {
                    current.setKept(.rosetta, path, true)
                }
            }
        } else {
            settings = await AutoSettings.loadAsync()
        }
        if engineState.engineSeen != state.engineSeen || engineState.engineNoted != initialNoted {
            let finalSeen = engineState.engineSeen
            let finalNoted = engineState.engineNoted
            state = await AgentState.updateAsync { current in
                current.engineSeen = finalSeen
                for k in Set(initialNoted.keys).union(finalNoted.keys) {
                    if finalNoted[k] != initialNoted[k] {
                        current.engineNoted[k] = finalNoted[k]
                    }
                }
            }
        }
        // A game installed since, a CrossOver updated, or a temporary folder macOS emptied.
        if settings.gameMode { (await GameMode.keepAsync()).forEach { print($0) } }
        // A game that was closed since the last look: its four cache files are made the same.
        if settings.shaderCache { ShaderCache.keepAll().forEach { print($0) } }
        // What the Wine modules saw each game do, kept before a restart empties /tmp.
        if PadStore.exists {
            // Which game each exe is, for the modules in a CrossOver bottle.
            PadExes.keep()
            let installed = SteamGames.installed(extra: LocalGames.folders)
            let nameLookup = Dictionary(installed.map { ($0.appid, $0.name) }, uniquingKeysWith: { a, _ in a })
            if var pad = try? await PadStore.updateAsync({ _ = $0.absorbLog(names: { nameLookup }) }) {
                pad.writeConfig(presets: PadPresets.load())
                _ = await LocalBottleProfiles.syncAsync(store: pad, games: installed, bottles: Libraries.bottles())
                // What the store says of a newly installed game decides its XInput by default.
                if await pad.learnStore(installed) {
                    pad.writeConfig(presets: PadPresets.load())
                }
            }
        }

        let (catalogDir, manifest) = Catalog.active()
        let games = Catalog.games(in: catalogDir)
        events += await noteGames(games, catalog: catalogDir, version: manifest?.version ?? 0, settings: settings,
                                  state: &state, now: now)
        for kept in settings.kept {
            guard let game = games.first(where: { $0.name == kept.name }) else { continue }
            // Installed from the window only: it works for minutes (Game.byHand).
            guard game.byHand == nil else { continue }
            guard !(game.needsPrefix && kept.prefixes.isEmpty) else { continue }
            let folder = URL(fileURLWithPath: kept.folder)
            guard game.isRooted(at: folder) else { continue }
            var memory = state.games[kept.key] ?? GameMemory()
            let steam = SteamApp.of(folder: folder)
            if let steam, !steam.settled { continue } // Steam is still writing the game.
            let build = steam?.buildid ?? ""
            let catalog = manifest?.version ?? 0
            let changed = memory.build != build || memory.catalog != catalog
            // The fix goes back into the game's folder whatever runs the game:
            // where it runs is the user's to check, and the window says what
            // each fix requires.
            guard changed || everything || now.timeIntervalSince(memory.checked) > recheck else { continue }
            if isRunning(game) { continue } // Looked at again once it is closed.

            let look = game.needsPrefix
                ? Fixer.Look(state: await Fixer.status(game, folder: folder, prefixes: kept.prefixes, catalog: catalogDir))
                : await Fixer.look(game, folder: folder, prefix: nil, catalog: catalogDir)
            let word = look.state
            // A fix for a macOS game's app that its installer will not install
            // here: an executable changed outside MacGameFix, patched or not, or
            // a Mac the fix is not for. Running it would only fail again.
            let refused = word == .blocked || (word == .half && game.inApp)
            var event: AgentEvent?
            if word == .installed {
                if memory.state != "installed" && !memory.state.isEmpty {
                    event = AgentEvent(date: now, game: game.name, message: "The fix is in place.", failed: false)
                }
            } else if word == .noCarrier {
                event = failure(game, now, "The installer found nothing in the game folder for the fix to ride on.",
                                output: [], catalog: catalog)
            } else if refused {
                // Not a failure of the fix, and nothing to report: the user is
                // told the installer's reason once a build, and the window
                // shows it beside the game.
                if memory.state != "blocked" || memory.build != build {
                    event = AgentEvent(date: now, game: game.name,
                                       message: look.note ?? "The installer cannot install the fix here.", failed: false)
                }
            } else if word == .noRecipe {
                // A fix made for each build of the game, and none for this one
                // in the catalog yet: nothing to run and nothing to report, said
                // once a build. A newer catalog makes `changed` true, and the
                // look after it installs.
                if memory.state != "norecipe" || memory.build != build {
                    event = AgentEvent(date: now, game: game.name,
                                       message: "No recipe for this build yet; MacGameFix puts it back when one arrives.",
                                       failed: false)
                }
            } else {
                let out = Collected()
                let code = await Fixer.run(game, folder: folder, prefixes: kept.prefixes, catalog: catalogDir, []) {
                    out.add($0)
                }
                let after = await Fixer.status(game, folder: folder, prefixes: kept.prefixes, catalog: catalogDir)
                if code == 0 && after == .installed {
                    let message = word == .outdated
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
                memory.state = after == .installed ? "installed" : "failed"
            }
            if word == .installed { memory.state = "installed" }
            if word == .noCarrier { memory.state = "failed" }
            if word == .noRecipe { memory.state = "norecipe" }
            if refused { memory.state = "blocked" }
            memory.build = build
            memory.catalog = catalog
            memory.checked = now
            let gameKey = kept.key
            let updatedMemory = memory
            state = await AgentState.updateAsync { $0.games[gameKey] = updatedMemory }
            if let event { events.append(event) }
        }
        if !events.isEmpty {
            let recorded = events
            _ = await AgentState.updateAsync { current in
                for e in recorded { current.record(e) }
            }
        }
        if notify { for e in events { Notifier.post(e) } }
        return events
    }

    static func failure(_ game: Game, _ now: Date, _ problem: String, output: [String], catalog: Int) -> AgentEvent {
        AgentEvent(date: now, game: game.name, message: problem, failed: true,
                   report: Report.url(game: game.name, problem: problem, output: output, catalog: catalog).absoluteString)
    }

    /// The LaunchAgent's process: a menu bar item, and a pass every two
    /// minutes, for as long as it runs. Quitting it from the menu ends it until
    /// the next login, or until the window opens again.
    @MainActor
    static func runForever() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = MenuBarAgent()
        app.delegate = delegate
        app.run()
        exit(0)
    }
}

// MARK: - Signed catalogs

enum Updater {
    /// The key catalogs are signed with (Ed25519). Its private half stays with
    /// whoever publishes the releases; build-app.sh signs with it.
    static let publicKey = "Sbhi1/RDnZXimFuFHqskaAkEABp+Uuigo/uIscg19SU="
    static var releases: URL {
        let tag = Bundle.main.object(forInfoDictionaryKey: "MacGameFixPrereleaseTag") as? String ?? ""
        let suffix = tag.isEmpty ? "latest" : "tags/" + tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
        return URL(string: "https://api.github.com/repos/MathiasKowoll/MacGameFix/releases/" + suffix)!
    }

    enum Failure: LocalizedError {
        case missing(String), signature, hash(String), unsafe(String), app(String)
        var errorDescription: String? {
            switch self {
            case .missing(let s): return "the release has no \(s)"
            case .signature: return "catalog.json is not signed with MacGameFix's key"
            case .hash(let s): return "\(s) does not match the signed catalog"
            case .unsafe(let s): return "the catalog names a file it may not: \(s)"
            case .app(let v): return "the new fixes need MacGameFix \(v) or later"
            }
        }
    }

    /// Where the agent looks, and the key it trusts: the latest release and
    /// Updater.publicKey, unless a debug build names a folder and a test key.
    static var source: URL? {
        #if DEBUG
        ProcessInfo.processInfo.environment["MACGAMEFIX_CATALOG_SOURCE"].map { URL(fileURLWithPath: $0) }
        #else
        nil
        #endif
    }
    static var key: String {
        #if DEBUG
        ProcessInfo.processInfo.environment["MACGAMEFIX_CATALOG_PUBKEY"] ?? publicKey
        #else
        publicKey
        #endif
    }

    private static func validSignature(_ signature: Data, for manifestData: Data, key: String) -> Bool {
        guard let raw = Data(base64Encoded: key),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
        else { return false }
        let decoded = Data(base64Encoded: String(decoding: signature, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? signature
        return publicKey.isValidSignature(decoded, for: manifestData)
    }

    /// Reads a regular file without following symlinks (`O_NOFOLLOW`), failing closed
    /// on symlinks, non-regular files, oversized payloads, or any I/O error.
    static func readRegularFileNoFollow(_ url: URL, maxBytes: Int = 128 * 1024 * 1024) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= Int64(maxBytes) else { return nil }
        let total = Int(st.st_size)
        var data = Data(count: total)
        var offset = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return total == 0 }
            while offset < total {
                let n = read(fd, base.advanced(by: offset), total - offset)
                if n > 0 {
                    offset += n
                } else if n == 0 {
                    return false
                } else if errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard ok else { return nil }
        var extra: UInt8 = 0
        guard read(fd, &extra, 1) == 0 else { return nil }
        return data
    }

    /// Writes verified in-memory bytes directly into an ephemeral private directory without following symlinks.
    private static func writeVerifiedFile(_ data: Data, to url: URL, mode: mode_t) -> Bool {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let ok = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return data.isEmpty }
            var offset = 0
            while offset < data.count {
                let n = write(fd, base.advanced(by: offset), data.count - offset)
                if n > 0 {
                    offset += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard ok, fchmod(fd, mode) == 0 else { return false }
        return true
    }

    /// Loads and cryptographically verifies a catalog directory (`O_NOFOLLOW` + Ed25519 + SHA-256)
    /// into memory immediately before reading/executing its contents. Fails closed on any error.
    static func loadVerifiedCatalog(dir: URL, kind: CatalogKind,
                                    assetFilter: ((String) -> Bool)? = nil,
                                    retainAssets: Bool = true)
        -> (manifest: CatalogManifest, files: [String: Data])? {
        let fm = FileManager.default
        let resolvedDir: URL
        if dir.lastPathComponent == "current" {
            let store = kind.store
            let resolvedStore = store.resolvingSymlinksInPath().standardizedFileURL.path
            let candidate = dir.resolvingSymlinksInPath().standardizedFileURL
            if dir.standardizedFileURL.path.hasPrefix(store.standardizedFileURL.path + "/") {
                guard candidate.path.hasPrefix(resolvedStore + "/") else { return nil }
            }
            resolvedDir = candidate
        } else {
            var dirSt = stat()
            guard lstat(dir.path, &dirSt) == 0, (dirSt.st_mode & S_IFMT) == S_IFDIR else { return nil }
            resolvedDir = dir.standardizedFileURL
        }
        var resolvedSt = stat()
        guard lstat(resolvedDir.path, &resolvedSt) == 0,
              (resolvedSt.st_mode & S_IFMT) == S_IFDIR else { return nil }

        let manifestFile = "\(kind.stem).json"
        let sigFile = "\(kind.stem).json.sig"
        guard let manifestData = readRegularFileNoFollow(resolvedDir.appendingPathComponent(manifestFile)),
              let manifest = try? JSONDecoder().decode(CatalogManifest.self, from: manifestData) else {
            return nil
        }
        guard !Catalog.versionLess(Catalog.appVersion, manifest.minimumApp) else { return nil }

        let isBundled = Bundle.main.resourceURL
            .map { $0.resolvingSymlinksInPath().standardizedFileURL.path == resolvedDir.path } ?? false

        if !isBundled {
            guard let sigData = readRegularFileNoFollow(resolvedDir.appendingPathComponent(sigFile), maxBytes: 4096) else {
                return nil
            }
            var verifyKey = publicKey
            #if DEBUG
            if let pinned = readRegularFileNoFollow(resolvedDir.appendingPathComponent(".debug-pubkey"), maxBytes: 256) {
                let text = String(decoding: pinned, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { verifyKey = text }
            } else if ProcessInfo.processInfo.environment["MACGAMEFIX_CATALOG_PUBKEY"] != nil {
                verifyKey = key
            }
            #endif
            guard validSignature(sigData, for: manifestData, key: verifyKey) else { return nil }

            var allowed = Set(manifest.files.keys).union([manifestFile, sigFile])
            #if DEBUG
            allowed.insert(".debug-pubkey")
            #endif
            guard let present = try? fm.contentsOfDirectory(atPath: resolvedDir.path),
                  Set(present).isSubset(of: allowed) else { return nil }
        }

        var loaded: [String: Data] = [:]
        for (name, sum) in manifest.files {
            if let assetFilter, !assetFilter(name) { continue }
            guard !name.contains("/"), !name.hasPrefix("."), name != manifestFile, name != sigFile else { return nil }
            guard let data = readRegularFileNoFollow(resolvedDir.appendingPathComponent(name)),
                  hex(SHA256.hash(data: data)) == sum else { return nil }
            if retainAssets { loaded[name] = data }
        }
        return (manifest, loaded)
    }

    /// Re-verifies an on-disk catalog before trusting any manifests or assets in it.
    static func verifyInstalled(dir: URL, kind: CatalogKind, manifest: CatalogManifest? = nil) -> Bool {
        guard let verified = loadVerifiedCatalog(dir: dir, kind: kind, retainAssets: false) else { return false }
        if let manifest { return verified.manifest == manifest }
        return true
    }

    /// Stages verified assets into a private `0700` directory and executes the verified
    /// script bytes directly over `/bin/bash -s` stdin without passing writable script paths.
    static func runVerifiedScript(named scriptName: String,
                                  in catalog: URL,
                                  kind: CatalogKind,
                                  assetFilter: ((String) -> Bool)? = nil,
                                  arguments: [String],
                                  environment: [String: String],
                                  onLine: @escaping @Sendable (String) -> Void) async -> Int32 {
        let filter: ((String) -> Bool)? = assetFilter.map { extraFilter in
            { $0 == scriptName || extraFilter($0) }
        }
        guard let verified = loadVerifiedCatalog(dir: catalog, kind: kind, assetFilter: filter),
              let rawScript = verified.files[scriptName] else {
            onLine("refused: could not verify \(scriptName) in \(kind.noun) catalog")
            return 1
        }
        let fm = FileManager.default
        let stageDir = GameMode.temporary.appendingPathComponent("mgf-run-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            onLine("refused: could not prepare staging folder: \(error.localizedDescription)")
            return 1
        }
        defer { try? fm.removeItem(at: stageDir) }
        guard chmod(stageDir.path, 0o700) == 0 else {
            onLine("refused: could not lock staging folder permissions")
            return 1
        }

        for (name, data) in verified.files where name != scriptName {
            let mode: mode_t = (name.hasSuffix(".sh") || !name.contains(".")) ? 0o700 : 0o644
            guard writeVerifiedFile(data, to: stageDir.appendingPathComponent(name), mode: mode) else {
                onLine("refused: could not stage verified asset \(name)")
                return 1
            }
        }

        let shim = Data("""
        dirname() {
          if [ "${1:-}" = "$0" ] || { [ "${1:-}" = "--" ] && [ "${2:-}" = "$0" ]; }; then
            printf '%s\\n' "${MGVF_SCRIPT_DIR:-.}"
          else
            command dirname "$@"
          fi
        }

        """.utf8)
        var stdinData = Data(capacity: shim.count + rawScript.count)
        stdinData.append(shim)
        stdinData.append(rawScript)

        var env = environment
        env["MGVF_SCRIPT_DIR"] = stageDir.path
        return await runStreaming("/bin/bash", ["-s", "--"] + arguments, stdin: stdinData, environment: env, onLine: onLine)
    }

    /// Stages a verified catalog directory into a private `0700` folder for secondary consumers
    /// (such as `MGVF_MODULES`), returning `nil` if verification fails.
    static func stageVerifiedCatalog(dir: URL, kind: CatalogKind,
                                     assetFilter: ((String) -> Bool)? = nil) -> URL? {
        guard let verified = loadVerifiedCatalog(dir: dir, kind: kind, assetFilter: assetFilter) else { return nil }
        let fm = FileManager.default
        let stageDir = GameMode.temporary.appendingPathComponent("mgf-stage-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return nil
        }
        guard chmod(stageDir.path, 0o700) == 0 else {
            try? fm.removeItem(at: stageDir)
            return nil
        }
        for (name, data) in verified.files {
            let mode: mode_t = (name.hasSuffix(".sh") || !name.contains(".")) ? 0o700 : 0o644
            guard writeVerifiedFile(data, to: stageDir.appendingPathComponent(name), mode: mode) else {
                try? fm.removeItem(at: stageDir)
                return nil
            }
        }
        return stageDir
    }

    /// The release's manifest of one kind, its signature checked, and where its zip is.
    private static func signedManifest(_ kind: CatalogKind, _ source: URL?, key: String) async throws
        -> (manifest: CatalogManifest, data: Data, signature: Data, zip: URL) {
        let (manifestURL, signatureURL, zipURL) = try await assets(kind, source)
        let manifestData = try await fetch(manifestURL)
        let signature = try await fetch(signatureURL)
        guard validSignature(signature, for: manifestData, key: key) else { throw Failure.signature }
        return (try JSONDecoder().decode(CatalogManifest.self, from: manifestData), manifestData, signature, zipURL)
    }

    /// The version of a newer catalog this app can take and what it says it brings,
    /// its signature checked but nothing downloaded or installed; nil when the fixes
    /// are up to date.
    static func check(_ kind: CatalogKind = .fixes, from source: URL? = Updater.source,
                      publicKey key: String = Updater.key) async throws -> (version: Int, notes: String?)? {
        let (manifest, _, _, _) = try await signedManifest(kind, source, key: key)
        guard manifest.version > (Catalog.active(kind).manifest?.version ?? 0) else { return nil }
        guard !Catalog.versionLess(Catalog.appVersion, manifest.minimumApp) else {
            throw Failure.app(manifest.minimumApp)
        }
        return (manifest.version, manifest.notes)
    }

    /// Takes a newer catalog of one kind from the latest release, or from
    /// `source`: a folder holding catalog.json, catalog.json.sig and catalog.zip
    /// (modules.json and so on for the Wine modules), for the tests. Returns a
    /// line saying what happened.
    @discardableResult
    static func update(_ kind: CatalogKind = .fixes, from source: URL? = Updater.source,
                       publicKey key: String = Updater.key) async throws -> String {
        let (manifest, manifestData, signatureData, zipURL) = try await signedManifest(kind, source, key: key)
        let active = Catalog.active(kind).manifest?.version ?? 0
        guard manifest.version > active else { return "The \(kind.noun) are up to date (catalog \(active))." }
        guard !Catalog.versionLess(Catalog.appVersion, manifest.minimumApp) else {
            throw Failure.app(manifest.minimumApp)
        }
        let zip = try await fetch(zipURL)
        guard hex(SHA256.hash(data: zip)) == manifest.zipSHA256 else { throw Failure.hash("catalog.zip") }

        let fm = FileManager.default
        let store = kind.store
        try fm.createDirectory(at: store, withIntermediateDirectories: true)
        let staging = store.appendingPathComponent(".staging-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let zipFile = staging.appendingPathComponent("catalog.zip")
        try zip.write(to: zipFile)
        let files = staging.appendingPathComponent("files")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zipFile.path, files.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw Failure.hash("catalog.zip") }

        // Exactly the files the signed catalog names, flat, each with its hash.
        let present = Set((try? fm.contentsOfDirectory(atPath: files.path)) ?? [])
        for name in present where manifest.files[name] == nil { throw Failure.unsafe(name) }
        for (name, sum) in manifest.files {
            guard !name.contains("/"), !name.hasPrefix("."), name != "\(kind.stem).json" else { throw Failure.unsafe(name) }
            guard let data = fm.contents(atPath: files.appendingPathComponent(name).path),
                  hex(SHA256.hash(data: data)) == sum else { throw Failure.hash(name) }
            if name.hasPrefix("install-") && name.hasSuffix(".sh") {
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: files.appendingPathComponent(name).path)
            }
        }
        try manifestData.write(to: files.appendingPathComponent("\(kind.stem).json"))
        try signatureData.write(to: files.appendingPathComponent("\(kind.stem).json.sig"))
        #if DEBUG
        if key != publicKey {
            let pinURL = files.appendingPathComponent(".debug-pubkey")
            try Data(key.utf8).write(to: pinURL)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pinURL.path)
        }
        #endif

        // Serialize catalog swaps across processes; never delete an existing verified version directory.
        let catalogLock = store.appendingPathComponent(".catalog.lock")
        try await FileLock.withExclusiveLockAsync(for: catalogLock, lockURL: catalogLock) {
            let fm = FileManager.default
            let target = store.appendingPathComponent(String(manifest.version))
            if loadVerifiedCatalog(dir: target, kind: kind, retainAssets: false) == nil {
                if fm.fileExists(atPath: target.path) {
                    let stale = staging.appendingPathComponent("stale-\(UUID().uuidString)")
                    try fm.moveItem(at: target, to: stale)
                }
                try fm.moveItem(at: files, to: target)
            }
            let link = store.appendingPathComponent(".current-\(UUID().uuidString)")
            guard symlink(String(manifest.version), link.path) == 0 else {
                throw Failure.missing("a place to put the catalog")
            }
            let currentLink = store.appendingPathComponent("current")
            guard rename(link.path, currentLink.path) == 0 else {
                _ = unlink(link.path)
                throw Failure.missing("a place to put the catalog")
            }
            // Keep the one before, for a look back; drop the rest.
            let versions = ((try? fm.contentsOfDirectory(atPath: store.path)) ?? [])
                .compactMap(Int.init).sorted(by: >)
            for old in versions.dropFirst(2) {
                try? fm.removeItem(at: store.appendingPathComponent(String(old)))
            }
        }
        return kind == .fixes ? "New fixes installed: catalog \(manifest.version)."
            : "New Wine modules installed: catalog \(manifest.version)."
    }

    private static func assets(_ kind: CatalogKind, _ source: URL?) async throws -> (URL, URL, URL) {
        let stem = kind.stem
        if let source {
            return (source.appendingPathComponent("\(stem).json"), source.appendingPathComponent("\(stem).json.sig"),
                    source.appendingPathComponent("\(stem).zip"))
        }
        let release = try await release()
        func named(_ n: String) throws -> URL {
            guard let a = release.assets.first(where: { $0.name == n }) else { throw Failure.missing(n) }
            return a.browser_download_url
        }
        return (try named("\(stem).json"), try named("\(stem).json.sig"), try named("\(stem).zip"))
    }

    /// A release as GitHub's API gives it: what the catalogs and the app (AppUpdate.swift)
    /// read of it.
    struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String?
        let html_url: URL?
        /// The release's notes, in Markdown.
        let body: String?
        let assets: [Asset]
    }

    private static let asked = NSLock()
    private static var answers: [URL: (at: Date, release: Release)] = [:]

    /// What GitHub says of a release, asked once for everything one pass wants of it:
    /// the answer is kept for a minute. An address without an account gets 60 answers
    /// an hour, and one GitHub answers with "not modified" counts as any other
    /// (measured 2026-11-17: x-ratelimit-used went from 2 to 3 on a 304).
    static func release(at url: URL = releases) async throws -> Release {
        if let kept = asked.withLock({ answers[url] }), Date().timeIntervalSince(kept.at) < 60 { return kept.release }
        let release = try JSONDecoder().decode(Release.self, from: try await fetch(url))
        asked.withLock { answers[url] = (Date(), release) }
        return release
    }

    static func fetch(_ url: URL) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf: url) }
        var request = URLRequest(url: url)
        request.setValue("MacGameFix/\(Catalog.appVersion)", forHTTPHeaderField: "User-Agent")
        // Nothing here is a session: a cookie a server sets is neither kept nor sent back.
        request.httpShouldHandleCookies = false
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.missing(url.lastPathComponent) }
        return data
    }

    static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    /// For the release: a catalog folder (the app's Resources) becomes
    /// catalog.zip, catalog.json naming every file and the zip's hash, and the
    /// signature of catalog.json with the private key at `keyFile`; modules.zip
    /// and the rest for the Wine modules.
    static func makeRelease(_ kind: CatalogKind = .fixes, from resources: URL, to out: URL, keyFile: URL,
                            version: Int, minimumApp: String, names: [String], notes: String? = nil) throws {
        let fm = FileManager.default
        let stem = kind.stem
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let flat = out.appendingPathComponent(stem)
        try? fm.removeItem(at: flat)
        try fm.createDirectory(at: flat, withIntermediateDirectories: true)
        var files: [String: String] = [:]
        for name in names {
            let data = try Data(contentsOf: resources.appendingPathComponent(name))
            try data.write(to: flat.appendingPathComponent(name))
            files[name] = hex(SHA256.hash(data: data))
        }
        let zip = out.appendingPathComponent("\(stem).zip")
        try? fm.removeItem(at: zip)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", flat.path, zip.path]
        try ditto.run()
        ditto.waitUntilExit()
        try? fm.removeItem(at: flat)
        let manifest = CatalogManifest(version: version, minimumApp: minimumApp, files: files,
                                       zipSHA256: hex(SHA256.hash(data: try Data(contentsOf: zip))), notes: notes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: out.appendingPathComponent("\(stem).json"))
        let keyText = try String(contentsOf: keyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = Data(base64Encoded: keyText) else { throw Failure.signature }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
        try (try key.signature(for: manifestData)).base64EncodedString()
            .write(to: out.appendingPathComponent("\(stem).json.sig"), atomically: true, encoding: .utf8)
    }
}

// MARK: - A report the user sends

enum Report {
    static let newIssue = "https://github.com/MathiasKowoll/MacGameFix/issues/new"
    /// The most text, in UTF-8 bytes, a filled-in issue's address carries in one field.
    static let longest = 5000

    /// GitHub's new-issue page for a fix that failed, filled in. Nothing is sent
    /// until the user, signed in to GitHub, reads it and presses Submit.
    static func url(game: String, problem: String, output: [String], catalog: Int) -> URL {
        let mac = ProcessInfo.processInfo.operatingSystemVersion
        var tail = output.suffix(60).map(scrub)
        var body = ""
        func compose() {
            body = """
            **Game:** \(game)
            **What happened:** \(problem)
            **MacGameFix:** \(Catalog.appVersion), catalog \(catalog)
            **macOS:** \(mac.majorVersion).\(mac.minorVersion).\(mac.patchVersion)

            **Installer output:**
            ```
            \(tail.joined(separator: "\n"))
            ```

            _Please say which runner you use (CrossOver, CrossOver Preview, NotProton), or that it is a macOS game, and what the game shows._
            """
        }
        compose()
        // GitHub reads a long address badly: keep the newest lines that fit.
        while body.utf8.count > longest && !tail.isEmpty {
            tail.removeFirst()
            compose()
        }
        var c = URLComponents(string: newIssue)!
        c.queryItems = [URLQueryItem(name: "title", value: "\(game): \(problem)"), URLQueryItem(name: "body", value: body)]
        return c.url!
    }

    /// The installer's output without the user in it: the home folder, the
    /// account and full names, and this Mac's serial number.
    static func scrub(_ line: String) -> String {
        var s = line.replacingOccurrences(of: Paths.home.path, with: "~")
        s = s.replacingOccurrences(of: FileManager.default.homeDirectoryForCurrentUser.path, with: "~")
        for name in [NSUserName(), NSFullUserName()] where name.count >= 3 {
            s = s.replacingOccurrences(of: name, with: "<user>")
        }
        if let serial = serialNumber(), !serial.isEmpty { s = s.replacingOccurrences(of: serial, with: "<serial>") }
        return s
    }

    static func serialNumber() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, "IOPlatformSerialNumber" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }
}

// MARK: - Notifications

/// The agent's voice. A failure carries a button that opens the filled-in
/// report; nothing else happens until the user presses it.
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

    /// From the window, which never started the agent's voice: asks for the permission the agent
    /// would have asked for, then says it. Without the permission nothing is shown.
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
    static let label = "io.github.macgamefix.agent"
    static var plist: URL { Paths.home.appendingPathComponent("Library/LaunchAgents/\(label).plist") }
    static var enabled: Bool { FileManager.default.fileExists(atPath: plist.path) }

    /// The job: started at login in the user's graphical session, started
    /// again if it crashes, and left stopped when the user quits it.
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

    /// Whether the installed job is the one this app would write: an older
    /// one, or one pointing at a moved app, is written again.
    static func isCurrent(executable: String) -> Bool {
        NSDictionary(contentsOf: plist) == job(executable: executable)
    }

    static func enable(executable: String) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        try job(executable: executable).write(to: plist)
        launchctl(["bootstrap", "gui/\(getuid())", plist.path])
    }

    /// Starts the job if it is loaded and not running, as after Quit.
    static func start() {
        launchctl(["kickstart", "gui/\(getuid())/\(label)"])
    }

    static func disable() {
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: plist)
    }

    @discardableResult
    private static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}
