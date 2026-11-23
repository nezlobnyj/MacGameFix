// MacGameFix's core: running an installer, the table of games, and finding the
// game folders and prefixes. The window (MacGameFix.swift) and the background
// agent (Automation.swift) both use exactly this.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SwiftUI

// MARK: - Paths

enum Paths {
    /// The user's home. MACGAMEFIX_HOME stands in for it in the automation
    /// tests, since Foundation reads the home from the account, not from $HOME.
    static let home: URL = ProcessInfo.processInfo.environment["MACGAMEFIX_HOME"]
        .map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser
    /// What the app and the agent keep: settings, the agent's state, catalogs.
    static var support: URL { home.appendingPathComponent("Library/Application Support/MacGameFix") }
    static var catalogs: URL { support.appendingPathComponent("catalog") }
    /// The Wine modules' catalogs, kept apart from the fixes'.
    static var modules: URL { support.appendingPathComponent("modules") }
    static var settings: URL { support.appendingPathComponent("automatic.json") }
    static var state: URL { support.appendingPathComponent("agent-state.json") }
    static var installLock: URL { support.appendingPathComponent("installer.lock") }
    /// The original executables of the macOS games whose app a fix changes.
    static var appBackup: URL { support.appendingPathComponent("app-backup") }
}

// MARK: - Running an installer

/// Collects bytes into lines across reads. A read can end in the middle of a
/// line, and handing that half to the log splits one message into two.
final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func take(_ chunk: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        var lines: [String] = []
        while let nl = data.firstIndex(of: 0x0A) {
            let line = data[data.startIndex..<nl]
            lines.append(String(decoding: line, as: UTF8.self))
            data.removeSubrange(data.startIndex...nl)
        }
        return lines
    }

    func flush() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard !data.isEmpty else { return nil }
        defer { data.removeAll() }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Runs a command, delivering each output line as it arrives, and returns the
/// exit status (-1 when it could not be started).
func runStreaming(_ executable: String, _ arguments: [String],
                          stdin: Data? = nil,
                          environment extra: [String: String],
                          onLine: @escaping @Sendable (String) -> Void) async -> Int32 {
    await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        // The installers phrase their advice for a window rather than a
        // terminal when this is set -- and bottles.sh then insists on being told
        // which prefix, which is the behaviour wanted from any program.
        env["MGVF_FRONTEND"] = "app"
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        for (k, v) in extra { env[k] = v }
        proc.environment = env

        let inPipe = stdin != nil ? Pipe() : nil
        if let inPipe { proc.standardInput = inPipe }
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        let buffer = LineBuffer()
        // The process can end before its last lines are read from the pipe, and
        // ending the run there lost them: with a game running on the Mac, 11
        // runs in 200 of a two-line script, and 9 --status runs in 30 of an
        // installed fix, read as "Cannot be fixed here" (measured 2026-10-23).
        // The run ends once the process has exited and the pipe is read to its
        // end, or a second after the exit, for a program the installer started
        // that keeps the pipe open.
        let end = RunEnd()
        @Sendable func finish() {
            guard let code = end.finished() else { return }
            pipe.fileHandleForReading.readabilityHandler = nil
            if let tail = buffer.flush(), !tail.isEmpty { onLine(tail) }
            cont.resume(returning: code)
        }
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; end.read(); finish(); return }
            for line in buffer.take(chunk) { onLine(line) }
        }
        proc.terminationHandler = { finished in
            end.exited(finished.terminationStatus)
            finish()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { end.read(); finish() }
        }
        do {
            try proc.run()
            if let stdin, let writeHandle = inPipe?.fileHandleForWriting {
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = fcntl(writeHandle.fileDescriptor, F_SETNOSIGPIPE, 1)
                    _ = stdin.withUnsafeBytes { raw -> Bool in
                        guard let base = raw.baseAddress else { return true }
                        var offset = 0
                        while offset < stdin.count {
                            let n = write(writeHandle.fileDescriptor, base.advanced(by: offset), stdin.count - offset)
                            if n > 0 { offset += n }
                            else if n < 0 && errno == EINTR { continue }
                            else { return false }
                        }
                        return true
                    }
                    try? writeHandle.close()
                }
            }
        } catch {
            try? inPipe?.fileHandleForWriting.close()
            pipe.fileHandleForReading.readabilityHandler = nil
            proc.terminationHandler = nil
            onLine("could not start \(executable): \(error.localizedDescription)")
            cont.resume(returning: -1)
        }
    }
}

/// Whether a run is over: its process exited and its output read, in either
/// order, from the pipe's thread and the process's.
final class RunEnd: @unchecked Sendable {
    private let lock = NSLock()
    private var code: Int32?
    private var isRead = false
    private var done = false
    func exited(_ status: Int32) { lock.lock(); code = status; lock.unlock() }
    func read() { lock.lock(); isRead = true; lock.unlock() }
    /// The exit status, once, when both have come.
    func finished() -> Int32? {
        lock.lock(); defer { lock.unlock() }
        guard !done, isRead, let code else { return nil }
        done = true
        return code
    }
}

/// Lines collected from one run, safe to append from the pipe's thread.
final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ s: String) { lock.lock(); lines.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}

// MARK: - Model

/// One title, as build-app.sh wrote it into games.json.
struct Game: Decodable, Identifiable, Hashable {
    let name: String
    let exe: String
    /// Other executables the title runs as (Mortal Kombat 11's DirectX 11 one);
    /// absent from catalogs older than the field.
    let alsoRuns: [String]?
    /// The logs the fix's DLL writes beside itself while the game runs, by name
    /// (an installer's MGVF-LOG line); absent from catalogs older than the field.
    let logs: [String]?
    /// The improvements (EnginePart) the fix needs in the CrossOver that runs the game,
    /// from the installer's MGVF-NEEDS line; absent from catalogs older than the field.
    let improvements: [String]?
    /// "registry" for a fix in the prefix that writes registry values alone; empty, or
    /// absent from older catalogs, for one that puts DLLs there too.
    let inPrefixWhat: String?
    let carrierDir: String
    let script: String
    let needsPrefix: Bool
    /// "prefix" for a fix whose DLLs go into the game's prefix and not its
    /// folder; "app" for one that changes a macOS game's own app; "folder", or
    /// absent in catalogs older than the field, for the rest.
    let scope: String?
    let symptom: String
    let backend: String
    let gptk: String
    /// A second toolkit generation measured working, beside `gptk`.
    let gptkAlso: String
    /// The CrossOver that ships the codec this title's videos need, or empty
    /// when it needs none. Stable 26.3 ships none of them.
    let codecShippedBy: String
    /// A CrossOver on which a fix that needs an engine of ours on 26.3 was
    /// measured needing none; empty otherwise.
    let engineFreeOn: String
    /// A Game Porting Toolkit from which the title plays without this fix.
    let notNeededFrom: String
    let why: String
    /// For a fix still being tested, who is testing it (the installer's MGVF-TESTING
    /// line); absent for a validated fix and from catalogs older than the field.
    let testing: String?
    /// WIP can have played evidence without claiming complete support.
    var supportStatus: String? = nil
    /// The work it stands on, as "name | url" (the installer's MGVF-CREDIT lines);
    /// absent from catalogs older than the field.
    let credits: [String]?
    /// Special instructions the user needs, as Markdown (the installer's MGVF-INSTRUCTIONS
    /// file); absent for most fixes and from catalogs older than the field.
    let instructions: String?
    /// For a fix installed only from the window, never by the agent, why (the installer's
    /// MGVF-BY-HAND line): one that works for minutes. Only in games.json's "byHand" table,
    /// which apps older than the field never read.
    var byHand: String? = nil

    var id: String { name }

    /// NINJA GAIDEN 3's: its DLLs and overrides go into the prefix, a CrossOver
    /// bottle or a Steam Play prefix, and nothing into the game folder.
    var inPrefix: Bool { scope == "prefix" }

    /// Cyberpunk 2077's: a macOS game, whose executable the fix changes and
    /// whose app it signs again ad hoc. No Wine runs it.
    var inApp: Bool { scope == "app" }

    /// The improvements it needs, those this app knows.
    var neededParts: [EnginePart] { (improvements ?? []).compactMap(EnginePart.init(rawValue:)) }

    /// A fix in the prefix that puts DLLs there (NINJA GAIDEN 3's), not registry values alone.
    var prefixDLLs: Bool { inPrefix && inPrefixWhat != "registry" }

    /// Where the fix's part outside the game folder goes, said before the place.
    var prefixWhat: String { prefixDLLs ? "Its DLLs and overrides go into" : "Registry keys go into" }

    /// Is this folder this game? Identity is the shipping executable, looked for
    /// where these titles keep it: the folder itself, the carrier's folder (The
    /// Witcher 3 keeps both in bin/x64_dx12), and Unreal's
    /// <Project>/Binaries/Win64.
    func mainExecutable(in folder: URL) -> URL? {
        let fm = FileManager.default
        let direct = folder.appendingPathComponent(exe)
        if fm.fileExists(atPath: direct.path) { return direct }
        if !carrierDir.isEmpty {
            let carried = folder.appendingPathComponent(carrierDir).appendingPathComponent(exe)
            if fm.fileExists(atPath: carried.path) { return carried }
        }
        let subs = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for sub in subs where sub.lastPathComponent != "Engine" {
            let unreal = folder.appendingPathComponent(sub.lastPathComponent)
                .appendingPathComponent("Binaries/Win64").appendingPathComponent(exe)
            if fm.fileExists(atPath: unreal.path) { return unreal }
        }
        return nil
    }

    func isRooted(at folder: URL) -> Bool {
        mainExecutable(in: folder) != nil
    }

    /// Derive roots only from declared executable/layout information. No bottle crawl.
    func root(for executable: URL) -> URL? {
        guard ([exe] + (alsoRuns ?? [])).contains(where: { $0.caseInsensitiveCompare(executable.lastPathComponent) == .orderedSame }) else { return nil }
        let parent = executable.deletingLastPathComponent()
        var candidates: [URL] = []
        let components = carrierDir.split(separator: "/").map(String.init)
        if !components.isEmpty {
            var root = parent
            var matches = true
            for component in components.reversed() {
                if root.lastPathComponent.caseInsensitiveCompare(component) != .orderedSame { matches = false; break }
                root.deleteLastPathComponent()
            }
            if matches { candidates.append(root) }
        }
        if parent.lastPathComponent.lowercased() == "win64",
           parent.deletingLastPathComponent().lastPathComponent.lowercased() == "binaries" {
            candidates.append(parent.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
        }
        candidates.append(parent)
        return candidates.first { candidate in
            (carrierDir.isEmpty || FileManager.default.fileExists(atPath: candidate.appendingPathComponent(carrierDir).path))
                && isRooted(at: candidate)
        }?.resolvingSymlinksInPath().standardizedFileURL
    }

    /// Whose work the fix is, and for one being tested, that nobody has validated it
    /// yet: added to the game's help in Games.
    var aboutTesting: String {
        var text = ""
        let names = (credits ?? []).compactMap { $0.split(separator: "|").first?.trimmingCharacters(in: .whitespaces) }
        if !names.isEmpty { text += "\n\nBy " + ListFormatter.localizedString(byJoining: names) + "." }
        if let who = testing {
            text += "\n\nBeing tested" + (who.isEmpty ? "" : " by \(who)")
                + ": not validated yet. Say how it went with It Works… or Report."
        }
        return text
    }

    /// What the backend and toolkit fields mean to someone choosing settings.
    var requirementNote: String? {
        var parts: [String] = []
        if inApp { parts.append("macOS app; changes its executable") }
        switch backend {
        case "dxmt": parts.append("runs on DXMT")
        case "d3dmetal": parts.append("runs on D3DMetal")
        case "dxvk": parts.append("runs on DXVK")
        default: break
        }
        if !gptk.isEmpty {
            parts.append(gptkAlso.isEmpty ? "needs D3DMetal \(gptk)"
                                          : "needs D3DMetal \(gptk) or \(gptkAlso)")
        }
        if !codecShippedBy.isEmpty {
            parts.append("its videos need \(codecShippedBy), which ships their codec")
        }
        if !notNeededFrom.isEmpty {
            parts.append("not needed on D3DMetal \(notNeededFrom) or later; kept for earlier ones")
        }
        if !engineFreeOn.isEmpty {
            parts.append("needs \(engineFreeOn); stable CrossOver 26.3 needed MacGameVideoFix's engine, now archived")
        }
        for part in neededParts { parts.append("needs \(part.title) (Improvements)") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// Where a title's registry keys can go: a Steam Play prefix or a CrossOver
/// bottle. Both are a directory holding drive_c, which is what the installer
/// takes as MGVF_BOTTLE.
struct Prefix: Hashable, Identifiable, Sendable {
    enum Kind: Hashable, Sendable { case steamPlay, bottle }
    let kind: Kind
    let path: URL
    var id: String { path.path }
    var label: String {
        switch kind {
        case .steamPlay: return "Steam Play prefix (\(path.deletingLastPathComponent().lastPathComponent))"
        case .bottle: return "CrossOver bottle “\(path.lastPathComponent)”"
        }
    }
}

enum FixState: Equatable {
    case unknown, installed, outdated, absent, half, broken, noCarrier, noRecipe, blocked

    var label: String {
        switch self {
        case .unknown: return "…"
        case .installed: return "Installed"
        case .outdated: return "Update available"
        case .absent: return "Not installed"
        case .half: return "Needs repair (incomplete)"
        case .broken: return "Needs repair"
        case .noCarrier: return "Cannot be fixed here"
        case .noRecipe: return "No recipe for this build yet"
        case .blocked: return "Cannot be installed here"
        }
    }

    var color: Color {
        switch self {
        case .installed: return .green
        case .outdated: return .blue
        case .half, .broken: return .orange
        case .noCarrier, .blocked: return .red
        default: return .secondary
        }
    }
}

/// One game found on disk.
struct Hit: Identifiable {
    let game: Game
    let folder: URL
    var prefixes: [Prefix] = []
    /// Where a fix that writes registry keys puts them: one or more of
    /// `prefixes`, each a run of its installer.
    var chosen: [Prefix] = []
    var state: FixState = .unknown
    /// The game's build, when its installer names it: a fix made for each build
    /// of the game says which one it found.
    var build: String?
    /// Why, in the installer's words, when it says so on a "Why:" line: what a
    /// fix for a macOS game's app gives for a row it cannot install.
    var note: String?
    var selected = false
    /// What went wrong the last time this game's fix was installed or removed.
    var outcome: String?
    var key: String { gameKey(folder, game.name) }

    var id: String { folder.path + "|" + game.name }

    /// Why no button may touch this row, in the user's terms.
    var blocker: String? {
        if state == .noCarrier {
            return "The installer found nothing in this folder for the fix to ride on."
        }
        if state == .noRecipe {
            return "MacGameFix waits for a recipe for " + (build.map { "the game's build \($0)" } ?? "the game's new build")
                + "; a catalog update brings it."
        }
        // A fix for a macOS game's app that its installer will not install
        // here: an executable changed outside MacGameFix, patched or not, or a
        // Mac the fix is not for. Its installer says which, and what to do.
        if state == .blocked {
            return note ?? "The installer cannot install the fix here."
        }
        if state == .half && game.inApp {
            return note ?? "The executable was patched outside MacGameFix; nothing can be installed or removed here."
        }
        if game.needsPrefix && prefixes.isEmpty {
            return "No prefix for this game was found. Run it once with NotProton or CrossOver, then Scan again."
        }
        if game.needsPrefix && chosen.isEmpty {
            return game.prefixDLLs ? "Choose at least one place for its DLLs." : "Choose at least one place for its registry keys."
        }
        return nil
    }

    /// Whether Keep can be turned on: not for a row that is blocked, but for
    /// one waiting for a recipe, which the agent installs once it comes. A
    /// kept row can always be turned off.
    /// A fix installed only from the window (Game.byHand) is never kept.
    var keepable: Bool { game.byHand == nil && (blocker == nil || state == .noRecipe) }

    /// Whether the row can be selected: one that is not blocked, and one
    /// waiting for a recipe, which Remove Selected may still clear of the
    /// copies kept for the game's earlier builds. Install skips it.
    var selectable: Bool { blocker == nil || state == .noRecipe }
}

// MARK: - Finding libraries and prefixes

enum Libraries {
    static var home: URL { Paths.home }

    /// Every steamapps/common worth scanning: the native Steam's libraries (a
    /// Steam Play tool installs Windows games there), the libraries of the Steam
    /// inside each CrossOver bottle, and the folders the user added.
    static func all(extra: [URL]) -> [URL] {
        var found: [URL] = []
        var seen = Set<String>()
        func add(_ common: URL) {
            let key = common.standardizedFileURL.path.lowercased()
            guard seen.insert(key).inserted else { return }
            found.append(common)
        }
        let steam = home.appendingPathComponent("Library/Application Support/Steam")
        add(steam.appendingPathComponent("steamapps/common"))
        for vdf in [steam.appendingPathComponent("config/libraryfolders.vdf"),
                    steam.appendingPathComponent("steamapps/libraryfolders.vdf")] {
            guard let text = try? String(contentsOf: vdf, encoding: .utf8) else { continue }
            for p in paths(in: text) where p.hasPrefix("/") {
                add(URL(fileURLWithPath: p).appendingPathComponent("steamapps/common"))
            }
        }
        for common in bottleLibraries() { add(common) }
        for u in extra { add(u) }
        return found
    }

    static func nativeSteamLibraries() -> [URL] {
        let steam = home.appendingPathComponent("Library/Application Support/Steam")
        var folders = [steam.appendingPathComponent("steamapps/common")]
        for relative in ["config/libraryfolders.vdf", "steamapps/libraryfolders.vdf"] {
            guard let text = try? String(contentsOf: steam.appendingPathComponent(relative), encoding: .utf8) else { continue }
            folders += paths(in: text).filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).appendingPathComponent("steamapps/common") }
        }
        return folders
    }

    /// The steamapps/common of the Steam inside each CrossOver bottle, wherever its
    /// libraries are.
    static func bottleLibraries() -> [URL] {
        var found: [URL] = []
        var seen = Set<String>()
        for bottle in bottles() {
            let vdf = bottle.appendingPathComponent(
                "drive_c/Program Files (x86)/Steam/config/libraryfolders.vdf")
            guard let text = try? String(contentsOf: vdf, encoding: .utf8) else { continue }
            for p in paths(in: text) {
                guard let mac = translate(p, inBottle: bottle) else { continue }
                let common = mac.appendingPathComponent("steamapps/common")
                if seen.insert(common.standardizedFileURL.path.lowercased()).inserted { found.append(common) }
            }
        }
        return found
    }

    /// CrossOver's preference, default root and roots configured by installed copies.
    static func bottleRoots() -> [URL] {
        // Disposable-home tests must never reconcile the user's real bottles.
        if ProcessInfo.processInfo.environment["MACGAMEFIX_HOME"] != nil {
            return bottleRoots(home: home, configuredPath: nil, configurationFiles: [])
        }
        let fm = FileManager.default
        let apps = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
            .flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "app" }
        return bottleRoots(home: home,
                           configuredPath: UserDefaults(suiteName: "com.codeweavers.CrossOver")?.string(forKey: "BottleDir"),
                           configurationFiles: apps.map { $0.appendingPathComponent("Contents/SharedSupport/CrossOver/etc/CrossOver.conf") })
    }

    static func bottleRoots(home: URL, configuredPath: String?, configurationFiles: [URL]) -> [URL] {
        var paths = [home.appendingPathComponent("Library/Application Support/CrossOver/Bottles").path]
        if let configuredPath { paths.append(configuredPath) }
        for conf in configurationFiles {
            guard let text = try? String(contentsOf: conf, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
                if parts.count >= 5, parts[1] == "CX_BOTTLE_PATH" { paths.append(String(parts[3])) }
            }
        }
        var seen = Set<String>()
        return paths.compactMap { path in
            let expanded = path == "~" ? home.path : path.hasPrefix("~/") ? home.path + path.dropFirst() : path
            guard expanded.hasPrefix("/") else { return nil }
            let url = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  seen.insert(url.path).inserted else { return nil }
            return url
        }
    }

    /// CrossOver's System Integration preference; a configured but unavailable
    /// folder remains authoritative rather than silently scanning another folder.
    static func programsFolder(home: URL = Paths.home, configuredPath: String? = nil) -> URL {
        let value = configuredPath ?? (ProcessInfo.processInfo.environment["MACGAMEFIX_HOME"] == nil
            ? UserDefaults(suiteName: "com.codeweavers.CrossOver")?.string(forKey: "ProgramsFolderPath") : nil)
        guard let value, !value.isEmpty else { return home.appendingPathComponent("Applications/CrossOver") }
        let path = value.hasPrefix("~/") ? home.path + value.dropFirst() : value
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    /// Actual bottles beneath all configured roots.
    static func bottles() -> [URL] {
        let fm = FileManager.default
        let roots = bottleRoots()
        var out: [URL] = []
        var seen = Set<String>()
        for root in roots {
            for b in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            where fm.fileExists(atPath: b.appendingPathComponent("drive_c").path) {
                if seen.insert(b.standardizedFileURL.path).inserted { out.append(b) }
            }
        }
        return out
    }

    /// The "path" values of a libraryfolders.vdf, unescaped.
    static func paths(in vdf: String) -> [String] {
        vdf.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            guard parts.count >= 4, parts[1] == "path" else { return nil }
            return String(parts[3]).replacingOccurrences(of: "\\\\", with: "\\")
        }
    }

    /// A Windows path to a macOS one, through the bottle's own drive map.
    static func translate(_ windowsPath: String, inBottle bottle: URL) -> URL? {
        let chars = Array(windowsPath)
        guard chars.count >= 2, chars[1] == ":" else { return nil }
        let link = bottle.appendingPathComponent("dosdevices/\(String(chars[0]).lowercased()):")
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { return nil }
        let base = target.hasPrefix("/") ? URL(fileURLWithPath: target)
            : bottle.appendingPathComponent("dosdevices").appendingPathComponent(target)
        let rest = String(chars.dropFirst(2)).replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return (rest.isEmpty ? base : base.appendingPathComponent(rest)).standardizedFileURL
    }

    /// The places a game's registry keys could go.
    ///
    /// A Steam Play tool keeps one prefix per game, at
    /// steamapps/compatdata/<appid>/pfx beside the library, and the appid is read
    /// from the appmanifest whose installdir is this folder. A CrossOver bottle
    /// qualifies when its Steam declares the library the game sits in -- the
    /// same rule the installer uses, and never "any bottle with a dinput8", which
    /// once put a KINGDOM HEARTS key into a Battle.net bottle.
    static func prefixes(for folder: URL) -> [Prefix] {
        let fm = FileManager.default
        var out: [Prefix] = []
        for bottle in bottles() where folder.resolvingSymlinksInPath().path.hasPrefix(bottle.appendingPathComponent("drive_c").resolvingSymlinksInPath().path + "/") {
            out.append(Prefix(kind: .bottle, path: bottle.resolvingSymlinksInPath()))
        }
        let common = folder.deletingLastPathComponent()
        let steamapps = common.deletingLastPathComponent()
        if common.lastPathComponent == "common", steamapps.lastPathComponent == "steamapps" {
            let manifests = ((try? fm.contentsOfDirectory(at: steamapps, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("appmanifest_") && $0.pathExtension == "acf" }
            for m in manifests {
                guard let text = try? String(contentsOf: m, encoding: .utf8),
                      installDir(in: text) == folder.lastPathComponent else { continue }
                let appid = m.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "appmanifest_", with: "")
                let pfx = steamapps.appendingPathComponent("compatdata/\(appid)/pfx")
                if fm.fileExists(atPath: pfx.appendingPathComponent("user.reg").path) {
                    out.append(Prefix(kind: .steamPlay, path: pfx))
                }
            }
            let library = steamapps.deletingLastPathComponent().standardizedFileURL.path.lowercased()
            for bottle in bottles() {
                let vdf = bottle.appendingPathComponent(
                    "drive_c/Program Files (x86)/Steam/config/libraryfolders.vdf")
                guard let text = try? String(contentsOf: vdf, encoding: .utf8),
                      fm.fileExists(atPath: bottle.appendingPathComponent("drive_c/windows/system32/dinput8.dll").path)
                else { continue }
                let declared = paths(in: text).compactMap { translate($0, inBottle: bottle)?.path.lowercased() }
                if declared.contains(library) { out.append(Prefix(kind: .bottle, path: bottle)) }
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.path.resolvingSymlinksInPath().path).inserted }
    }

    private static func installDir(in acf: String) -> String? {
        for line in acf.split(separator: "\n") {
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            if parts.count >= 4, parts[1] == "installdir" { return String(parts[3]) }
        }
        return nil
    }
}

/// The key settings and state keep a game folder under. The same folder can
/// be written /var/... or /private/var/..., depending on which call returned
/// it; resolving it makes the two one.
func gameKey(_ folder: URL, _ name: String) -> String {
    folder.resolvingSymlinksInPath().standardizedFileURL.path + "|" + name
}

// MARK: - Finding the games

extension Libraries {
    /// Every supported game in these libraries, with the prefixes a fix that
    /// writes registry keys could use and what the game runs on.
    static func find(_ games: [Game], extra: [URL], shortcuts: [InstalledGame]? = nil) -> (libraries: [URL], hits: [Hit]) {
        let fm = FileManager.default
        let libs = all(extra: extra)
        var hits: [Hit] = []
        var seen = Set<String>()
        for lib in libs {
            // A folder the user added may be a game folder itself.
            var candidates = [lib]
            candidates += ((try? fm.contentsOfDirectory(at: lib, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            for folder in candidates {
                for g in games where g.isRooted(at: folder) {
                    let key = gameKey(folder, g.name)
                    guard seen.insert(key).inserted else { continue }
                    var h = Hit(game: g, folder: folder)
                    if g.needsPrefix {
                        h.prefixes = prefixes(for: folder)
                        h.chosen = Array(h.prefixes.prefix(1))
                    }
                    hits.append(h)
                }
            }
        }
        let shortcuts = shortcuts ?? CrossOverShortcuts.installed()
        let index = Dictionary(grouping: games.flatMap { game in
            ([game.exe] + (game.alsoRuns ?? [])).map { ($0.lowercased(), game) }
        }, by: { $0.0 })
        for shortcut in shortcuts {
            guard let executable = shortcut.executable else { continue }
            let matches: [(Game, URL)] = (index[executable.lastPathComponent.lowercased()] ?? []).compactMap { _, game in
                guard !game.inApp, let root = game.root(for: executable) else { return nil }
                return (game, root)
            }
            // Executable aliases must identify one catalog entry, never an arbitrary winner.
            guard Set(matches.map { $0.0.name }).count == 1 else { continue }
            for (game, root) in matches {
                let known = shortcut.bottle.map { Prefix(kind: .bottle, path: $0) }
                if let i = hits.firstIndex(where: { $0.key == gameKey(root, game.name) }) {
                    if game.needsPrefix, let known {
                        if !hits[i].prefixes.contains(known) { hits[i].prefixes.append(known) }
                        if hits[i].chosen.isEmpty { hits[i].chosen = [known] }
                    }
                } else {
                    var hit = Hit(game: game, folder: root)
                    if game.needsPrefix {
                        hit.prefixes = prefixes(for: root)
                        if let known, !hit.prefixes.contains(known) { hit.prefixes.append(known) }
                        hit.chosen = known.map { [$0] } ?? Array(hit.prefixes.prefix(1))
                    }
                    hits.append(hit)
                }
            }
        }
        hits.sort { $0.game.name.lowercased() < $1.game.name.lowercased() }
        return (libs, hits)
    }

    /// Where the window keeps the folders the user added, in the app's defaults.
    static let extraKey = "extraFolders"

    /// Those folders, for the agent, which is this app too and reads the same defaults.
    /// None under MACGAMEFIX_HOME: the tests' home holds no folder of the user's.
    static var extraFolders: [URL] {
        guard ProcessInfo.processInfo.environment["MACGAMEFIX_HOME"] == nil else { return [] }
        return (UserDefaults.standard.stringArray(forKey: extraKey) ?? []).map { URL(fileURLWithPath: $0) }
    }
}

// MARK: - The catalog in use

/// What a catalog of fixes carries: the installers and every file they name,
/// with games.json. The bundle holds one; a newer, verified one downloaded from
/// the releases replaces it without a new app (Automation.swift).
struct CatalogManifest: Codable, Equatable {
    /// When the catalog was built, in seconds: the newer one wins.
    var version: Int
    /// The app version it needs, for a catalog that asks more of the app.
    var minimumApp: String
    /// Every file, by name, with its SHA-256.
    var files: [String: String]
    /// In a release's catalog.json only: the SHA-256 of catalog.zip.
    var zipSHA256: String?
    /// What this catalog brings, a line for each thing, for the notice and the
    /// notification: fixes/WHATS-NEW.txt or engine/WHATS-NEW.txt as the build found it.
    /// A catalog from before 1.6.4 has none.
    var notes: String?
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

/// The two catalogs a release carries, each signed and versioned on its own, so
/// that new Wine modules for a new CrossOver come without touching the game
/// fixes, and the other way round. Each has its own setting for updates.
enum CatalogKind: String, CaseIterable {
    case fixes, modules

    /// The manifest's name, in the bundle and among a release's assets; the
    /// zip and the signature share the stem (catalog.zip, modules.json.sig).
    var stem: String { self == .fixes ? "catalog" : "modules" }
    /// Where downloaded catalogs of this kind go, each under its version.
    var store: URL { self == .fixes ? Paths.catalogs : Paths.modules }
    /// For the lines the agent and the window write.
    var noun: String { self == .fixes ? "fixes" : "Wine modules" }
}

enum Catalog {
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static func manifest(in dir: URL, _ kind: CatalogKind = .fixes) -> CatalogManifest? {
        guard let data = Updater.readRegularFileNoFollow(dir.appendingPathComponent("\(kind.stem).json")) else { return nil }
        return try? JSONDecoder().decode(CatalogManifest.self, from: data)
    }

    /// The catalog to use: a downloaded one when it is present and newer than the bundle's
    /// (or corrupted/tampered, so callers fail closed), else the bundle's own.
    static func active(_ kind: CatalogKind = .fixes) -> (dir: URL, manifest: CatalogManifest?) {
        let bundled = Bundle.main.resourceURL ?? URL(fileURLWithPath: ".")
        let mine = manifest(in: bundled, kind)
        let currentLink = kind.store.appendingPathComponent("current")
        var linkSt = stat()
        if lstat(currentLink.path, &linkSt) == 0 {
            let current = currentLink.resolvingSymlinksInPath().standardizedFileURL
            let storePath = kind.store.resolvingSymlinksInPath().standardizedFileURL.path
            if !current.path.hasPrefix(storePath + "/") {
                return (current, nil)
            }
            let theirs = manifest(in: current, kind)
            if theirs == nil {
                return (current, nil)
            }
            if let theirs,
               theirs.version > (mine?.version ?? 0),
               !versionLess(appVersion, theirs.minimumApp) {
                return (current, theirs)
            }
        }
        return (bundled, mine)
    }

    /// The catalog's games: the validated ones, and with `testing` those still being
    /// tested too. Those are a table of their own, "testing", which an app older than
    /// the field never reads, so a fix nobody has validated reaches only someone who
    /// turned them on in Settings.
    /// The fixes installed only from the window are a table of their own too, "byHand", so that
    /// an app that would let the agent keep them never lists them.
    static func games(in dir: URL, testing: Bool = AutoSettings.load().testingFixes) -> [Game] {
        struct Table: Decodable { let games: [Game]; let testing: [Game]?; let byHand: [Game]? }
        guard let verified = Updater.loadVerifiedCatalog(dir: dir, kind: .fixes, assetFilter: { $0 == "games.json" }),
              let data = verified.files["games.json"] else { return [] }
        guard let table = try? JSONDecoder().decode(Table.self, from: data) else { return [] }
        let byHand = (table.byHand ?? []).filter { testing || $0.testing == nil }
        let more = (testing ? table.testing ?? [] : []) + byHand
        guard !more.isEmpty else { return table.games }
        return (table.games + more).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Dotted versions compared number by number: "1.10" is newer than "1.9".
    static func versionLess(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q }
        }
        return false
    }
}

// MARK: - One installer, from anywhere

enum Fixer {
    /// The installer's word for a folder: installed, outdated (an older build of
    /// the fix, which installing again replaces), absent, half, broken,
    /// noRecipe for a game build the fix has no recipe for yet, or blocked when
    /// it will not install here and says why; noCarrier when it found nothing
    /// there for the fix to ride on.
    static func status(_ game: Game, folder: URL, prefixes: [String], catalog: URL) async -> FixState {
        guard game.needsPrefix, !prefixes.isEmpty else {
            return await status(game, folder: folder, prefix: nil, catalog: catalog)
        }
        var states: [FixState] = []
        for p in prefixes { states.append(await status(game, folder: folder, prefix: p, catalog: catalog)) }
        return combined(states)
    }

    /// One word for several prefixes: theirs when they agree; else a fix the
    /// installer could not place, one it will not install, one with no recipe
    /// for the game's build, a broken one, an older build, or a fix in some of
    /// them only.
    static func combined(_ states: [FixState]) -> FixState {
        guard let first = states.first else { return .unknown }
        if states.allSatisfy({ $0 == first }) { return first }
        if states.contains(.noCarrier) { return .noCarrier }
        if states.contains(.blocked) { return .blocked }
        if states.contains(.noRecipe) { return .noRecipe }
        if states.contains(.broken) { return .broken }
        if states.allSatisfy({ $0 == .installed || $0 == .outdated }) { return .outdated }
        return .half
    }

    static func status(_ game: Game, folder: URL, prefix: String?, catalog: URL) async -> FixState {
        await look(game, folder: folder, prefix: prefix, catalog: catalog).state
    }

    /// What an installer's --status says: the word, the game's build when it
    /// names it on a "Game build:" line, as one made for each build of the
    /// game does, and its reason when it gives one on a "Why:" line.
    struct Look {
        var state: FixState
        var build: String? = nil
        var note: String? = nil
    }

    static func look(_ game: Game, folder: URL, prefix: String?, catalog: URL) async -> Look {
        await statusRun(game, folder: folder, prefix: prefix, catalog: catalog).look
    }

    /// --status as it ran, every line it wrote, and what look makes of them: for
    /// a fix's report, which carries the installer's whole answer.
    static func statusRun(_ game: Game, folder: URL, prefix: String?, catalog: URL) async -> (lines: [String], look: Look) {
        let out = Collected()
        let code = await run(game, folder: folder, prefix: prefix, catalog: catalog, ["--status"]) { out.add($0) }
        return (out.all, look(of: out.all, code: code))
    }

    /// "norecipe" is the word of an installer made for each build of the game
    /// for a build it has no recipe for yet; "blocked", of one that will not
    /// install here, with its reason on the "Why:" line.
    private static func look(of output: [String], code: Int32) -> Look {
        let lines = output.map { $0.trimmingCharacters(in: .whitespaces) }
        let word = lines.first { ["installed", "outdated", "broken", "half", "absent", "norecipe", "blocked"].contains($0) }
        func after(_ prefix: String) -> String? {
            lines.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        }
        var look = Look(state: .noCarrier, build: after("Game build: "), note: after("Why: "))
        guard code == 0, let word else { return look }
        switch word {
        case "installed": look.state = .installed
        case "outdated": look.state = .outdated
        case "half": look.state = .half
        case "broken": look.state = .broken
        case "norecipe": look.state = .noRecipe
        case "blocked": look.state = .blocked
        default: look.state = .absent
        }
        return look
    }

    /// Runs the game's installer on its folder, holding the lock the app and the
    /// agent share, so the two never run an installer at once.
    /// The installer once for each prefix a fix that writes registry keys was
    /// given, stopping at the first that fails; once, for any other fix.
    /// An installer that takes minutes says how far it is, when asked to (MGVF_PROGRESS=1), with
    /// lines of "MGVF-PROGRESS <done> <total>". They go to `onProgress` as a fraction and never
    /// to `onLine`: whoever passes none simply does not see them.
    static func run(_ game: Game, folder: URL, prefixes: [String], catalog: URL, _ extra: [String],
                    onProgress: (@Sendable (Double) -> Void)? = nil,
                    onLine: @escaping @Sendable (String) -> Void) async -> Int32 {
        guard game.needsPrefix, !prefixes.isEmpty else {
            return await run(game, folder: folder, prefix: nil, catalog: catalog, extra, onProgress: onProgress, onLine: onLine)
        }
        for p in prefixes {
            let code = await run(game, folder: folder, prefix: p, catalog: catalog, extra, onProgress: onProgress, onLine: onLine)
            if code != 0 { return code }
        }
        return 0
    }

    /// "MGVF-PROGRESS <done> <total>" as a fraction from 0 to 1; nil for any other line.
    static func progress(_ line: String) -> Double? {
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "MGVF-PROGRESS", let done = Double(parts[1]),
              let total = Double(parts[2]), total > 0 else { return nil }
        return min(1, max(0, done / total))
    }

    static func run(_ game: Game, folder: URL, prefix: String?, catalog: URL, _ extra: [String],
                    onProgress: (@Sendable (Double) -> Void)? = nil,
                    onLine: @escaping @Sendable (String) -> Void) async -> Int32 {
        let lock: InstallLock
        do {
            lock = try await InstallLock.acquire()
        } catch {
            onLine("refused: \(error.localizedDescription)")
            return 1
        }
        defer { lock.release() }
        let modules = Catalog.active(.modules)
        var stagedModules: URL?
        defer { if let stagedModules { try? FileManager.default.removeItem(at: stagedModules) } }
        var modulesPath = modules.dir.path
        var linkSt = stat()
        if modules.manifest != nil || lstat(CatalogKind.modules.store.appendingPathComponent("current").path, &linkSt) == 0 {
            if game.script == "install-fh6-fix.sh" {
                guard let staged = Updater.stageVerifiedCatalog(dir: modules.dir, kind: .modules) else {
                    onLine("refused: could not verify Wine modules catalog")
                    return 1
                }
                stagedModules = staged
                modulesPath = staged.path
            } else {
                guard Updater.loadVerifiedCatalog(dir: modules.dir, kind: .modules, assetFilter: { _ in false }) != nil else {
                    onLine("refused: could not verify Wine modules catalog")
                    return 1
                }
            }
        }
        var env: [String: String] = ["MGVF_MODULES": modulesPath, "MGVF_PROGRESS": "1"]
        if game.needsPrefix, let prefix { env["MGVF_BOTTLE"] = prefix }
        // Where a fix that changes a game's app keeps its original.
        if game.inApp { env["MGVF_APP_BACKUP"] = Paths.appBackup.path }
        return await Updater.runVerifiedScript(named: game.script, in: catalog, kind: .fixes,
                                               arguments: [folder.path] + extra, environment: env) { line in
            if let fraction = progress(line) { onProgress?(fraction) } else { onLine(line) }
        }
    }
}

/// An exclusive lock on a file in MacGameFix's support folder, held for one
/// installer run. Acquires off Swift's cooperative pool and fails closed if
/// the lock file cannot be opened or locked.
final class InstallLock: @unchecked Sendable {
    enum Failure: LocalizedError {
        case directory(String, Int32)
        case open(String, Int32)
        case lock(String, Int32)

        var errorDescription: String? {
            switch self {
            case .directory(let path, let err):
                return "Could not prepare lock directory for \(path): \(String(cString: strerror(err)))."
            case .open(let path, let err):
                return "Could not open installer lock \(path): \(String(cString: strerror(err)))."
            case .lock(let path, let err):
                return "Could not acquire installer lock \(path): \(String(cString: strerror(err)))."
            }
        }
    }

    private static let lockQueue = DispatchQueue(label: "io.github.macgamefix.install-lock",
                                                 qos: .userInitiated,
                                                 attributes: .concurrent)
    private static let stateLock = NSLock()
    private static var heldCount = 0
    private static var releaseWaiters: [@Sendable () -> Void] = []

    /// Whether any `InstallLock` instance is currently held by this process.
    static var isHeldInProcess: Bool {
        stateLock.withLock { heldCount > 0 }
    }

    /// Invokes `body` immediately if no in-process install lock is active, or once
    /// the last in-process install lock is released.
    static func notifyWhenReleasedInProcess(_ body: @escaping @Sendable () -> Void) {
        let immediate: Bool = stateLock.withLock {
            if heldCount == 0 { return true }
            releaseWaiters.append(body)
            return false
        }
        if immediate { body() }
    }

    private let fdLock = NSLock()
    private var fd: Int32

    private init(fd: Int32) {
        self.fd = fd
    }

    private static func openAndLock() throws -> InstallLock {
        let lockFile = Paths.installLock.standardizedFileURL
        do {
            try FileManager.default.createDirectory(at: lockFile.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        } catch {
            throw Failure.directory(lockFile.path, errno != 0 ? errno : EIO)
        }
        let fd = open(lockFile.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw Failure.open(lockFile.path, errno)
        }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            let err = errno
            close(fd)
            throw Failure.lock(lockFile.path, err)
        }
        stateLock.withLock { heldCount += 1 }
        return InstallLock(fd: fd)
    }

    /// Acquires the installer lock on a dedicated GCD queue so callers never
    /// block Swift's cooperative thread pool while waiting on `flock(LOCK_EX)`.
    static func acquire() async throws -> InstallLock {
        try await withCheckedThrowingContinuation { cont in
            lockQueue.async {
                cont.resume(with: Result { try openAndLock() })
            }
        }
    }

    /// Synchronous acquisition on the dedicated GCD queue for synchronous callers.
    static func acquireSync() throws -> InstallLock {
        try lockQueue.sync { try openAndLock() }
    }

    func release() {
        let closedFD: Int32 = fdLock.withLock {
            let current = fd
            fd = -1
            return current
        }
        guard closedFD >= 0 else { return }
        _ = flock(closedFD, LOCK_UN)
        close(closedFD)
        let waiters: [@Sendable () -> Void] = Self.stateLock.withLock {
            Self.heldCount = max(0, Self.heldCount - 1)
            guard Self.heldCount == 0 else { return [] }
            let list = Self.releaseWaiters
            Self.releaseWaiters.removeAll()
            return list
        }
        for waiter in waiters { waiter() }
    }

    deinit { release() }
}

// MARK: - What Steam says about a game folder

struct SteamApp {
    let appid: String
    let buildid: String
    /// 4 is "fully installed"; anything else is Steam still writing the game.
    let stateFlags: String

    var settled: Bool { stateFlags == "4" }

    /// The appmanifest whose installdir is this folder, beside its library.
    static func of(folder: URL) -> SteamApp? {
        let common = folder.deletingLastPathComponent(), steamapps = common.deletingLastPathComponent()
        guard common.lastPathComponent == "common", steamapps.lastPathComponent == "steamapps" else { return nil }
        let manifests = ((try? FileManager.default.contentsOfDirectory(at: steamapps, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("appmanifest_") && $0.pathExtension == "acf" }
        for m in manifests {
            guard let text = try? String(contentsOf: m, encoding: .utf8) else { continue }
            var fields: [String: String] = [:]
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
                if parts.count >= 4, fields[String(parts[1])] == nil { fields[String(parts[1])] = String(parts[3]) }
            }
            guard fields["installdir"] == folder.lastPathComponent else { continue }
            return SteamApp(appid: fields["appid"] ?? "", buildid: fields["buildid"] ?? "",
                            stateFlags: fields["StateFlags"] ?? "")
        }
        return nil
    }
}

/// Is the game running? Under Wine its executable's name is in the command
/// line of the process that runs it, and a macOS game's is in its path.
func isRunning(_ game: Game) -> Bool {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/ps")
    proc.arguments = ["-axo", "args="]
    let pipe = Pipe()
    proc.standardOutput = pipe
    guard (try? proc.run()) != nil else { return false }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    let exes = ([game.exe] + (game.alsoRuns ?? [])).map { $0.lowercased() }
    return String(decoding: data, as: UTF8.self).lowercased()
        .split(separator: "\n").contains { line in exes.contains { line.contains($0) } }
}

/// The installed library is independent of whether the patch catalog covers it.
struct LibraryEntry: Identifiable {
    var profile: InstalledGame
    let folder: URL
    var hitID: String?
    var steamBottles: [URL] = []
    var nativeSteam = false
    var id: String { profile.appid + "|" + folder.resolvingSymlinksInPath().path }
}

enum GameLibrary {
    struct Snapshot {
        var libraries: [URL]
        var hits: [Hit]
        var entries: [LibraryEntry]
        var shortcuts: [InstalledGame]
    }

    static func scan(catalog: [Game], extra: [URL]) -> Snapshot {
        let shortcuts = CrossOverShortcuts.installed()
        let patches = Libraries.find(catalog, extra: extra, shortcuts: shortcuts)
        return Snapshot(libraries: patches.libraries, hits: patches.hits,
                        entries: assemble(steam: ProbeGames.steam(extra: extra), shortcuts: shortcuts, hits: patches.hits), shortcuts: shortcuts)
    }

    private static func isAuxiliaryShortcutExecutable(_ exe: URL) -> Bool {
        let lower = exe.lastPathComponent.lowercased()
        let exact: Set<String> = [
            "uninstall.exe", "uninst.exe", "setup.exe", "dxsetup.exe", "dotnetfx.exe",
            "crashreporter.exe", "crashreportclient.exe", "unitycrashhandler64.exe",
            "unitycrashhandler32.exe", "werfault.exe"
        ]
        if exact.contains(lower) { return true }
        return lower.hasPrefix("unins") || lower.hasPrefix("vcredist")
            || lower.contains("prereqsetup") || lower.contains("crashhandler") || lower.contains("crashreport")
    }

    private static func shortcutMatchScore(_ shortcut: InstalledGame, exe: URL, steamName: String, hit: Hit?) -> Int {
        if isAuxiliaryShortcutExecutable(exe) { return -1000 }
        let exeName = exe.lastPathComponent.lowercased()
        let exeStem = exe.deletingPathExtension().lastPathComponent.lowercased()
        let shortLower = shortcut.name.lowercased()
        let steamLower = steamName.lowercased()
        var score = 0
        if let hit {
            if hit.game.exe.lowercased() == exeName { score += 100 }
            else if (hit.game.alsoRuns ?? []).contains(where: { $0.lowercased() == exeName }) { score += 80 }
        }
        func alphanumeric(_ s: String) -> String { String(s.unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }
        let normSteam = alphanumeric(steamLower)
        if !normSteam.isEmpty {
            if alphanumeric(shortLower) == normSteam || alphanumeric(exeStem) == normSteam { score += 50 }
            else if shortLower.contains(steamLower) || steamLower.contains(exeStem) { score += 25 }
        }
        let toolWords = ["config", "configuration", "settings", "setup", "uninstall", "benchmark", "modmanager", "crash", "diagnostic"]
        if toolWords.contains(where: { (shortLower.contains($0) || exeStem.contains($0)) && !steamLower.contains($0) }) {
            score -= 40
        }
        return score
    }

    static func assemble(steam: [ProbeGame], shortcuts: [InstalledGame], hits: [Hit]) -> [LibraryEntry] {
        let nativeLibraries = Set(Libraries.nativeSteamLibraries().map { $0.resolvingSymlinksInPath().path })
        let steamNames = steam.map(\.name)
        var bestScore = [Int: Int]()
        var entries = steam.map { game -> LibraryEntry in
            let prefixes = Libraries.prefixes(for: game.folder)
            return LibraryEntry(profile: InstalledGame(appid: game.appid, name: game.name), folder: game.folder,
                                steamBottles: prefixes.filter { $0.kind == .bottle }.map(\.path),
                                nativeSteam: nativeLibraries.contains(game.folder.deletingLastPathComponent().resolvingSymlinksInPath().path) || prefixes.isEmpty)
        }
        for shortcut in shortcuts {
            guard let exe = shortcut.executable else { continue }
            let resolvedExe = exe.resolvingSymlinksInPath()
            if let i = entries[0..<steamNames.count].firstIndex(where: { resolvedExe.path.hasPrefix($0.folder.resolvingSymlinksInPath().path + "/") }) {
                let folderPath = entries[i].folder.resolvingSymlinksInPath().path
                let hit = hits.first { $0.folder.resolvingSymlinksInPath().path == folderPath }
                let score = shortcutMatchScore(shortcut, exe: resolvedExe, steamName: steamNames[i], hit: hit)
                guard score >= 0, score > (bestScore[i] ?? Int.min) else { continue }
                bestScore[i] = score
                // Keep Steam's profile ID/presets while using the friendly launcher name and exact launch source.
                entries[i].profile.name = shortcut.name
                entries[i].profile.executable = exe
                entries[i].profile.launchScript = shortcut.launchScript
                entries[i].profile.bottle = shortcut.bottle
                entries[i].profile.iconURL = shortcut.iconURL
            } else {
                let patch = hits.first { hit in
                    hit.game.root(for: resolvedExe)?.path == hit.folder.resolvingSymlinksInPath().path
                }
                entries.append(LibraryEntry(profile: shortcut, folder: patch?.folder ?? exe.deletingLastPathComponent(), hitID: patch?.id))
            }
        }
        for i in entries.indices where entries[i].hitID == nil {
            entries[i].hitID = hits.first { hit in
                hit.folder.resolvingSymlinksInPath().path == entries[i].folder.resolvingSymlinksInPath().path
            }?.id
        }
        // Retain supported installations found through explicit patch folders too.
        for hit in hits where !entries.contains(where: { $0.hitID == hit.id }) {
            let executable = hit.game.mainExecutable(in: hit.folder)
            let profile = InstalledGame(appid: LocalGames.profileID(executable ?? hit.folder), name: hit.game.name,
                                        executable: executable)
            entries.append(LibraryEntry(profile: profile, folder: hit.folder, hitID: hit.id,
                                        steamBottles: hit.prefixes.filter { $0.kind == .bottle }.map(\.path)))
        }
        var seen = Set<String>()
        return entries.filter { seen.insert($0.id).inserted }
            .sorted { ($0.profile.name, $0.id) < ($1.profile.name, $1.id) }
    }

    static func profiles(_ entries: [LibraryEntry]) -> [InstalledGame] {
        var seen = Set<String>()
        // Keep upstream's non-store Steam shortcuts, which have no appmanifest.
        return (entries.map(\.profile) + SteamShortcuts.all())
            .filter { seen.insert($0.appid).inserted }
            .sorted { ($0.name, $0.appid) < ($1.name, $1.appid) }
    }
}
