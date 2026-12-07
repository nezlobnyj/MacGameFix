// Fans at full speed for the games the user chooses.
//
// macOS raises the fans about a minute after a game starts to load its world. By
// then the chip is at 73-78 C, and the kernel's power manager sets a thermal power
// budget that holds the performance cores at 1.8 GHz of 4.5 for minutes. Measured
// on 2026-11-14 with Forza Horizon 6 on an M4 Max: with both fans at their maximum
// from launch, the chip levelled at 66-69 C, the cores stayed at 4.5 GHz and no
// budget was set at all.
//
// The fans are the SMC's, and writing to it needs root. fans/mgf-fans.c is the
// helper: a LaunchDaemon, installed and removed here through macOS's own password
// prompt. It ramps to maximum over ten seconds while an actual opted-in game
// executable runs, then returns control to macOS. NotProton retains MGF_FANS=max;
// CrossOver games opt in by exact executable path in fan-games.conf. Select Games
// edits that same persistent selection; see docs/improvements/fans.md.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum Fans {
    static let label = "io.github.macgamefix.fans"

    /// MACGAMEFIX_FANS_PREFIX stands in for / in the tests, as MGF_FANS_PREFIX does for the helper.
    static var prefix: String { ProcessInfo.processInfo.environment["MACGAMEFIX_FANS_PREFIX"] ?? "" }
    static var installed: URL { URL(fileURLWithPath: prefix + "/Library/PrivilegedHelperTools/" + label) }
    static var daemonPlist: URL { URL(fileURLWithPath: prefix + "/Library/LaunchDaemons/" + label + ".plist") }
    static var log: URL { URL(fileURLWithPath: prefix + "/var/log/" + label + ".log") }
    /// The helper this app carries.
    static var bundled: URL? { Bundle.main.resourceURL?.appendingPathComponent("fans/" + label) }
    /// NotProton's panel row, in its plugins folder.
    static var notProtonRow: URL { Engine.notproton.appendingPathComponent("plugins/mgf-fans.conf") }

    /// Persistent exact executable opt-ins, shared with the privileged helper.
    static var selectionFile: URL { Paths.support.appendingPathComponent("fan-games.conf") }
    /// Option file read by `mgf-fans`: when "1", fans ease back to macOS automatic
    /// control while an opted-in game is in the background.
    static var backgroundAutoFile: URL { Paths.support.appendingPathComponent("fan-background-auto") }

    static func setBackgroundAuto(_ on: Bool) {
        try? FileLock.atomicWrite(Data((on ? "1\n" : "0\n").utf8), to: backgroundAutoFile)
    }

    struct SelectionFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func selectionText() throws -> String {
        do {
            let data = try POSIXIO.readBoundedFile(
                selectionFile,
                maxBytes: 65536,
                tooLargeMessage: "The fan selection file must be a regular file no larger than 64 KB."
            )
            return data.isEmpty ? "" : String(decoding: data, as: UTF8.self)
        } catch let err as TextError {
            throw SelectionFailure(message: err.message)
        }
    }

    static func executablePaths(in text: String) -> Set<String> {
        Set(text.components(separatedBy: .newlines).compactMap { line in
            guard line.hasPrefix("/"), line.lowercased().hasSuffix(".exe") else { return nil }
            return URL(fileURLWithPath: line).canonicalPath
        })
    }

    static func saveSelection(_ paths: Set<String>, replacing original: String) throws {
        let lock: InstallLock
        do {
            lock = try InstallLock.acquireSync()
        } catch {
            throw SelectionFailure(message: "Could not lock fan selection settings: \(error.localizedDescription)")
        }
        defer { lock.release() }
        try saveSelectionLocked(paths, replacing: original)
    }

    /// Atomic single-executable read-modify-write under one `InstallLock`.
    static func setSelected(_ path: String, selected: Bool) throws {
        let lock: InstallLock
        do {
            lock = try InstallLock.acquireSync()
        } catch {
            throw SelectionFailure(message: "Could not lock fan selection settings: \(error.localizedDescription)")
        }
        defer { lock.release() }
        let original = try selectionText()
        var paths = executablePaths(in: original)
        if selected { paths.insert(path) } else { paths.remove(path) }
        try saveSelectionLocked(paths, replacing: original)
    }

    private static func saveSelectionLocked(_ paths: Set<String>, replacing original: String) throws {
        guard try selectionText() == original else {
            throw SelectionFailure(message: "The selection file changed outside this dialog. Reopen Select Games to load the latest choices.")
        }
        guard paths.count <= 128, paths.allSatisfy({ path in
            path.hasPrefix("/") && path.lowercased().hasSuffix(".exe")
                && !path.contains("\n") && !path.contains("\r") && path.utf8.count < 1024
        }) else {
            throw SelectionFailure(message: "Choose up to 128 Windows game executables with valid absolute paths.")
        }
        let text = "# MacGameFix fan selection: exact executable paths, one per line.\n"
            + "# Selected games ramp to 100%; removing a path restores native control for that game.\n"
            + paths.sorted().joined(separator: "\n") + "\n"
        guard text.utf8.count <= 65536 else {
            throw SelectionFailure(message: "The selected executable paths exceed the 64 KB limit.")
        }
        try FileManager.default.createDirectory(at: selectionFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: selectionFile, atomically: true, encoding: .utf8)
    }

    enum State: String { case absent, outdated, installed }

    /// Whether the helper is in place, and whether the app carries a newer one. The helper says
    /// its version itself: every build is signed anew, so two builds of one source are different
    /// files, and comparing them would ask for the password after every update of the app.
    static func state() -> State {
        let fm = FileManager.default
        guard fm.fileExists(atPath: installed.path), fm.fileExists(atPath: daemonPlist.path) else { return .absent }
        guard let bundled, let ours = version(of: bundled) else { return .installed }
        // A helper from before it had a version answers nothing: older than any.
        return (version(of: installed) ?? 0) < ours ? .outdated : .installed
    }

    /// What a helper answers to --version, or nil when it does not say.
    static func version(of helper: URL) -> Int? {
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { return nil }
        let result = ProcessRunner.run(helper.path, ["--version"])
        return result.status == 0 ? Int(result.output) : nil
    }

    /// Installs or updates the helper, or removes it, as root: macOS asks for the password.
    /// What went wrong, or nil.
    static func change(install: Bool) -> String? {
        guard let bundled, FileManager.default.isExecutableFile(atPath: bundled.path) else {
            return "This build of MacGameFix carries no fan helper."
        }
        let verb = install ? "--install" : "--remove"
        let failure = "The helper could not be \(install ? "installed" : "removed")."
        let error: String?
        if prefix.isEmpty {
            error = ProcessRunner.runElevated(
                command: ProcessRunner.shellQuote(bundled.path) + " " + verb,
                prompt: "MacGameFix \(install ? "installs" : "removes") the helper that runs the fans at full speed for the games that ask.",
                failureMessage: failure
            )
        } else {
            // The tests: no root, no prompt, nothing started.
            let result = ProcessRunner.run(bundled.path, [verb], environment: ["MGF_FANS_PREFIX": prefix])
            error = result.status == 0 ? nil : (result.output.isEmpty ? failure : result.output)
        }
        if error == nil {
            stageNotProtonRow(install)
        }
        return error
    }

    /// The row "Max fan speed" in NotProton's panel, for the games started through it.
    /// Only where NotProton is; taken away with the helper.
    @discardableResult
    static func stageNotProtonRow(_ on: Bool) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: Engine.notproton.path) else { return false }
        guard on else { try? fm.removeItem(at: notProtonRow); return false }
        let row = """
        [NOTPROTON_MGF_FANS]
        label = Max fan speed (MacGameFix)
        group = MacGameFix / Performance
        description = Ramps the Mac's fans to maximum while this game runs, then restores automatic control
        section = dev
        on = 1
        requires = /Library/PrivilegedHelperTools/\(label)

        """
        try? fm.createDirectory(at: notProtonRow.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? String(contentsOf: notProtonRow, encoding: .utf8)) != row else { return false }
        return (try? row.write(to: notProtonRow, atomically: true, encoding: .utf8)) != nil
    }

    @discardableResult
    static func keepNotProtonRow() -> String? {
        guard state() != .absent, stageNotProtonRow(true) else { return nil }
        return "fans row: written"
    }

    /// Read only the log tail, including when the visible Improvements tab polls.
    static func lastLine() -> String {
        guard let file = try? FileHandle(forReadingFrom: log) else { return "" }
        defer { try? file.close() }
        guard let length = try? file.seekToEnd() else { return "" }
        do {
            try file.seek(toOffset: length > 16384 ? length - 16384 : 0)
            let data = try file.read(upToCount: 16384) ?? Data()
            return String(decoding: data, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
        } catch { return "" }
    }

    /// Describe a historical event, without claiming it is the current hardware state.
    static func reportSummary(_ line: String) -> String {
        let message = line.split(separator: " ", maxSplits: 2).last.map(String.init) ?? line
        if message.contains("game in background: automatic on") {
            return "Automatic control restored while game is in background."
        }
        if message.contains("no requested game executable remains: automatic on")
            || message.contains("no game asks: automatic") {
            return "Automatic control restored; no opted-in game was running."
        }
        if message.contains("ramping to full speed") { return "Ramping to 100% for a selected game." }
        if message.contains("holding full speed") || message.contains("a game asks: full speed on") {
            return "Holding 100% for an opted-in game."
        }
        if message.localizedCaseInsensitiveContains("failed") || message.localizedCaseInsensitiveContains("refused")
            || message.contains("invalid") || message.contains("cannot") || message.contains("could not") {
            return "A fan-control problem was reported. Hover for details."
        }
        if message.hasPrefix("started;") { return "Helper started." }
        if message == "stopped" { return "Helper stopped." }
        return "A helper event was recorded. Hover for details."
    }
}
