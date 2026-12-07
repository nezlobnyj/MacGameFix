// Disposable test entry point running all modular test suites.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

@main struct MacGameFixTests {
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--hold-settings-lock" {
            try FileLock.withExclusiveLock(for: Paths.settings) {
                FileHandle.standardOutput.write(Data("ready".utf8))
                _ = FileHandle.standardInput.readData(ofLength: 1)
                var other = AutoSettings()
                other.suppressAWDL = true
                try FileLock.atomicWrite(JSONEncoder().encode(other), to: Paths.settings)
            }
            return
        }

        let root = Paths.home.appendingPathComponent("fixtures")
        try await DiscoveryTests.run(root: root)
        let (modRoot, keyFile, pubKey, testTarget) = try await CatalogAndShutdownTests.runSignedModuleTests(root: root)
        try await PersistenceTests.run(runnerPath: modRoot.appendingPathComponent("crossover-27.0.0.41069-fex/CrossOver").path)
        try await CatalogAndShutdownTests.runConcurrentAndShutdownTests(
            modRoot: modRoot,
            keyFile: keyFile,
            pubKey: pubKey,
            testTarget: testTarget
        )
        try CoreUtilitiesTests.run(root: root)
        NotProtonAndSteamTests.runAll()
        print("All modular Swift tests passed.")
    }
}
