// Core filesystem paths and canonical URL helpers.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum Paths {
    /// Effective app bundle identifier (isolated from upstream `io.github.macgamefix` for local builds).
    static var bundleID: String {
        if let bid = Bundle.main.bundleIdentifier, !bid.isEmpty { return bid }
        return "io.github.macgamefix.local"
    }

    /// The user's home. MACGAMEFIX_HOME stands in for it in the automation
    /// tests, since Foundation reads the home from the account, not from $HOME.
    static let home: URL = ProcessInfo.processInfo.environment["MACGAMEFIX_HOME"]
        .map { URL(fileURLWithPath: $0) } ?? FileManager.default.homeDirectoryForCurrentUser

    /// What the app and the agent keep: settings, the agent's state, catalogs.
    static var support: URL { home.appendingPathComponent("Library/Application Support/MacGameFix") }
    static var catalogs: URL { support.appendingPathComponent("catalog") }
    /// The Wine modules' catalogs, kept apart from the fixes'.
    static var modules: URL { support.appendingPathComponent("modules") }
    /// The downloaded catalogs of NotProton plugins (CatalogKind.plugins), each under its version.
    static var plugins: URL { support.appendingPathComponent("plugins-catalog") }
    static var settings: URL { support.appendingPathComponent("automatic.json") }
    static var state: URL { support.appendingPathComponent("agent-state.json") }
    static var installLock: URL { support.appendingPathComponent("installer.lock") }
    /// The original executables of the macOS games whose app a fix changes.
    static var appBackup: URL { support.appendingPathComponent("app-backup") }

    /// The user's temporary folder, as ntdll asks for it; MACGAMEFIX_TEMP_DIR for the tests.
    static var temporary: URL {
        if let dir = ProcessInfo.processInfo.environment["MACGAMEFIX_TEMP_DIR"] { return URL(fileURLWithPath: dir) }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else {
            return URL(fileURLWithPath: NSTemporaryDirectory())
        }
        return URL(fileURLWithPath: String(cString: buffer))
    }
}

extension URL {
    var canonicalURL: URL { resolvingSymlinksInPath().standardizedFileURL }
    var canonicalPath: String { canonicalURL.path }
}
