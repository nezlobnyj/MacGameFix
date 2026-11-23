// FileLock, AutoSettings, PadStore corruption, and agent state persistence tests.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum PersistenceTests {
    static func run(runnerPath: String) async throws {
        let fm = FileManager.default

        // 1. Corrupt pad.json causes PadStore.load() to throw and prevents subsequent update paths from overwriting it.
        let corruptPad = Data("{ invalid json !!!".utf8)
        try fm.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        try corruptPad.write(to: PadStore.file, options: .atomic)
        var loadThrew = false
        do { _ = try PadStore.load() } catch { loadThrew = true }
        precondition(loadThrew, "PadStore.load() must throw on corrupt pad.json instead of returning empty defaults")
        var updateThrew = false
        do { _ = try PadStore.update { $0.diagnostics = true } } catch { updateThrew = true }
        precondition(updateThrew, "PadStore.update must refuse to overwrite corrupt pad.json")
        var saveThrew = false
        do { try PadStore().save() } catch { saveThrew = true }
        precondition(saveThrew, "PadStore.save must refuse to overwrite corrupt pad.json")
        precondition((try? Data(contentsOf: PadStore.file)) == corruptPad,
                     "corrupt pad.json must remain untouched after failed load/update/save")
        try? fm.removeItem(at: PadStore.file)

        // 2. Interleaved AutoSettings updates retain both user toggle and agent modulesKept/rosettaKept updates.
        try? fm.removeItem(at: Paths.settings)
        try await AutoSettings.updateAsync {
            $0.gameMode = false
            $0.suppressAWDL = false
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for _ in 0..<25 {
                    try await AutoSettings.updateAsync { $0.suppressAWDL = true }
                }
            }
            group.addTask {
                for _ in 0..<25 {
                    try await AutoSettings.updateAsync {
                        $0.setKept(.controls, runnerPath, true)
                        $0.setKept(.rosetta, runnerPath, true)
                    }
                }
            }
            try await group.waitForAll()
        }
        let mergedSettings = AutoSettings.load()
        precondition(mergedSettings.suppressAWDL == true
                     && mergedSettings.kept(.controls, runnerPath)
                     && mergedSettings.kept(.rosetta, runnerPath),
                     "interleaved AutoSettings updates must retain both user toggles and agent modulesKept/rosettaKept")

        let corruptSettings = Data("{invalid".utf8)
        try corruptSettings.write(to: Paths.settings)
        var mutationCount = 0
        do {
            _ = try FileLock.updateJSON(Paths.settings, defaultValue: AutoSettings()) { _ in mutationCount += 1 }
            preconditionFailure("corrupt settings must reject an update")
        } catch {
            precondition(mutationCount == 0, "a failed read must not invoke the mutation")
            let remainingSettings = try Data(contentsOf: Paths.settings)
            precondition(remainingSettings == corruptSettings,
                         "a failed update must preserve corrupt settings for recovery")
        }
        try fm.removeItem(at: Paths.settings)

        // Force rename to fail after the mutation by making the fixture target a directory.
        mutationCount = 0
        do {
            _ = try FileLock.updateJSON(Paths.settings, defaultValue: AutoSettings()) { _ in
                mutationCount += 1
                precondition(mkdir(Paths.settings.path, 0o700) == 0, "could not prepare failed write fixture")
            }
            preconditionFailure("settings write must fail when its target becomes a directory")
        } catch {
            precondition(mutationCount == 1, "a failed write must invoke the mutation only once")
        }
        try fm.removeItem(at: Paths.settings)

        // Hold the sibling lock in another process, then acknowledge readiness over a pipe.
        let process = Process()
        let held = Pipe(), release = Pipe()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--hold-settings-lock"]
        process.standardOutput = held
        process.standardInput = release
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        let ready = held.fileHandleForReading.readData(ofLength: 5)
        precondition(String(decoding: ready, as: UTF8.self) == "ready", "settings lock fixture failed to start")
        let model = await MainActor.run { Model(startServices: false) }
        let writes = await MainActor.run {
            let first = model.mutateSettings { $0.gameMode = true }
            let second = model.mutateSettings { $0.gameMode = false }
            return (first, second)
        }
        await MainActor.run {
            precondition(!FileManager.default.fileExists(atPath: Paths.settings.path),
                         "main actor must remain available while a settings write is waiting for the lock")
        }
        try release.fileHandleForWriting.write(contentsOf: Data([1]))
        try release.fileHandleForWriting.close()
        await writes.0.value
        await writes.1.value
        let saved = try AutoSettings.read()
        precondition(!saved.gameMode && saved.suppressAWDL, "ordered UI writes must preserve a concurrent field")

        let lockPath = FileLock.lockFile(for: Paths.settings)
        try fm.removeItem(at: lockPath)
        try fm.createSymbolicLink(at: lockPath, withDestinationURL: Paths.settings)
        await MainActor.run { model.setGameMode(true) }
        let failed = await MainActor.run { model.mutateSettings { $0.gameMode = true } }
        await failed.value
        await MainActor.run {
            precondition(!model.settings.gameMode && model.settingsError != nil && model.gameModeLine.isEmpty,
                         "failed lock acquisition must preserve the UI and skip the Game Mode action")
        }
        try fm.removeItem(at: lockPath)
        try fm.removeItem(at: Paths.settings)
        let corruptState = Data("{invalid state".utf8)
        try corruptState.write(to: Paths.state)
        let events = await Agent.pass(notify: false)
        let remainingState = try Data(contentsOf: Paths.state)
        precondition(events.count == 1 && events.first?.failed == true && remainingState == corruptState,
                     "the agent must report unreadable state and leave its bytes intact")
        try fm.removeItem(at: Paths.state)
        print("Settings persistence, asynchronous lock contention and failed Game Mode toggle tests passed.")
    }
}
