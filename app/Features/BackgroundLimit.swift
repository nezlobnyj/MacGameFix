// Background game throttling: limits Metal rendering FPS and optionally shifts
// unfocused CrossOver / NotProton games to Apple Silicon Efficiency cores via
// a universal (x86_64 + arm64) dylib (app/bglimit/mgf-bglimit.m), plus live
// frontmost-PID tracking so the Fans daemon can ease off in the background.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation

enum BackgroundLimit {
    static let fpsChoices = [5, 10, 15, 20, 30]
    static let marker = "; MacGameFix background game limiter"
    static let variable = "DYLD_INSERT_LIBRARIES"

    static var configFile: URL { Paths.support.appendingPathComponent("background-limit.conf") }
    static var exclusionsFile: URL { Paths.support.appendingPathComponent("background-limit-exclusions.json") }
    static var frontmostPIDFile: URL { Paths.support.appendingPathComponent("frontmost-pid") }
    static var installedDylib: URL { Paths.support.appendingPathComponent("bglimit/libmgf-bglimit.dylib") }
    static var bundledDylib: URL? { Bundle.main.resourceURL?.appendingPathComponent("bglimit/libmgf-bglimit.dylib") }
    static var notProtonPlugin: URL { Engine.notproton.appendingPathComponent("plugins/mgf-bglimit.conf") }
    static var notProtonDylib: URL { Engine.notproton.appendingPathComponent("plugins/libmgf-bglimit.dylib") }
    static var notProtonAvailable: Bool { FileManager.default.fileExists(atPath: Engine.notproton.path) }

    /// Whether at least one injection route (Game Mode loader or NotProton plugin) is available.
    static func available(gameMode: Bool, notProton: Bool = notProtonAvailable) -> Bool {
        gameMode || notProton
    }

    /// Single source of truth for whether background throttling should be active in `background-limit.conf`.
    static func effectiveEnabled(requested: Bool, gameMode: Bool, notProton: Bool = notProtonAvailable) -> Bool {
        requested && available(gameMode: gameMode, notProton: notProton)
    }

    enum GameModeExclusionState: Equatable {
        case none
        /// CrossOver-only game excluded from Game Mode: cannot load libmgf-bglimit.dylib.
        case lockedByGameMode
        /// Independently launchable via NotProton, while its CrossOver launch is excluded by Game Mode.
        case crossOverExcludedByGameMode
    }

    static func gameModeExclusionState(
        gameID: String,
        executable: String?,
        crossOverOnly: Bool,
        gameModeExcludedIDs: Set<String>,
        gameModeBlockedNames: Set<String>
    ) -> GameModeExclusionState {
        let exeLower = executable.map { URL(fileURLWithPath: $0).lastPathComponent.lowercased() }
        let excludedByGM = gameModeExcludedIDs.contains(gameID)
            || (exeLower.map { gameModeBlockedNames.contains($0) } ?? false)
        guard excludedByGM else { return .none }
        return crossOverOnly ? .lockedByGameMode : .crossOverExcludedByGameMode
    }

    struct ExcludedGame: Codable, Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let folder: String
        let executable: String?

        init(_ game: LibraryEntry) {
            id = game.id
            name = game.profile.name
            folder = game.canonicalFolderPath
            executable = game.profile.executable?.canonicalPath
        }
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: - Exclusions

    static func exclusionData() throws -> Data {
        do {
            return try POSIXIO.readBoundedFile(
                exclusionsFile,
                maxBytes: 1_048_576,
                tooLargeMessage: "The background-limit exclusions file must be a regular file no larger than 1 MB."
            )
        } catch let err as TextError {
            throw Failure(message: err.message)
        }
    }

    static func excludedGames(in data: Data) throws -> [ExcludedGame] {
        if data.isEmpty { return [] }
        let games = try JSONDecoder().decode([ExcludedGame].self, from: data)
        guard games.count <= 4096, Set(games.map(\.id)).count == games.count,
              games.allSatisfy({ $0.folder.hasPrefix("/") && ($0.executable?.hasPrefix("/") ?? true) }) else {
            throw Failure(message: "Invalid background-limit exclusions file.")
        }
        return games
    }

    /// Shared CrossOver-only launch route classification used by both the Games
    /// inspector and the bulk Background exclusions sheet.
    static func isCrossOverOnly(entry: LibraryEntry, crossOverLibraries: Set<String>, notProton: Bool) -> Bool {
        let isCrossOver = entry.profile.bottle != nil
            || !entry.steamBottles.isEmpty
            || !entry.profile.isSteam
            || crossOverLibraries.contains(entry.folder.deletingLastPathComponent().canonicalPath)
        return !notProton || (isCrossOver && !entry.nativeSteam)
    }

    static func saveExclusions(_ games: [ExcludedGame], replacing original: Data) throws {
        let lock: InstallLock
        do {
            lock = try InstallLock.acquireSync()
        } catch {
            throw Failure(message: "Could not lock background-limit settings: \(error.localizedDescription)")
        }
        defer { lock.release() }
        try saveExclusionsLocked(games, replacing: original)
    }

    /// Bulk sheet transaction: validates snapshot, writes live `background-limit.conf`
    /// using fresh persisted settings, and commits `exclusions.json` under one `InstallLock`.
    /// Rolls back `background-limit.conf` if committing `exclusions.json` fails so both files
    /// stay consistent in either failure direction.
    static func saveExclusionsAndWriteConfig(_ games: [ExcludedGame], replacing original: Data) throws {
        let lock: InstallLock
        do {
            lock = try InstallLock.acquireSync()
        } catch {
            throw Failure(message: "Could not lock background-limit settings: \(error.localizedDescription)")
        }
        defer { lock.release() }
        guard try exclusionData() == original else {
            throw Failure(message: "Exclusions changed outside this dialog. Reopen Exclude Games to load the latest choices.")
        }
        let previousConfig = try readExistingConfigLocked()
        let s = try AutoSettings.read()
        let effective = effectiveEnabled(requested: s.backgroundLimit, gameMode: s.gameMode)
        try writeConfigLocked(enabled: effective, fps: s.backgroundLimitFPS, ecores: s.backgroundLimitECores, exclusions: games)
        do {
            try saveExclusionsLocked(games, replacing: original)
        } catch {
            do {
                try restoreConfigLocked(previousConfig)
            } catch let rollbackError {
                throw Failure(message: "\(error.localizedDescription) (and restoring background-limit.conf failed: \(rollbackError.localizedDescription))")
            }
            throw error
        }
    }

    /// Single-game inline transaction: reads authoritative settings and exclusions,
    /// writes live `background-limit.conf`, and commits `exclusions.json` under one `InstallLock`,
    /// rolling back `background-limit.conf` if `exclusions.json` fails to commit.
    static func setExcluded(_ game: ExcludedGame, excluded: Bool) throws {
        let lock: InstallLock
        do {
            lock = try InstallLock.acquireSync()
        } catch {
            throw Failure(message: "Could not lock background-limit settings: \(error.localizedDescription)")
        }
        defer { lock.release() }
        let original = try exclusionData()
        var list = try excludedGames(in: original)
        list.removeAll { $0.id == game.id }
        if excluded { list.append(game) }
        let previousConfig = try readExistingConfigLocked()
        let s = try AutoSettings.read()
        let effective = effectiveEnabled(requested: s.backgroundLimit, gameMode: s.gameMode)
        try writeConfigLocked(enabled: effective, fps: s.backgroundLimitFPS, ecores: s.backgroundLimitECores, exclusions: list)
        do {
            try saveExclusionsLocked(list, replacing: original)
        } catch {
            do {
                try restoreConfigLocked(previousConfig)
            } catch let rollbackError {
                throw Failure(message: "\(error.localizedDescription) (and restoring background-limit.conf failed: \(rollbackError.localizedDescription))")
            }
            throw error
        }
    }

    private static func readExistingConfigLocked() throws -> Data? {
        try POSIXIO.readRegularFileNoFollowThrowing(configFile, maxBytes: 1_048_576)
    }

    private static func restoreConfigLocked(_ previous: Data?) throws {
        if let previous {
            try FileLock.atomicWrite(previous, to: configFile)
        } else {
            do {
                try FileManager.default.removeItem(at: configFile)
            } catch let err as NSError where err.domain == NSCocoaErrorDomain && err.code == NSFileNoSuchFileError {
                return
            }
        }
    }

    private static func saveExclusionsLocked(_ games: [ExcludedGame], replacing original: Data) throws {
        guard try exclusionData() == original else {
            throw Failure(message: "Exclusions changed outside this dialog. Reopen Exclude Games to load the latest choices.")
        }
        let sorted = games.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(sorted)
        try FileLock.atomicWrite(data, to: exclusionsFile)
    }

    // MARK: - Live Config

    static func configText(enabled: Bool, fps: Int, ecores: Bool, exclusions: [ExcludedGame]) -> String {
        let clampedFPS = min(max(fps, 1), 60)
        var lines = [
            "# MacGameFix background game limiter (read live by libmgf-bglimit.dylib)",
            "enabled=\(enabled ? 1 : 0)",
            "fps=\(clampedFPS)",
            "ecores=\(ecores ? 1 : 0)",
        ]
        var seen = Set<String>()
        for game in exclusions.sorted(by: { $0.id < $1.id }) {
            if let exe = game.executable, exe.hasPrefix("/"), seen.insert(exe).inserted {
                lines.append("exclude=\(exe)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func writeConfig(enabled: Bool, fps: Int, ecores: Bool, exclusions: [ExcludedGame]? = nil) {
        if let lock = try? InstallLock.acquireSync() {
            defer { lock.release() }
            try? writeConfigLocked(enabled: enabled, fps: fps, ecores: ecores, exclusions: exclusions)
        }
    }

    /// Reads authoritative persisted settings under `InstallLock` and writes
    /// `background-limit.conf`, throwing on lock or I/O failure.
    static func writeConfigFromSettings() throws {
        let lock: InstallLock
        do {
            lock = try InstallLock.acquireSync()
        } catch {
            throw Failure(message: "Could not lock background-limit settings: \(error.localizedDescription)")
        }
        defer { lock.release() }
        let s = try AutoSettings.read()
        let effective = effectiveEnabled(requested: s.backgroundLimit, gameMode: s.gameMode)
        try writeConfigLocked(enabled: effective, fps: s.backgroundLimitFPS, ecores: s.backgroundLimitECores)
    }

    private static func writeConfigLocked(enabled: Bool, fps: Int, ecores: Bool, exclusions: [ExcludedGame]? = nil) throws {
        let excluded = exclusions ?? (try? excludedGames(in: exclusionData())) ?? []
        let text = configText(enabled: enabled, fps: fps, ecores: ecores, exclusions: excluded)
        try FileLock.atomicWrite(Data(text.utf8), to: configFile)
    }

    // MARK: - CrossOver cxbottle.conf management

    /// Adds or removes our managed `DYLD_INSERT_LIBRARIES` entry in a bottle's
    /// `cxbottle.conf`, leaving unrelated or user-managed `DYLD_INSERT_LIBRARIES`
    /// entries untouched.
    static func bottleConfiguration(_ original: String, dylibPath: String?) -> (text: String, changed: Bool, skippedConflict: Bool) {
        let hadCRLF = original.contains("\r\n")
        let newline = (hadCRLF && !original.replacingOccurrences(of: "\r\n", with: "").contains("\n")) ? "\r\n" : "\n"
        var lines = original.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var changed = false

        var index = 0
        while index < lines.count {
            if lines[index] == marker, index + 1 < lines.count,
               lines[index + 1].hasPrefix("\"\(variable)\" = \"") {
                lines.removeSubrange(index...index + 1)
                changed = true
            } else {
                index += 1
            }
        }

        guard let dylibPath else {
            return (lines.joined(separator: newline), changed, false)
        }

        var section = ""
        var envHeader: Int?
        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                section = trimmed.lowercased()
                if section == "[environmentvariables]" && envHeader == nil {
                    envHeader = i
                }
            } else if section == "[environmentvariables]", !trimmed.hasPrefix(";"), !trimmed.hasPrefix("#") {
                let key = trimmed.components(separatedBy: "=").first?
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\""))) ?? ""
                if key == variable {
                    // User or another tool already manages DYLD_INSERT_LIBRARIES here.
                    return (original, false, true)
                }
            }
        }

        let pair = [marker, "\"\(variable)\" = \"\(dylibPath)\""]
        if let header = envHeader {
            lines.insert(contentsOf: pair, at: header + 1)
        } else {
            if lines.last == "" { lines.removeLast() }
            lines += ["", "[EnvironmentVariables]"] + pair + [""]
        }
        let updated = lines.joined(separator: newline)
        return (updated, updated != original, false)
    }

    // MARK: - Mach-O LC_LOAD_WEAK_DYLIB injection (immune to hardened-runtime DYLD_* stripping)

    static let weakDylibInstallName = "@rpath/b.dylib"

    /// Appends an `LC_LOAD_WEAK_DYLIB` load command (`@rpath/b.dylib`, 40 bytes)
    /// into the unused Mach-O header padding of a 64-bit `wine` loader copy, and
    /// symlinks `b.dylib` inside each `@loader_path`-relative `LC_RPATH` folder
    /// to `targetDylib`. Returns `true` if the command is present (or added).
    @discardableResult
    static func injectWeakDylib(into binary: URL, targetDylib: URL) -> Bool {
        guard var data = try? Data(contentsOf: binary), data.count >= 64 else { return false }
        func readU32(_ off: Int) -> UInt32 {
            data.subdata(in: off..<(off + 4)).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        }
        func writeU32(_ off: Int, _ val: UInt32) {
            var v = val.littleEndian
            data.replaceSubrange(off..<(off + 4), with: Data(bytes: &v, count: 4))
        }

        // 64-bit little-endian Mach-O (MH_MAGIC_64)
        guard readU32(0) == 0xfeed_facf else { return false }
        let ncmds = readU32(16)
        let sizeofcmds = readU32(20)
        let headerEnd = 32 + Int(sizeofcmds)
        guard headerEnd <= data.count else { return false }

        var cursor = 32
        var minSectOffset = Int.max
        var rpaths: [String] = []
        var alreadyPresent = false
        for _ in 0..<ncmds {
            guard cursor + 8 <= headerEnd else { return false }
            let cmd = readU32(cursor)
            let cmdsize = Int(readU32(cursor + 4))
            guard cmdsize >= 8, cursor + cmdsize <= headerEnd else { return false }
            if cmd == 0x19 { // LC_SEGMENT_64
                guard cursor + 72 <= headerEnd else { return false }
                let nsects = Int(readU32(cursor + 64))
                for s in 0..<nsects {
                    let sectOff = cursor + 72 + s * 80
                    guard sectOff + 52 <= headerEnd else { break }
                    let fileOff = Int(readU32(sectOff + 48))
                    if fileOff > 0 && fileOff < minSectOffset { minSectOffset = fileOff }
                }
            } else if cmd == 0x8000_001c { // LC_RPATH
                let strOff = Int(readU32(cursor + 8))
                if strOff >= 12 && cursor + strOff < cursor + cmdsize {
                    let slice = data.subdata(in: (cursor + strOff)..<(cursor + cmdsize))
                    if let end = slice.firstIndex(of: 0), let s = String(data: slice[..<end], encoding: .utf8) {
                        rpaths.append(s)
                    }
                }
            } else if cmd == 0x8000_0018 || cmd == 0x0c { // LC_LOAD_WEAK_DYLIB / LC_LOAD_DYLIB
                let strOff = Int(readU32(cursor + 8))
                if strOff >= 24 && cursor + strOff < cursor + cmdsize {
                    let slice = data.subdata(in: (cursor + strOff)..<(cursor + cmdsize))
                    if let end = slice.firstIndex(of: 0),
                       String(data: slice[..<end], encoding: .utf8) == weakDylibInstallName {
                        alreadyPresent = true
                    }
                }
            }
            cursor += cmdsize
        }

        let pathBytes = Array(weakDylibInstallName.utf8) + [0]
        let paddedPathLen = (pathBytes.count + 7) & ~7
        let cmdSize = 24 + paddedPathLen
        if !alreadyPresent {
            guard minSectOffset != Int.max, minSectOffset - headerEnd >= cmdSize,
                  headerEnd + cmdSize <= data.count else { return false }
            var lc = Data(count: cmdSize)
            func put(_ off: Int, _ val: UInt32) {
                var v = val.littleEndian
                lc.replaceSubrange(off..<(off + 4), with: Data(bytes: &v, count: 4))
            }
            put(0, 0x8000_0018) // LC_LOAD_WEAK_DYLIB
            put(4, UInt32(cmdSize))
            put(8, 24)          // name offset
            put(12, 2)          // timestamp
            put(16, 0x0001_0000) // current_version 1.0.0
            put(20, 0x0001_0000) // compatibility_version 1.0.0
            lc.replaceSubrange(24..<(24 + pathBytes.count), with: pathBytes)
            data.replaceSubrange(headerEnd..<(headerEnd + cmdSize), with: lc)
            writeU32(16, ncmds + 1)
            writeU32(20, sizeofcmds + UInt32(cmdSize))
            guard (try? data.write(to: binary, options: .atomic)) != nil else { return false }
        }

        // Stage b.dylib symlink in every @loader_path-relative LC_RPATH folder.
        let fm = FileManager.default
        let loaderDir = binary.deletingLastPathComponent()
        var stagedAny = false
        for rpath in rpaths where rpath.hasPrefix("@loader_path/") {
            let rel = String(rpath.dropFirst("@loader_path/".count))
            let dir = loaderDir.appendingPathComponent(rel).standardizedFileURL
            let link = dir.appendingPathComponent("b.dylib")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == targetDylib.path {
                stagedAny = true
                continue
            }
            try? fm.removeItem(at: link)
            if (try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: targetDylib.path)) != nil,
               (try? fm.destinationOfSymbolicLink(atPath: link.path)) == targetDylib.path {
                stagedAny = true
            }
        }
        return stagedAny
    }

    // MARK: - Deployment

    /// Reads authoritative persisted settings under `InstallLock` and applies
    /// live config + staging/removal so multi-window races always converge on the latest saved settings.
    static func applyFromSettings(notProton: Bool = notProtonAvailable) -> String {
        guard let lock = try? InstallLock.acquireSync() else {
            return "Could not acquire installer lock; background throttling unchanged."
        }
        defer { lock.release() }
        let s: AutoSettings
        do {
            s = try AutoSettings.read()
        } catch {
            return "Could not read settings; background throttling left unchanged."
        }
        return applyLocked(requested: s.backgroundLimit, gameMode: s.gameMode,
                           fps: s.backgroundLimitFPS, ecores: s.backgroundLimitECores, notProton: notProton)
    }

    /// Writes the live config and stages or removes the dylib for Game Mode's
    /// CrossOver loaders (`LC_LOAD_WEAK_DYLIB`) and NotProton's plugin folder,
    /// all serialized under one `InstallLock`.
    static func apply(requested: Bool, gameMode: Bool, fps: Int, ecores: Bool,
                      notProton: Bool = notProtonAvailable) -> String {
        guard let lock = try? InstallLock.acquireSync() else {
            return "Could not acquire installer lock; background throttling unchanged."
        }
        defer { lock.release() }
        return applyLocked(requested: requested, gameMode: gameMode, fps: fps, ecores: ecores, notProton: notProton)
    }

    private static func applyLocked(requested: Bool, gameMode: Bool, fps: Int, ecores: Bool,
                                    notProton: Bool) -> String {
        let enabled = effectiveEnabled(requested: requested, gameMode: gameMode, notProton: notProton)
        do {
            try writeConfigLocked(enabled: enabled, fps: fps, ecores: ecores)
        } catch {
            return "Could not write background-limit.conf: \(error.localizedDescription)"
        }

        let fm = FileManager.default
        var notProtonStaged = false

        for bottle in Libraries.bottles() {
            let conf = bottle.appendingPathComponent("cxbottle.conf")
            guard let original = try? String(contentsOf: conf, encoding: .utf8) else { continue }
            let result = bottleConfiguration(original, dylibPath: nil)
            if result.changed {
                try? result.text.write(to: conf, atomically: true, encoding: .utf8)
            }
        }

        if enabled {
            if let bundled = bundledDylib, fm.fileExists(atPath: bundled.path) {
                try? fm.createDirectory(at: installedDylib.deletingLastPathComponent(), withIntermediateDirectories: true)
                let tmp = installedDylib.deletingLastPathComponent().appendingPathComponent(".libmgf-bglimit.dylib.new")
                try? fm.removeItem(at: tmp)
                if (try? fm.copyItem(at: bundled, to: tmp)) != nil {
                    _ = try? fm.replaceItemAt(installedDylib, withItemAt: tmp)
                }
            }
            guard fm.fileExists(atPath: installedDylib.path) else {
                return "Enabled in config (\(fps) FPS); rebuild MacGameFix.app to bundle libmgf-bglimit.dylib."
            }

            if notProton {
                try? fm.createDirectory(at: notProtonPlugin.deletingLastPathComponent(), withIntermediateDirectories: true)
                let tmp = notProtonDylib.deletingLastPathComponent().appendingPathComponent(".libmgf-bglimit.dylib.new")
                try? fm.removeItem(at: tmp)
                var dylibOK = false
                if (try? fm.copyItem(at: installedDylib, to: tmp)) != nil,
                   (try? fm.replaceItemAt(notProtonDylib, withItemAt: tmp)) != nil {
                    dylibOK = fm.fileExists(atPath: notProtonDylib.path)
                }
                let plugin = """
                [MGF_BGLIMIT]
                label = Background game FPS limit
                description = Limits Metal rendering FPS and optionally shifts background games to Efficiency cores (MacGameFix)
                section = dev
                on = 1
                inject = 1
                requires = Library/Application Support/notproton/plugins/libmgf-bglimit.dylib

                """
                var pluginOK = (try? String(contentsOf: notProtonPlugin, encoding: .utf8)) == plugin
                if !pluginOK {
                    pluginOK = (try? plugin.write(to: notProtonPlugin, atomically: true, encoding: .utf8)) != nil
                }
                notProtonStaged = dylibOK && pluginOK
            }
        } else {
            try? fm.removeItem(at: notProtonPlugin)
            try? fm.removeItem(at: notProtonDylib)
            return ""
        }

        var parts: [String] = []
        if gameMode { parts.append("CrossOver (via Game Mode loader)") }
        if notProtonStaged { parts.append("NotProton") }
        let notProtonNote = (notProton && !notProtonStaged) ? " (NotProton plugin failed to stage)" : ""
        if parts.isEmpty {
            return notProton && !notProtonStaged ? "Enabled in config (\(fps) FPS), but NotProton plugin failed to stage." : ""
        }
        return "Configured for \(parts.joined(separator: " and ")) (\(fps) FPS)\(notProtonNote). Relaunch running games to attach."
    }

    // MARK: - Frontmost PID tracking (for mgf-fans background ease-off)

    @MainActor private static var workspaceObserver: NSObjectProtocol?

    @MainActor
    static func startFrontmostTracking() {
        guard workspaceObserver == nil else { return }
        writeFrontmostPID(NSWorkspace.shared.frontmostApplication?.processIdentifier)
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { writeFrontmostPID(pid) }
        }
    }

    @MainActor
    static func stopFrontmostTracking() {
        if let observer = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            workspaceObserver = nil
        }
        try? FileManager.default.removeItem(at: frontmostPIDFile)
    }

    @MainActor
    private static func writeFrontmostPID(_ pid: pid_t?) {
        guard let pid, pid > 0 else { return }
        try? FileLock.atomicWrite(Data("\(pid)\n".utf8), to: frontmostPIDFile)
    }
}
