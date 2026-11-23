// Persistent settings, release-note formatting, and update wording shared by app and agent.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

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
