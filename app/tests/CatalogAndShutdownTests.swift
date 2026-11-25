// Signed catalog verification, concurrent updates, InstallLock, and MenuBarAgent shutdown tests.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CryptoKit
import Foundation

enum CatalogAndShutdownTests {
    private static func checkRunnerDiscovery() throws {
        let fm = FileManager.default
        let runners = Engine.notproton.appendingPathComponent("runners")
        let names = ["crossover-27.0.0.41069", "crossover-27.0.0.41069-fex"]
        for name in names.reversed() {
            let root = runners.appendingPathComponent("\(name)/CrossOver")
            let intel = root.appendingPathComponent("lib/wine/x86_64-unix")
            let config = root.appendingPathComponent("etc")
            try fm.createDirectory(at: intel, withIntermediateDirectories: true)
            try fm.createDirectory(at: config, withIntermediateDirectories: true)
            try Data().write(to: intel.appendingPathComponent("ntdll.so"))
            try #""BuildTag" = "cxpreview-20261006-rc2""#.write(
                to: config.appendingPathComponent("CrossOver.conf"), atomically: true, encoding: .utf8)
            if name.hasSuffix("-fex") {
                try fm.createDirectory(at: root.appendingPathComponent("lib/wine/aarch64-unix"),
                                       withIntermediateDirectories: true)
            }
        }
        defer { for name in names { try? fm.removeItem(at: runners.appendingPathComponent(name)) } }
        let targets = Engine.targets().filter {
            $0.app == nil && names.contains($0.root.deletingLastPathComponent().lastPathComponent)
        }
        precondition(targets.map(\.name) == names.map { "NotProton runner · CrossOver Preview 20261006 (\($0))" })
        precondition(targets.map(\.fex) == [false, true])
    }

    static func runSignedModuleTests(root: URL) async throws -> (modRoot: URL, keyFile: URL, pubKey: String, testTarget: EngineTarget) {
        try checkRunnerDiscovery()
        let fm = FileManager.default
        let modRoot = root.appendingPathComponent("modules-test")
        let modSrc = modRoot.appendingPathComponent("src")
        let modOut = modRoot.appendingPathComponent("release")
        let modRunner = modRoot.appendingPathComponent("crossover-27.0.0.41069-fex/CrossOver")
        let sentinel = modRoot.appendingPathComponent("ran.sentinel")
        try fm.createDirectory(at: modSrc, withIntermediateDirectories: true)
        try fm.createDirectory(at: modRunner.appendingPathComponent("lib/wine/x86_64-unix"), withIntermediateDirectories: true)
        let modScript = """
        #!/bin/bash
        HERE="$(cd "$(dirname "$0")" && pwd)"
        [ -f "$HERE/engine-modules.json" ] || exit 11
        [ -f "$HERE/engine-27.0.0.41069-x86_64-unix-winecoreaudio.so" ] || exit 12
        touch "\(sentinel.path)"
        echo "installed_ok"
        """
        try Data(modScript.utf8).write(to: modSrc.appendingPathComponent("engine-modules.sh"))
        try Data("{\"builds\":[{\"build\":\"27.0.0.41069\",\"crossover\":\"Test\",\"wine\":\"11.17\",\"files\":{}}]}\n".utf8)
            .write(to: modSrc.appendingPathComponent("engine-modules.json"))
        try Data("stub".utf8).write(to: modSrc.appendingPathComponent("engine-27.0.0.41069-x86_64-unix-winecoreaudio.so"))
        let signingKey = Curve25519.Signing.PrivateKey()
        let keyFile = modRoot.appendingPathComponent("signing.key")
        try Data((signingKey.rawRepresentation.base64EncodedString() + "\n").utf8).write(to: keyFile)
        let pubKey = signingKey.publicKey.rawRepresentation.base64EncodedString()
        try Updater.makeRelease(.modules, from: modSrc, to: modOut, keyFile: keyFile, version: 4000000099,
                                minimumApp: "0",
                                names: ["engine-modules.sh", "engine-modules.json", "engine-27.0.0.41069-x86_64-unix-winecoreaudio.so"])
        _ = try await Updater.update(.modules, from: modOut, publicKey: pubKey)
        let activeModules = Catalog.active(.modules)
        let testTarget = EngineTarget(root: modRunner, build: "27.0.0.41069", name: "Test Runner",
                                      app: nil, fex: false, release: "Preview 20261006")
        let modLines = Collected()
        let okCode = await Engine.run(testTarget, catalog: activeModules.dir, []) { modLines.add($0) }
        precondition(okCode == 0 && fm.fileExists(atPath: sentinel.path) && modLines.all.contains("installed_ok"),
                     "valid signed module catalog must execute via /bin/bash -s stdin pipe")

        try? fm.removeItem(at: sentinel)
        let installedScript = Paths.modules.appendingPathComponent("current/engine-modules.sh").resolvingSymlinksInPath()
        var modifiedData = try Data(contentsOf: installedScript)
        modifiedData[modifiedData.count - 1] = 0x20
        try modifiedData.write(to: installedScript)
        let tamperLines = Collected()
        let tamperCode = await Engine.run(testTarget, catalog: activeModules.dir, []) { tamperLines.add($0) }
        precondition(tamperCode != 0 && !fm.fileExists(atPath: sentinel.path),
                     "1-byte modification to engine-modules.sh must fail closed before spawning /bin/bash")

        let backupScript = modRoot.appendingPathComponent("valid-copy.sh")
        try Data(modScript.utf8).write(to: backupScript)
        try fm.removeItem(at: installedScript)
        try fm.createSymbolicLink(at: installedScript, withDestinationURL: backupScript)
        let symlinkLines = Collected()
        let symlinkCode = await Engine.run(testTarget, catalog: activeModules.dir, []) { symlinkLines.add($0) }
        precondition(symlinkCode != 0 && !fm.fileExists(atPath: sentinel.path),
                     "symlinked engine-modules.sh must fail closed via O_NOFOLLOW before spawning /bin/bash")
        print("Signed module verification, O_NOFOLLOW symlink rejection and stdin execution tests passed.")
        return (modRoot, keyFile, pubKey, testTarget)
    }

    static func runConcurrentAndShutdownTests(modRoot: URL, keyFile: URL, pubKey: String, testTarget: EngineTarget) async throws {
        let fm = FileManager.default
        let concSrc = modRoot.appendingPathComponent("conc-src")
        let concRel = modRoot.appendingPathComponent("conc-rel")
        try fm.createDirectory(at: concSrc, withIntermediateDirectories: true)
        try Data("{\"games\":[],\"testing\":[]}\n".utf8).write(to: concSrc.appendingPathComponent("games.json"))
        let script = """
        #!/bin/bash
        set -eu
        directory="$(dirname -- "$0")"
        [ "$directory" = "$MGVF_SCRIPT_DIR" ]
        [ ! -e "$directory/games.json" ]
        [ "$(cat "$directory/game asset.txt")" = "verified sibling" ]
        [ "$1" = "argument with spaces" ]
        echo "used verified sibling"
        exit 7
        """
        try Data(script.utf8).write(to: concSrc.appendingPathComponent("install-conc.sh"))
        try Data("verified sibling".utf8).write(to: concSrc.appendingPathComponent("game asset.txt"))
        try Updater.makeRelease(.fixes, from: concSrc, to: concRel, keyFile: keyFile, version: 4000000123,
                                minimumApp: "0", names: ["games.json", "install-conc.sh", "game asset.txt"])
        let currentFixLink = Paths.catalogs.appendingPathComponent("current")
        let targetFixDir = Paths.catalogs.appendingPathComponent("4000000123")
        final class MonitorFlag: @unchecked Sendable {
            private let l = NSLock()
            private var _stop = false
            private var _dangling = false
            var stop: Bool { get { l.withLock { _stop } } set { l.withLock { _stop = newValue } } }
            var dangling: Bool { get { l.withLock { _dangling } } set { l.withLock { _dangling = newValue } } }
        }
        let flag = MonitorFlag()
        let monitor = Task.detached {
            while !flag.stop {
                var st = stat()
                if lstat(currentFixLink.path, &st) == 0 {
                    var targetSt = stat()
                    if stat(currentFixLink.path, &targetSt) != 0 {
                        flag.dangling = true
                        break
                    }
                }
                try? await Task.sleep(nanoseconds: 100_000)
            }
        }
        let results = try await withThrowingTaskGroup(of: String.self) { group -> [String] in
            group.addTask { try await Updater.update(.fixes, from: concRel, publicKey: pubKey) }
            group.addTask { try await Updater.update(.fixes, from: concRel, publicKey: pubKey) }
            var out: [String] = []
            for try await line in group { out.append(line) }
            return out
        }
        flag.stop = true
        await monitor.value
        precondition(results.count == 2 && results.allSatisfy { $0.contains("4000000123") },
                     "both concurrent Updater.update calls targeting same version must succeed")
        precondition(!flag.dangling, "catalog current symlink must never dangle during concurrent updates")
        precondition(Updater.verifyInstalled(dir: targetFixDir, kind: .fixes),
                     "target catalog version directory must remain intact and verified")
        let temp = GameMode.temporary
        let before = try Set(fm.contentsOfDirectory(atPath: temp.path))
        let lines = Collected()
        let code = await Updater.runVerifiedScript(named: "install-conc.sh", in: targetFixDir, kind: .fixes,
                                                   assetFilter: { $0 == "game asset.txt" },
                                                   arguments: ["argument with spaces"], environment: [:]) { lines.add($0) }
        precondition(code == 7, "verified installer must receive its sibling and argument, then return its own exit status")
        let after = try Set(fm.contentsOfDirectory(atPath: temp.path))
        precondition(before == after, "installer failure must clean up verified staging")
        let asset = targetFixDir.appendingPathComponent("game asset.txt")
        let original = try Data(contentsOf: asset)
        try Data("tampered".utf8).write(to: asset)
        precondition(!Updater.verifyInstalled(dir: targetFixDir, kind: .fixes),
                     "verification without retained bytes must still reject a modified asset")
        try original.write(to: asset)
        print("Concurrent catalog installation and full asset verification tests passed.")

        try fm.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        try? fm.removeItem(at: Paths.installLock)
        let lockAliasTarget = modRoot.appendingPathComponent("real-lock-target")
        try Data().write(to: lockAliasTarget)
        try fm.createSymbolicLink(at: Paths.installLock, withDestinationURL: lockAliasTarget)
        var lockThrew = false
        do {
            let unexpected = try await InstallLock.acquire()
            unexpected.release()
        } catch {
            lockThrew = true
        }
        precondition(lockThrew, "InstallLock.acquire() must fail closed when installer.lock is a symlink")
        try? fm.removeItem(at: Paths.installLock)

        let slowSrc = modRoot.appendingPathComponent("slow-mod-src")
        let slowOut = modRoot.appendingPathComponent("slow-mod-rel")
        let slowStarted = modRoot.appendingPathComponent("slow-started.sentinel")
        let slowRelease = modRoot.appendingPathComponent("slow-release.sentinel")
        let slowDone = modRoot.appendingPathComponent("slow-done.sentinel")
        try fm.createDirectory(at: slowSrc, withIntermediateDirectories: true)
        let slowScript = """
        #!/bin/bash
        touch "\(slowStarted.path)"
        for ((attempt=0; attempt<200; attempt++)); do
          if [ -f "\(slowRelease.path)" ]; then break; fi
          sleep 0.025
        done
        [ -f "\(slowRelease.path)" ] || exit 1
        touch "\(slowDone.path)"
        echo "slow_done"
        """
        try Data(slowScript.utf8).write(to: slowSrc.appendingPathComponent("engine-modules.sh"))
        try Data("{\"builds\":[{\"build\":\"27.0.0.41069\",\"crossover\":\"Test\",\"wine\":\"11.17\",\"files\":{}}]}\n".utf8)
            .write(to: slowSrc.appendingPathComponent("engine-modules.json"))
        try Data("stub".utf8).write(to: slowSrc.appendingPathComponent("engine-27.0.0.41069-x86_64-unix-winecoreaudio.so"))
        try Updater.makeRelease(.modules, from: slowSrc, to: slowOut, keyFile: keyFile, version: 4000000199,
                                minimumApp: "0",
                                names: ["engine-modules.sh", "engine-modules.json", "engine-27.0.0.41069-x86_64-unix-winecoreaudio.so"])
        _ = try await Updater.update(.modules, from: slowOut, publicKey: pubKey)
        let slowCatalog = Catalog.active(.modules).dir

        func probeInstallLockFree() -> Bool {
            let fd = open(Paths.installLock.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return true }
            defer { close(fd) }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                _ = flock(fd, LOCK_UN)
                return true
            }
            return false
        }

        let agent = await MainActor.run { MenuBarAgent() }
        final class TerminateBox: @unchecked Sendable {
            private let l = NSLock()
            private var _replied = false
            var replied: Bool { get { l.withLock { _replied } } set { l.withLock { _replied = newValue } } }
        }
        let replyBox = TerminateBox()
        await MainActor.run {
            let app = NSApplication.shared
            _ = app
            agent.onTerminateReplyForTesting = { replyBox.replied = true }
            agent.performPassForTesting {
                _ = await Engine.run(testTarget, catalog: slowCatalog, []) { _ in }
            }
        }
        var waitTicks = 0
        while (!fm.fileExists(atPath: slowStarted.path) || probeInstallLockFree()) && waitTicks < 200 {
            try await Task.sleep(nanoseconds: 20_000_000)
            waitTicks += 1
        }
        precondition(fm.fileExists(atPath: slowStarted.path) && !probeInstallLockFree(),
                     "mock long-running installer must hold installer.lock before quit is requested")

        let quitReply = await MainActor.run { agent.applicationShouldTerminate(NSApplication.shared) }
        precondition(quitReply == .terminateLater,
                     "MenuBarAgent must return .terminateLater when quitting while an installer is active")
        let waitingImmediately = await MainActor.run { agent.quitWaiting }
        precondition(waitingImmediately && !replyBox.replied && !probeInstallLockFree(),
                     "MenuBarAgent must keep installer.lock held and defer termination reply until installer finishes")

        try Data().write(to: slowRelease)
        var doneTicks = 0
        while !replyBox.replied && doneTicks < 250 {
            try await Task.sleep(nanoseconds: 25_000_000)
            doneTicks += 1
        }
        let finishedLooking = await MainActor.run { !agent.looking && !agent.quitWaiting }
        precondition(replyBox.replied && finishedLooking && fm.fileExists(atPath: slowDone.path),
                     "MenuBarAgent must finish active child /bin/bash installer before replying to terminate")
        precondition(probeInstallLockFree() && !InstallLock.isHeldInProcess,
                     "installer.lock must be released before MenuBarAgent finishes termination")

        await MainActor.run {
            let app = NSApplication.shared
            let now = Date()
            let selfNote = Notification(name: AppLifetime.quitNotification, object: nil,
                                        userInfo: ["senderPID": Int(ProcessInfo.processInfo.processIdentifier),
                                                   "sentAt": now.addingTimeInterval(1).timeIntervalSince1970])
            let staleNote = Notification(name: AppLifetime.quitNotification, object: nil,
                                         userInfo: ["senderPID": 999999,
                                                    "sentAt": now.addingTimeInterval(-10).timeIntervalSince1970])
            let validPeerNote = Notification(name: AppLifetime.quitNotification, object: nil,
                                             userInfo: ["senderPID": 999999,
                                                        "sentAt": now.addingTimeInterval(1).timeIntervalSince1970])
            AppLifetime.relaunching = false
            AppLifetime.quitting = false
            precondition(!AppLifetime.shouldHonorQuitNotification(selfNote, processStartedAt: now),
                         "quit-all from same PID must be ignored")
            precondition(!AppLifetime.shouldHonorQuitNotification(staleNote, processStartedAt: now),
                         "stale quit-all sent before agent startup must be ignored")
            precondition(AppLifetime.shouldHonorQuitNotification(validPeerNote, processStartedAt: now),
                         "valid peer quit-all sent after startup must be honored when not relaunching")

            let windowDelegate = WindowApp()
            WindowApp.busy = false
            precondition(windowDelegate.applicationShouldTerminateAfterLastWindowClosed(app))
            precondition(windowDelegate.applicationShouldTerminate(app) == .terminateNow && !AppLifetime.quitting,
                         "closing the last window must leave the menu agent running")
            AppLifetime.relaunching = true
            AppLifetime.quitting = false
            WindowApp.busy = false
            let winReply = windowDelegate.applicationShouldTerminate(app)
            precondition(winReply == .terminateNow && !AppLifetime.quitting,
                         "WindowApp terminating during AppUpdate.relaunch() must not broadcast quit-all to newly bootstrapped MenuBarAgent")
            AppLifetime.relaunching = false
            AppLifetime.quitting = false
        }

        let bundleRoot = modRoot.appendingPathComponent("moved-bundle-test")
        let oldApp = bundleRoot.appendingPathComponent("Build/MacGameFix.app", isDirectory: true)
        let newApp = bundleRoot.appendingPathComponent("Applications/MacGameFix.app", isDirectory: true)
        try fm.createDirectory(at: oldApp.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: newApp.deletingLastPathComponent(), withIntermediateDirectories: true)
        let oldExe = oldApp.appendingPathComponent("Contents/MacOS/MacGameFix")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: oldExe)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: oldExe.path)
        let bundleFD = open(oldApp.path, O_RDONLY | O_CLOEXEC)
        precondition(bundleFD >= 0, "must open bundle directory descriptor for move tracking")
        try fm.moveItem(at: oldApp, to: newApp)
        let resolvedMoved = await MainActor.run {
            MenuBarAgent.resolveBundleURL(bundleFD: bundleFD, bundleURL: oldApp, fallbackCandidates: [])
        }
        close(bundleFD)
        precondition(resolvedMoved.canonicalURL == newApp.canonicalURL,
                     "MenuBarAgent.resolveBundleURL must follow a moved bundle via F_GETPATH")
        let resolvedFallback = await MainActor.run {
            MenuBarAgent.resolveBundleURL(bundleFD: -1, bundleURL: oldApp, fallbackCandidates: [newApp])
        }
        precondition(resolvedFallback.canonicalURL == newApp.canonicalURL,
                     "MenuBarAgent.resolveBundleURL must fall back to valid candidates when original path is gone")
        print("Moved app bundle resolution, InstallLock fail-closed/non-blocking, MenuBarAgent graceful shutdown, and relaunch quit-all tests passed.")
    }
}
