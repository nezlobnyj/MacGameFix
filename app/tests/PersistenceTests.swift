// FileLock, AutoSettings, PadStore corruption, and agent state persistence tests.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum PersistenceTests {
    private static func checkPadOptionsMigration() throws {
        let fixture = Data(#"""
        {"hapticsGain": 2.5, "hapticsGainBluetooth": 1.5, "edgeHapticsGain": 3,
         "xinputRumble": false, "bluetoothAsCable": false, "triggerR2": "weapon@6"}
        """#.utf8)
        let decoder = JSONDecoder()
        let migrated = try decoder.decode(PadOptions.self, from: fixture)
        let expected = PadOptions(bluetoothAsCable: false, hapticsGainCable: 2.5, edgeHapticsGainCable: 3,
                                  hapticsGainBluetooth: 1.5, edgeHapticsGainBluetooth: 3,
                                  xinput: "off", triggerR2: "weapon@6")
        precondition(migrated == expected, "legacy gains provide defaults and modern connection gains take precedence")
        let encoded = try JSONEncoder().encode(migrated)
        let keys = (try JSONSerialization.jsonObject(with: encoded)) as? [String: Any] ?? [:]
        precondition(Set(keys.keys) == ["bluetoothAsCable", "hapticsGainCable", "edgeHapticsGainCable",
                                       "hapticsGainBluetooth", "edgeHapticsGainBluetooth", "xinput", "triggerR2"])
        let roundTrip = try decoder.decode(PadOptions.self, from: encoded)
        precondition(roundTrip == expected)
    }

    private static func checkCatalogUpdateState() throws {
        let decoder = JSONDecoder()
        let settings = try decoder.decode(AutoSettings.self, from: Data(#"{"updates":false}"#.utf8))
        precondition(!settings.updates && settings.modulesUpdates && settings.updateMinutes == 60)
        do {
            _ = try decoder.decode(AutoSettings.self, from: Data(#"{"updates":"false"}"#.utf8))
            preconditionFailure("invalid field types must fail decoding")
        } catch DecodingError.typeMismatch { }
        var state = try decoder.decode(AgentState.self, from: Data(#"{"available":123,"availableNotes":"Fix notes"}"#.utf8))
        let now = Date()
        state.noteCatalogCheck(.fixes, at: now, line: "Update check failed")
        precondition(state.lastUpdateCheck == now && state.lastUpdate == "Update check failed")
        precondition(state.available == 123 && state.availableNotes == "Fix notes")
        state.noteCatalogCheck(.modules, at: now, line: "Modules available", version: 456, notes: "Module notes")
        precondition(state.available == 123 && state.availableModules == 456 && state.availableModulesNotes == "Module notes")
    }

    static func run(runnerPath: String) async throws {
        try checkPadOptionsMigration()
        try checkCatalogUpdateState()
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
