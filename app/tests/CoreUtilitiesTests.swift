// Unit tests for shared Core utilities, ScanContext consistency, and Report scrubbing.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum CoreUtilitiesTests {
    private static func checkGameModeAndAWDL() {
        let automatic = GameMode.parsePolicyStatus("Game mode is off.\nGame mode enablement policy is currently automatic.")
        precondition(automatic.activity == .off && automatic.policy == "Automatic")
        let forced = GameMode.parsePolicyStatus("\u{1b}[32mGame mode is on.\u{1b}[0m\nGame mode is forced always on.")
        precondition(forced.activity == .on && forced.policy == "Forced On")
        let policyOnly = GameMode.parsePolicyStatus("Game mode enablement policy is currently automatic.")
        precondition(policyOnly.activity == .unknown && policyOnly.policy == "Automatic" && policyOnly.detail != nil)

        precondition(AWDL.suppressionRequest(enabled: true, inGameModeOnly: true) { forced.activity }.suppress)
        for activity in [automatic.activity, policyOnly.activity, .unavailable] {
            precondition(!AWDL.suppressionRequest(enabled: true, inGameModeOnly: true) { activity }.suppress)
        }
        precondition(AWDL.suppressionRequest(enabled: true, inGameModeOnly: false) {
            preconditionFailure("system-wide suppression must not query Game Mode")
        }.suppress)
        precondition(!AWDL.suppressionRequest(enabled: false, inGameModeOnly: true) {
            preconditionFailure("disabled suppression must not query Game Mode")
        }.suppress)
    }

    static func run(root: URL) throws {
        checkGameModeAndAWDL()
        let fm = FileManager.default
        let dir = root.appendingPathComponent("core-utils")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // 1. KeyValueParser
        let acf = """
        "AppState"
        {
            "appid"        "12345"
            "installdir"   "My Game"
            "installdir"   "DuplicateShouldBeIgnored"
            "StateFlags"   "4"
        }
        """
        let dict = KeyValueParser.dictionary(in: acf, lowercaseKeys: true)
        precondition(dict["appid"] == "12345" && dict["installdir"] == "My Game" && dict["stateflags"] == "4",
                     "KeyValueParser.dictionary must preserve first key")
        precondition(KeyValueParser.firstValue(forKey: "StateFlags", in: acf) == "4")

        let vdf = """
        "libraryfolders"
        {
            "0"
            {
                "path"    "/tmp/SteamA"
            }
            "1"
            {
                "path"    "C:\\\\SteamB"
            }
        }
        """
        let vdfPaths = KeyValueParser.allValues(forKey: "path", in: vdf)
        precondition(vdfPaths == ["/tmp/SteamA", "C:\\\\SteamB"])

        // 2. FNV1a
        precondition(FNV1a.hash64("abc") == FNV1a.hash64("abc"))
        precondition(FNV1a.hash64("abc") != FNV1a.hash64("abd"))

        // 3. POSIXIO
        let reg = dir.appendingPathComponent("regular.txt")
        let link = dir.appendingPathComponent("symlink.txt")
        try Data("hello".utf8).write(to: reg)
        try fm.createSymbolicLink(at: link, withDestinationURL: reg)
        precondition(POSIXIO.readRegularFileNoFollow(reg) == Data("hello".utf8))
        precondition(POSIXIO.readRegularFileNoFollow(link) == nil, "O_NOFOLLOW must reject symlinks")
        precondition(POSIXIO.readRegularFileNoFollow(reg, maxBytes: 2) == nil, "maxBytes must reject oversized files")
        let missing = dir.appendingPathComponent("does-not-exist.txt")
        let missingData = try POSIXIO.readRegularFileNoFollowThrowing(missing)
        precondition(missingData == nil, "missing file must return nil")
        var symlinkThrew = false
        do { _ = try POSIXIO.readRegularFileNoFollowThrowing(link) } catch { symlinkThrew = true }
        precondition(symlinkThrew, "throwing read must reject symlinks")

        // 4. ProcessRunner sysctl and runningCommands
        precondition(!ProcessRunner.sysctlString("hw.model").isEmpty, "hw.model must be readable via sysctlbyname")
        precondition(!(ProcessRunner.runningCommands() ?? "").isEmpty, "runningCommands must return process list")

        // 5. Paths.temporary matches GameMode.temporary
        precondition(Paths.temporary.path == GameMode.temporary.path)

        // 6. Report.scrub strips home, user, and serial
        let scrubbed = Report.scrub("path \(Paths.home.path)/foo")
        precondition(!scrubbed.contains(Paths.home.path) && scrubbed.contains("~/foo"))

        // 7. Libraries.ScanContext consistency with uncached calls
        let ctx = Libraries.ScanContext()
        let folder = root.appendingPathComponent("Bottles/With spaces/drive_c/My Game")
        precondition(Libraries.prefixes(for: folder, context: ctx) == Libraries.prefixes(for: folder))
        let entry = LibraryEntry(profile: InstalledGame(appid: "9000000000000000001", name: "Test"), folder: folder)
        precondition(entry.id == "9000000000000000001|" + folder.canonicalPath)

        print("CoreUtilitiesTests passed.")
    }
}
