// Persistent settings, release-note formatting, and update wording shared by app and agent.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

extension KeyedDecodingContainer {
    /// Missing settings use their declared default; malformed values still throw.
    func decodeOrDefault<T: Decodable>(_ key: Key, _ fallback: T) throws -> T {
        try decodeIfPresent(T.self, forKey: key) ?? fallback
    }
}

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
    /// Suppress AWDL automatically whenever a non-excluded CrossOver/NotProton game process runs
    /// (in addition to macOS Game Mode), restoring AWDL immediately when the game exits.
    var awdlOnGameProcess = true
    /// Lowercased executable names (or canonical paths) excluded from process-based AWDL suppression.
    var awdlExcludedGames: [String] = []
    /// Games also lists the fixes still being tested: games.json's "testing" table.
    var testingFixes = false
    /// Each NotProton game's compiled shaders are kept whole (ShaderCache.swift).
    var shaderCache = true
    /// The notice above the tabs that NotProton's plugins are not installed was sent away.
    var pluginsNoticeOff = false
    /// Limit unfocused CrossOver/NotProton games' Metal FPS and optionally move CPU to E-cores.
    var backgroundLimit = false
    var backgroundLimitFPS = 10
    var backgroundLimitECores = true
    /// Ease forced fan override back to macOS automatic while an opted-in game is in the background.
    var fansBackgroundAuto = true
    /// Local FSR 4 (fsr4-native-macos) D3DMetal consolidation.
    var fsr4 = false
    var fsr4Root = ""
    var fsr4Profile = FSR4.Profile.int8Lite.rawValue
    var fsr4Sharpness = 0.4
    var fsr4RCAS = true

    /// Use macOS 27 Liquid Glass UI surfaces and controls.
    var liquidGlass = true

    init() {}

    // Fields a later version added are absent from an older file: read what is there.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kept = try c.decodeOrDefault(.kept, kept)
        updates = try c.decodeOrDefault(.updates, updates)
        askFirst = try c.decodeOrDefault(.askFirst, askFirst)
        modulesUpdates = try c.decodeOrDefault(.modulesUpdates, modulesUpdates)
        modulesAskFirst = try c.decodeOrDefault(.modulesAskFirst, modulesAskFirst)
        appUpdates = try c.decodeOrDefault(.appUpdates, appUpdates)
        updateMinutes = try c.decodeOrDefault(.updateMinutes, updateMinutes)
        modulesKept = try c.decodeOrDefault(.modulesKept, modulesKept)
        modulesDeclined = try c.decodeOrDefault(.modulesDeclined, modulesDeclined)
        rosettaKept = try c.decodeOrDefault(.rosettaKept, rosettaKept)
        rosettaDeclined = try c.decodeOrDefault(.rosettaDeclined, rosettaDeclined)
        modulesNewBuilds = try c.decodeOrDefault(.modulesNewBuilds, modulesNewBuilds)
        seen = try c.decodeOrDefault(.seen, seen)
        padBattery = try c.decodeOrDefault(.padBattery, padBattery)
        batteryIcon = try c.decodeOrDefault(.batteryIcon, batteryIcon)
        gameMode = try c.decodeOrDefault(.gameMode, gameMode)
        suppressAWDL = try c.decodeOrDefault(.suppressAWDL, suppressAWDL)
        awdlOnGameProcess = try c.decodeOrDefault(.awdlOnGameProcess, awdlOnGameProcess)
        awdlExcludedGames = try c.decodeOrDefault(.awdlExcludedGames, awdlExcludedGames)
        testingFixes = try c.decodeOrDefault(.testingFixes, testingFixes)
        shaderCache = try c.decodeOrDefault(.shaderCache, shaderCache)
        pluginsNoticeOff = try c.decodeOrDefault(.pluginsNoticeOff, pluginsNoticeOff)
        backgroundLimit = try c.decodeOrDefault(.backgroundLimit, backgroundLimit)
        backgroundLimitFPS = try c.decodeOrDefault(.backgroundLimitFPS, backgroundLimitFPS)
        backgroundLimitECores = try c.decodeOrDefault(.backgroundLimitECores, backgroundLimitECores)
        fansBackgroundAuto = try c.decodeOrDefault(.fansBackgroundAuto, fansBackgroundAuto)
        fsr4 = try c.decodeOrDefault(.fsr4, fsr4)
        fsr4Root = try c.decodeOrDefault(.fsr4Root, fsr4Root)
        fsr4Profile = try c.decodeOrDefault(.fsr4Profile, fsr4Profile)
        fsr4Sharpness = try c.decodeOrDefault(.fsr4Sharpness, fsr4Sharpness)
        fsr4RCAS = try c.decodeOrDefault(.fsr4RCAS, fsr4RCAS)
        liquidGlass = try c.decodeOrDefault(.liquidGlass, liquidGlass)
    }

    private static func resolvePath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    /// Whether the agent keeps an improvement in a CrossOver folder.
    func kept(_ part: EnginePart, _ path: String) -> Bool {
        let key = Self.resolvePath(path)
        func has(_ list: [String]) -> Bool { list.contains { Self.resolvePath($0) == key } }
        switch part {
        case .controls: return has(modulesKept)
        case .rosetta: return has(rosettaKept) || (has(modulesKept) && !has(rosettaDeclined))
        }
    }

    /// Whether the user took an improvement out of a CrossOver folder, which the agent then leaves alone.
    func declined(_ part: EnginePart, _ path: String) -> Bool {
        let key = Self.resolvePath(path)
        return (part == .controls ? modulesDeclined : rosettaDeclined).contains { Self.resolvePath($0) == key }
    }

    /// Kept from now on, or taken out and left alone.
    mutating func setKept(_ part: EnginePart, _ path: String, _ on: Bool) {
        let key = Self.resolvePath(path)
        switch part {
        case .controls:
            modulesKept.removeAll { Self.resolvePath($0) == key }
            modulesDeclined.removeAll { Self.resolvePath($0) == key }
            if on { modulesKept.append(key) } else { modulesDeclined.append(key) }
        case .rosetta:
            rosettaKept.removeAll { Self.resolvePath($0) == key }
            rosettaDeclined.removeAll { Self.resolvePath($0) == key }
            if on { rosettaKept.append(key) } else { rosettaDeclined.append(key) }
        }
    }

    static func read() throws -> AutoSettings {
        try FileLock.readJSON(Paths.settings, defaultValue: AutoSettings())
    }

    // Atomic replacement lets read-only callers take a snapshot without waiting for a writer.
    static func load() -> AutoSettings {
        do { return try read() }
        catch {
            NSLog("Could not read MacGameFix settings: %@", error.localizedDescription)
            return AutoSettings()
        }
    }

    static func loadAsync() async throws -> AutoSettings {
        try await FileLock.performIO { try read() }
    }

    @discardableResult
    static func updateAsync(_ mutate: @Sendable @escaping (inout AutoSettings) -> Void) async throws -> AutoSettings {
        try await FileLock.performIO {
            try FileLock.updateJSON(Paths.settings, defaultValue: AutoSettings(), mutate)
        }
    }
}

/// What an update brings, as its publisher wrote it: a catalog's notes, a line for
/// each thing, or a release's notes in Markdown.
enum Notes {
    /// The things it brings, one short line each: of a list, each item's bold lead
    /// ("- **Fans at full speed.** macOS raises…" gives "Fans at full speed.") or its
    /// first sentence; of plain lines, each line's first sentence. Headings, nested
    /// items and whatever follows the first `limit` are left out.
    static func highlights(_ text: String?, limit: Int = 4) -> [String] {
        let lines = (text ?? "").components(separatedBy: .newlines)
        let items = lines.filter { $0.hasPrefix("- ") || $0.hasPrefix("* ") }.map { String($0.dropFirst(2)) }
        let plain = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix(" ") }
        return (items.isEmpty ? plain : items).compactMap { item -> String? in
            var lead = item.trimmingCharacters(in: .whitespaces)
            if lead.hasPrefix("**"), let end = lead.dropFirst(2).range(of: "**") {
                lead = String(lead.dropFirst(2)[..<end.lowerBound])
            } else if let stop = lead.range(of: ". ") {
                lead = String(lead[..<stop.upperBound])
            }
            lead = lead.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespaces)
            return lead.isEmpty ? nil : lead
        }.prefix(limit).map { $0 }
    }

    /// The same in one line, for a notification.
    static func line(_ text: String?) -> String {
        highlights(text, limit: 3).map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")
    }
}

/// What Settings › Updates and the notice above the tabs say, in one place: the
/// window and --updates-report, which the tests read, have the same words.
enum UpdateWords {
    /// A catalog in use: its version, which is the moment it was made, and that day.
    static func catalog(_ version: Int) -> String {
        guard version > 0 else { return "no catalog" }
        let day = Date(timeIntervalSince1970: TimeInterval(version)).formatted(date: .abbreviated, time: .omitted)
        return "catalog \(version), of \(day)"
    }

    /// What the notice's one button does. Relaunch belongs to a new MacGameFix alone:
    /// it shows once that app is downloaded and checked and no catalog waits, and it
    /// always shows then. New fixes and Wine modules never ask for one: they are in use
    /// as soon as they are taken. With a catalog waiting beside the app, Update comes
    /// first and takes it, and Relaunch follows. A new MacGameFix this copy cannot put
    /// in its own place, with nothing else waiting, has no button but What's New.
    enum Step: String { case relaunch = "Relaunch", update = "Update", nothing = "none" }

    static func step(catalogsWait: Bool, appReady: Bool, appCannot: Bool) -> Step {
        if appReady && !catalogsWait { return .relaunch }
        return catalogsWait || !appCannot ? .update : .nothing
    }

    /// The notice's line: `parts` is what waits, `ready` the downloaded app's version.
    static func notice(_ step: Step, parts: [String], ready: String?) -> String {
        if step == .relaunch, let ready { return "MacGameFix \(ready) is ready. Relaunch to finish updating." }
        return "An update is available: \(parts.joined(separator: ", "))."
    }

    /// When anything new was last looked for, as Settings says it.
    static func looked(_ date: Date?) -> String {
        date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Not yet"
    }

    /// A choice or a value with its first letter raised: "Every hour".
    static func raised(_ words: String) -> String { words.prefix(1).uppercased() + words.dropFirst() }

    /// The games on this Mac whose fix is installed and has a newer build in the catalog
    /// in use: the window's second notice, and the agent's notification.
    static func behind(_ names: [String]) -> String {
        "A newer fix is ready for: \(names.joined(separator: ", "))."
    }

    /// The games on this Mac that a catalog brought a first fix for: the agent's notification.
    static func added(_ names: [String]) -> String {
        "MacGameFix now has a fix for: \(names.joined(separator: ", ")), on this Mac."
    }
}
