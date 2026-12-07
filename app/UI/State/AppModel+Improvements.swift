// Wine modules, Game Mode, AWDL, Fans, and ShaderCache state management.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation

/// One improvement in one CrossOver, with what its installer says.
struct EngineRow: Identifiable {
    let target: EngineTarget
    let part: EnginePart
    var state: EngineState = .unknown
    /// What the last install or removal left, when it needs the user.
    var outcome: String?

    var id: String { "\(part.rawValue)|\(target.id)" }
}

extension Model {
    func setGameMode(_ on: Bool) {
        mutateSettings({ $0.gameMode = on }) {
            if on {
                _ = await GameMode.keepAsync()
                self.gameModeLine = GameMode.coverage()
                let suffix = self.gameModeLine.isEmpty ? "" : " (\(self.gameModeLine))"
                self.logEvent("Game Mode integration enabled\(suffix).")
            } else {
                await GameMode.removeAsync()
                self.gameModeLine = ""
                self.logEvent("Game Mode integration disabled.")
            }
            self.backgroundLimitLine = await Task.detached {
                BackgroundLimit.applyFromSettings()
            }.value
            AWDL.refresh()
        }
    }

    func setAWDL(_ on: Bool) {
        mutateSettings({ $0.suppressAWDL = on }) {
            AWDL.refresh()
            self.logEvent("AWDL suppression \(on ? "enabled" : "disabled").")
            if on && !AWDL.helperInstalled { self.repairAWDL() }
        }
    }

    func setAWDLOnGameProcess(_ on: Bool) {
        mutateSettings({ $0.awdlOnGameProcess = on }) {
            AWDL.refresh()
            self.logEvent("AWDL auto-suppress while a game runs \(on ? "enabled" : "disabled").")
        }
    }

    func repairAWDL() {
        guard !busy else { return }
        busy = true
        logEvent("AWDL helper: installing/repairing…")
        Task {
            let error = await Task.detached { AWDL.repair() }.value
            awdlError = error == "Cancelled." ? "" : (error ?? "")
            if let error {
                logEvent(error == "Cancelled." ? "AWDL helper: cancelled." : "AWDL helper failed: \(error)")
            } else {
                logEvent("AWDL helper: ready.")
            }
            AWDL.refresh()
            busy = false
        }
    }

    func setFans(_ on: Bool) {
        guard !busy else { return }
        busy = true
        logEvent("Fans: \(on ? "installing" : "removing") helper…")
        Task {
            let bgAuto = settings.fansBackgroundAuto
            let error = await Task.detached {
                if on { Fans.setBackgroundAuto(bgAuto) }
                return Fans.change(install: on)
            }.value
            fansError = error == "Cancelled." ? "" : (error ?? "")
            if let error {
                logEvent(error == "Cancelled." ? "Fans: \(on ? "install" : "remove") cancelled." : "Fans \(on ? "install" : "remove") failed: \(error)")
            } else {
                logEvent("Fans: helper \(on ? "installed" : "removed").")
            }
            refreshFans()
            busy = false
        }
    }

    func setFansBackgroundAuto(_ on: Bool) {
        mutateSettings({ $0.fansBackgroundAuto = on }) {
            await Task.detached { Fans.setBackgroundAuto(on) }.value
            self.logEvent("Fans background ease-off \(on ? "enabled" : "disabled").")
        }
    }

    func setBackgroundLimit(_ on: Bool) {
        mutateSettings({ $0.backgroundLimit = on }) {
            let line = await Task.detached {
                BackgroundLimit.applyFromSettings()
            }.value
            if self.settings.gameMode { _ = await GameMode.keepAsync(ifEnabled: true) }
            self.backgroundLimitLine = line
            let suffix = line.isEmpty ? "" : " (\(line))"
            self.logEvent("Background game throttling \(on ? "enabled" : "disabled")\(suffix).")
        }
    }

    func setBackgroundLimitFPS(_ fps: Int) {
        mutateSettings({ $0.backgroundLimitFPS = fps }) {
            let line = await Task.detached {
                BackgroundLimit.applyFromSettings()
            }.value
            self.backgroundLimitLine = line
            self.logEvent("Background game FPS limit set to \(fps) FPS.")
        }
    }

    func setBackgroundLimitECores(_ on: Bool) {
        mutateSettings({ $0.backgroundLimitECores = on }) {
            let err: String? = await Task.detached {
                do {
                    try BackgroundLimit.writeConfigFromSettings()
                    return nil
                } catch {
                    return "Could not update background-limit.conf: \(error.localizedDescription)"
                }
            }.value
            if let err {
                self.backgroundLimitLine = err
                self.logEvent("Background E-core CPU throttling update failed: \(err)")
            } else {
                if self.backgroundLimitLine.hasPrefix("Could not") {
                    self.backgroundLimitLine = ""
                }
                self.logEvent("Background E-core CPU throttling \(on ? "enabled" : "disabled").")
            }
        }
    }

    func refreshBackgroundLimit() {
        mutateSettings({ _ in }) {
            let line = await Task.detached {
                BackgroundLimit.applyFromSettings()
            }.value
            if BackgroundLimit.effectiveEnabled(requested: self.settings.backgroundLimit, gameMode: self.settings.gameMode) && self.settings.gameMode {
                _ = await GameMode.keepAsync(ifEnabled: true)
            }
            self.backgroundLimitLine = line
        }
    }

    func setFSR4(_ on: Bool) {
        mutateSettings({ $0.fsr4 = on }) {
            await self.applyCurrentFSR4(logPrefix: "FSR 4 \(on ? "enabled" : "disabled")")
        }
    }

    func setFSR4Profile(_ profile: String) {
        mutateSettings({ $0.fsr4Profile = profile }) {
            await self.applyCurrentFSR4(logPrefix: "FSR 4 profile set to \(profile)")
        }
    }

    func setFSR4Sharpness(_ sharpness: Double, commit: Bool) {
        let clamped = (min(max(sharpness, 0.0), 1.0) * 100).rounded() / 100
        settings.fsr4Sharpness = clamped
        guard commit else { return }
        mutateSettings({ $0.fsr4Sharpness = clamped }) {
            let s = self.settings
            let err: String? = await Task.detached {
                guard let root = FSR4.resolvedRoot(configured: s.fsr4Root) else { return nil }
                do {
                    let profile = FSR4.effectiveProfile(s.fsr4Profile, root: root)
                    try FSR4.writePanelConfig(root: root, profile: profile, sharpness: clamped, rcas: s.fsr4RCAS)
                    return nil
                } catch {
                    return "panel.conf: \(error.localizedDescription)"
                }
            }.value
            if let err {
                self.fsr4Error = err
                self.logEvent("FSR 4 sharpness update failed: \(err)")
            } else {
                let msg = String(format: "FSR 4 sharpness set to %.2f.", clamped)
                self.logEvent(msg)
                FSR4.appendLog(msg)
            }
        }
    }

    func setFSR4RCAS(_ on: Bool) {
        mutateSettings({ $0.fsr4RCAS = on }) {
            let s = self.settings
            let err: String? = await Task.detached {
                guard let root = FSR4.resolvedRoot(configured: s.fsr4Root) else { return nil }
                do {
                    let profile = FSR4.effectiveProfile(s.fsr4Profile, root: root)
                    try FSR4.writePanelConfig(root: root, profile: profile, sharpness: s.fsr4Sharpness, rcas: on)
                    return nil
                } catch {
                    return "panel.conf: \(error.localizedDescription)"
                }
            }.value
            if let err {
                self.fsr4Error = err
                let msg = "FSR 4 RCAS update failed: \(err)"
                self.logEvent(msg)
                FSR4.appendLog(msg)
            } else {
                let msg = "FSR 4 RCAS sharpening \(on ? "enabled" : "disabled")."
                self.logEvent(msg)
                FSR4.appendLog(msg)
            }
        }
    }

    func refreshFSR4Capabilities() {
        let configuredRoot = settings.fsr4Root
        fsr4CapabilitiesGeneration &+= 1
        let gen = fsr4CapabilitiesGeneration
        Task {
            let caps: (root: URL?, assessment: FSR4.RuntimeAssessment, anr: Bool, profiles: [FSR4.Profile]) = await Task.detached(priority: .utility) {
                let root = FSR4.resolvedRoot(configured: configuredRoot)
                let assessment = FSR4.assessRuntime(root: root)
                let anr = root.flatMap { FSR4.anrRuntime(root: $0) } != nil
                let profiles = FSR4.availableProfiles(root: root)
                return (root, assessment, anr, profiles)
            }.value
            guard gen == fsr4CapabilitiesGeneration, settings.fsr4Root == configuredRoot else { return }
            if fsr4ResolvedRoot != caps.root { fsr4ResolvedRoot = caps.root }
            if fsr4RuntimeReady != caps.assessment.ready { fsr4RuntimeReady = caps.assessment.ready }
            if fsr4BuildInfo != caps.assessment.buildStamp { fsr4BuildInfo = caps.assessment.buildStamp }
            if fsr4ANRAvailable != caps.anr { fsr4ANRAvailable = caps.anr }
            if fsr4AvailableProfiles != caps.profiles { fsr4AvailableProfiles = caps.profiles }
            if let err = caps.assessment.error, fsr4Error.isEmpty {
                fsr4Error = err
            }
            let s = settings
            Task.detached(priority: .utility) {
                FSR4.stageNotProtonRow(s.fsr4, root: caps.root, profile: s.fsr4Profile, sharpness: s.fsr4Sharpness, rcas: s.fsr4RCAS)
            }
        }
    }

    func checkFSR4Upstream() {
        Task {
            let status = await Task.detached(priority: .utility) { FSR4.checkUpstreamStatus() }.value
            fsr4Upstream = status
        }
    }

    func rebuildFSR4FromSource() {
        guard !busy, !fsr4Rebuilding else { return }
        fsr4Rebuilding = true
        busy = true
        fsr4Error = ""
        logEvent("FSR 4: pulling upstream & rebuilding from source…")
        Task {
            let result = await Task.detached(priority: .utility) { FSR4.rebuildFromSource() }.value
            fsr4Rebuilding = false
            busy = false
            if result.ok {
                fsr4Line = result.message
                logEvent("FSR 4: \(result.message)")
                refreshFSR4Capabilities()
                checkFSR4Upstream()
            } else {
                fsr4Error = result.message
                logEvent("FSR 4 rebuild failed: \(result.message)")
            }
        }
    }

    func chooseFSR4Root() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose your local fsr4-native-macos folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let path = url.canonicalPath
        guard let candidate = FSR4.resolvedRoot(configured: path) else {
            fsr4Error = "Selected folder is not a valid fsr4-native-macos checkout or runtime: \(path)"
            return
        }
        if !FSR4.runtimeReady(root: candidate) && (settings.fsr4 || FSR4.hasManagedBottles()) {
            fsr4Error = "Hook is not built in \(candidate.path). Disable FSR 4 first (or build the hook there) before switching away from an active runtime."
            return
        }
        mutateSettings({ $0.fsr4Root = candidate.path }) {
            await self.applyCurrentFSR4(logPrefix: "FSR 4 source folder set to \(candidate.path)")
        }
    }

    func saveFSR4Bottles(_ entries: [FSR4.BottleEntry], replacing snapshot: Data) async throws -> (result: FSR4.ApplyResult, snapshot: Data) {
        var saveError: Error?
        var outcome: (result: FSR4.ApplyResult, snapshot: Data)?
        let task = mutateSettings({ _ in }) {
            let s = self.settings
            do {
                let saved = try await Task.detached(priority: .utility) {
                    try FSR4.saveAndApplyBottleEntries(
                        entries,
                        replacing: snapshot,
                        enabled: s.fsr4,
                        configuredRoot: s.fsr4Root,
                        profile: s.fsr4Profile,
                        sharpness: s.fsr4Sharpness,
                        rcas: s.fsr4RCAS
                    )
                }.value
                self.fsr4Line = saved.result.summary
                self.fsr4Error = saved.result.errorText
                let summary = saved.result.summary.isEmpty ? "saved" : saved.result.summary
                self.logEvent("FSR 4 bottles updated (\(summary)).")
                if !saved.result.errors.isEmpty {
                    self.logEvent("FSR 4 bottle apply error: \(saved.result.errorText)")
                }
                self.refreshFSR4LiveStatus()
                outcome = saved
            } catch {
                saveError = error
            }
        }
        await task.value
        if let saveError { throw saveError }
        guard let outcome else {
            let msg = (settingsError?.isEmpty == false ? settingsError : nil)
                ?? "Settings transaction failed before saving FSR 4 bottles."
            throw FSR4.Failure(message: msg)
        }
        return outcome
    }

    func buildFSR4Hook() {
        guard !busy, let root = FSR4.resolvedRoot(configured: settings.fsr4Root) else { return }
        busy = true
        fsr4Error = ""
        logEvent("FSR 4: building libfsr4hook.dylib in \(root.path)…")
        Task {
            let err = await Task.detached { FSR4.buildHook(root: root) }.value
            busy = false
            if let err {
                fsr4Error = err
                logEvent("FSR 4 build failed: \(err)")
            } else {
                fsr4Error = ""
                logEvent("FSR 4: hook built and ready.")
                refreshFSR4()
            }
        }
    }

    /// Serialized through `mutateSettings` so an older refresh can never
    /// overwrite a newer enable/disable/profile/bottle change.
    func refreshFSR4() {
        mutateSettings({ _ in }) {
            await self.applyCurrentFSR4(logPrefix: nil)
        }
    }

    private func applyCurrentFSR4(logPrefix: String?) async {
        let s = settings
        let result = await Task.detached {
            FSR4.apply(enabled: s.fsr4, configuredRoot: s.fsr4Root, profile: s.fsr4Profile,
                       sharpness: s.fsr4Sharpness, rcas: s.fsr4RCAS)
        }.value
        fsr4Line = result.summary
        fsr4Error = result.errorText
        if let logPrefix {
            let suffix = result.summary.isEmpty ? "" : " (\(result.summary))"
            let msg = "\(logPrefix)\(suffix)."
            logEvent(msg)
            FSR4.appendLog(msg)
        }
        if !result.errors.isEmpty {
            logEvent("FSR 4 error: \(result.errorText)")
        }
        refreshFSR4Capabilities()
        refreshFSR4LiveStatus()
    }

    func refreshFSR4LiveStatus() {
        let configuredRoot = settings.fsr4Root
        fsr4PollGeneration &+= 1
        let gen = fsr4PollGeneration
        Task {
            let snapshot: (sr: FSR4.LiveStatus?, fg: FSR4.FGStatus?, hookLine: String) = await Task.detached {
                let root = FSR4.resolvedRoot(configured: configuredRoot)
                let rt = FSR4.runtimeStatus(root: root)
                let hookLine = FSR4.recentHookSummary(root: root)
                return (rt.sr, rt.fg, hookLine)
            }.value
            guard gen == fsr4PollGeneration, settings.fsr4Root == configuredRoot else { return }

            if let sr = snapshot.sr {
                var line = sr.summary
                if let fg = snapshot.fg, fg.pid == sr.pid, abs(fg.timestamp - sr.timestamp) <= 120, !fg.summary.isEmpty {
                    line += " • \(fg.summary)"
                }
                if fsr4LiveLine != line { fsr4LiveLine = line }
                let liveActive = sr.isLive && sr.active
                if fsr4LiveActive != liveActive { fsr4LiveActive = liveActive }
                if fsr4LiveProcessAlive != sr.processAlive { fsr4LiveProcessAlive = sr.processAlive }

                // Log lifecycle transitions cleanly. Never claim an observed PID exited
                // unless `kill(observedPID, 0)` actually confirms it is no longer running.
                if sr.processAlive {
                    if sr.pid != fsr4ObservedPID {
                        if fsr4ObservedPID > 0 {
                            let oldAlive = (kill(fsr4ObservedPID, 0) == 0 || errno == EPERM)
                            let transitionMsg = oldAlive
                                ? "FSR 4 telemetry switched from PID \(fsr4ObservedPID) (still running) to PID \(sr.pid)."
                                : "FSR 4 session ended (PID \(fsr4ObservedPID)): \(fsr4ObservedReplaced)/\(fsr4ObservedEncodes) frames replaced."
                            logEvent(transitionMsg)
                            FSR4.appendLog(transitionMsg)
                        }
                        fsr4ObservedPID = sr.pid
                        fsr4ObservedActive = false
                        fsr4ObservedReplaced = sr.replaced
                        fsr4ObservedEncodes = sr.encodes
                        let initMsg = "FSR 4 initialized in PID \(sr.pid) (profile=\(sr.profile.isEmpty ? "default" : sr.profile))."
                        logEvent(initMsg)
                        FSR4.appendLog(initMsg)
                    } else {
                        fsr4ObservedReplaced = sr.replaced
                        fsr4ObservedEncodes = sr.encodes
                    }
                    if sr.isLive && sr.active && !fsr4ObservedActive {
                        fsr4ObservedActive = true
                        let runMsg = "FSR 4 active in PID \(sr.pid): \(sr.summary)"
                        logEvent(runMsg)
                        FSR4.appendLog(runMsg)
                    }
                } else if fsr4ObservedPID > 0 {
                    let observedStillAlive = (kill(fsr4ObservedPID, 0) == 0 || errno == EPERM)
                    if !observedStillAlive {
                        let finalReplaced = (sr.pid == fsr4ObservedPID) ? sr.replaced : fsr4ObservedReplaced
                        let finalEncodes = (sr.pid == fsr4ObservedPID) ? sr.encodes : fsr4ObservedEncodes
                        let ended = "FSR 4 session ended (PID \(fsr4ObservedPID)): \(finalReplaced)/\(finalEncodes) frames replaced."
                        logEvent(ended)
                        FSR4.appendLog(ended)
                        fsr4ObservedPID = 0
                        fsr4ObservedActive = false
                        fsr4ObservedReplaced = 0
                        fsr4ObservedEncodes = 0
                    }
                }
            } else {
                if !fsr4LiveLine.isEmpty { fsr4LiveLine = "" }
                if fsr4LiveActive { fsr4LiveActive = false }
                if fsr4LiveProcessAlive { fsr4LiveProcessAlive = false }
                if fsr4ObservedPID > 0 {
                    let pidStillAlive = (kill(fsr4ObservedPID, 0) == 0 || errno == EPERM)
                    if !pidStillAlive {
                        let ended = "FSR 4 session ended (PID \(fsr4ObservedPID)): \(fsr4ObservedReplaced)/\(fsr4ObservedEncodes) frames replaced."
                        logEvent(ended)
                        FSR4.appendLog(ended)
                        fsr4ObservedPID = 0
                        fsr4ObservedActive = false
                        fsr4ObservedReplaced = 0
                        fsr4ObservedEncodes = 0
                    }
                }
            }
            if fsr4HookLine != snapshot.hookLine { fsr4HookLine = snapshot.hookLine }
        }
    }

    func openFSR4HookLog() {
        guard let root = FSR4.resolvedRoot(configured: settings.fsr4Root) else { return }
        let url = FSR4.hookLogFile(root: root)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.deletingLastPathComponent().path)
        }
    }

    func openFSR4ActivityLog() {
        let url = FSR4.activityLogFile
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            try? FileManager.default.createDirectory(at: FSR4.supportDir, withIntermediateDirectories: true)
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: FSR4.supportDir.path)
        }
    }

    // MARK: - Unified Per-Game Inspector State & Toggles

    func refreshPerGameStates() {
        perGameGeneration &+= 1
        let gen = perGameGeneration
        let previous = perGame
        Task {
            let outcome: (snap: PerGameSnapshot, error: String?) = await Task.detached(priority: .utility) {
                var next = previous
                var readErrors: [String] = []
                do {
                    let gmExcluded = try GameMode.excludedGames(in: GameMode.exclusionData())
                    next.gameModeExcludedIDs = Set(gmExcluded.map(\.id))
                    next.gameModeBlockedNames = GameMode.blockedExecutableNames(exclusions: gmExcluded)
                } catch {
                    readErrors.append("Game Mode exclusions: \(error.localizedDescription)")
                }

                do {
                    let bgExcluded = try BackgroundLimit.excludedGames(in: BackgroundLimit.exclusionData())
                    next.bgExcludedIDs = Set(bgExcluded.map(\.id))
                } catch {
                    readErrors.append("Background exclusions: \(error.localizedDescription)")
                }

                do {
                    next.fanSelectedPaths = try Fans.executablePaths(in: Fans.selectionText())
                } catch {
                    readErrors.append("Fan selections: \(error.localizedDescription)")
                }

                do {
                    let fsr4Saved = try FSR4.bottleEntries(in: FSR4.bottleEntriesData())
                    next.fsr4Bottles = Dictionary(
                        fsr4Saved.map { (URL(fileURLWithPath: $0.path).canonicalPath, $0) },
                        uniquingKeysWith: { a, _ in a }
                    )
                } catch {
                    readErrors.append("FSR 4 bottles: \(error.localizedDescription)")
                }

                next.crossOverLibraries = Set(Libraries.bottleLibraries().map(\.canonicalPath))
                next.notProtonAvailable = BackgroundLimit.notProtonAvailable
                return (next, readErrors.isEmpty ? nil : readErrors.joined(separator: " "))
            }.value
            guard gen == self.perGameGeneration else { return }
            if self.perGame != outcome.snap { self.perGame = outcome.snap }
            if let err = outcome.error {
                self.perGameError = err
                self.perGameErrorGameID = nil
            } else if self.perGameErrorGameID == nil {
                self.perGameError = ""
            }
        }
    }

    func setGameModeIncluded(_ included: Bool, for entry: LibraryEntry) {
        perGameError = ""
        perGameErrorGameID = entry.id
        let target = GameMode.ExcludedGame(entry)
        mutateSettings({ _ in }) {
            let err: String? = await Task.detached(priority: .utility) {
                do {
                    try GameMode.setExcluded(target, excluded: !included)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let err {
                self.perGameError = err
                self.perGameErrorGameID = entry.id
            } else {
                _ = await GameMode.keepAsync(ifEnabled: true)
                self.logEvent("Game Mode \(included ? "included" : "excluded") for \(entry.profile.name).")
            }
            self.refreshPerGameStates()
            self.refreshBackgroundLimit()
        }
    }

    func setBackgroundLimitIncluded(_ included: Bool, for entry: LibraryEntry) {
        perGameError = ""
        perGameErrorGameID = entry.id
        let target = BackgroundLimit.ExcludedGame(entry)
        mutateSettings({ _ in }) {
            let err: String? = await Task.detached(priority: .utility) {
                do {
                    try BackgroundLimit.setExcluded(target, excluded: !included)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let err {
                self.perGameError = err
                self.perGameErrorGameID = entry.id
            } else {
                self.logEvent("Background throttling \(included ? "enabled" : "excluded") for \(entry.profile.name).")
            }
            self.refreshPerGameStates()
        }
    }

    func setFansOverride(_ enabled: Bool, for entry: LibraryEntry) {
        guard let exe = entry.profile.executable, exe.pathExtension.lowercased() == "exe" else { return }
        perGameError = ""
        perGameErrorGameID = entry.id
        let path = exe.canonicalPath
        mutateSettings({ _ in }) {
            let err: String? = await Task.detached(priority: .utility) {
                do {
                    try Fans.setSelected(path, selected: enabled)
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let err {
                self.perGameError = err
                self.perGameErrorGameID = entry.id
            } else {
                self.logEvent("Fan override \(enabled ? "enabled" : "disabled") for \(entry.profile.name).")
            }
            self.refreshPerGameStates()
        }
    }

    /// Field-level atomic bottle update serialized through `mutateSettings` and `InstallLock`
    /// so rapid toggles of `enabled` vs `frameGen` never clobber each other with stale UI snapshots.
    func setFSR4ForBottle(bottlePath: String, enabled: Bool? = nil, frameGen: FSR4.FrameGen? = nil, forGameID: String? = nil) {
        if let forGameID {
            perGameError = ""
            perGameErrorGameID = forGameID
        }
        mutateSettings({ _ in }) {
            let s = self.settings
            do {
                let result = try await Task.detached(priority: .utility) {
                    try FSR4.updateSingleBottleAndApply(
                        bottlePath: bottlePath,
                        enabled: enabled,
                        frameGen: frameGen,
                        globalEnabled: s.fsr4,
                        configuredRoot: s.fsr4Root,
                        profile: s.fsr4Profile,
                        sharpness: s.fsr4Sharpness,
                        rcas: s.fsr4RCAS
                    )
                }.value
                self.fsr4Line = result.summary
                self.fsr4Error = result.errorText
                if !result.errors.isEmpty {
                    if let forGameID {
                        self.perGameError = result.errorText
                        self.perGameErrorGameID = forGameID
                    }
                    self.logEvent("FSR 4 bottle error: \(result.errorText)")
                } else {
                    let bottleName = URL(fileURLWithPath: bottlePath).lastPathComponent
                    if let frameGen {
                        self.logEvent("FSR 4 frame generation requested for \(bottleName): \(frameGen.label).")
                    } else if let enabled {
                        self.logEvent("FSR 4 \(enabled ? "enabled" : "disabled") for bottle \(bottleName).")
                    }
                }
                self.refreshFSR4LiveStatus()
            } catch {
                self.fsr4Error = error.localizedDescription
                if let forGameID {
                    self.perGameError = error.localizedDescription
                    self.perGameErrorGameID = forGameID
                }
                self.logEvent("FSR 4 bottle update failed: \(error.localizedDescription)")
            }
            self.refreshPerGameStates()
        }
    }

    func refreshFans() {
        fansState = Fans.state()
        fansLine = Fans.lastLine()
        guard settingsReady, settingsError == nil else { return }
        mutateSettings({ _ in }) {
            let bgAuto = self.settings.fansBackgroundAuto
            await Task.detached { Fans.setBackgroundAuto(bgAuto) }.value
        }
    }

    func setShaderCache(_ on: Bool) {
        mutateSettings({ $0.shaderCache = on }) {
            self.shaderLine = await Task.detached {
                if on { ShaderCache.keepAll() }
                return ShaderCache.coverage()
            }.value
            if on {
                let suffix = self.shaderLine.isEmpty ? "" : " (\(self.shaderLine))"
                self.logEvent("Shader cache preservation enabled\(suffix).")
            } else {
                self.logEvent("Shader cache preservation disabled.")
            }
        }
    }

    func refreshShaders(keep: Bool = false) {
        Task {
            shaderLine = await Task.detached { () -> String in
                if keep { ShaderCache.keepAll() }
                return ShaderCache.coverage()
            }.value
        }
    }

    func engineKept(_ row: EngineRow) -> Bool { settings.kept(row.part, row.target.key) }

    func engineRows(_ part: EnginePart) -> [EngineRow] { engineRows.filter { $0.part == part } }

    func engineSelectable(_ row: EngineRow) -> Bool { row.state != .noModules && row.state != .unknown }

    func engineOnlyKept(_ build: String) -> Bool { engineBuilds.first { $0.build == build }?.kept ?? false }

    func engineStateLine(_ row: EngineRow) -> String {
        engineOnlyKept(row.target.build) ? "\(row.state.label), \(Engine.keptNote.lowercased())" : row.state.label
    }

    func engineBehind(_ row: EngineRow) -> Bool {
        engineKept(row) && [.outdated, .absent, .half].contains(row.state)
    }

    func setEngineOn(_ row: EngineRow, _ on: Bool) {
        if on, row.target.app != nil, !confirmApp([row]) { objectWillChange.send(); return }
        setEngineSelection([row], on)
    }

    func missingImprovements(_ game: Game) -> [EnginePart] {
        guard !engineRows.isEmpty else { return [] }
        return game.neededParts.filter { part in
            !engineRows(part).contains { [.installed, .outdated].contains($0.state) }
        }
    }

    func setAllEngine(_ part: EnginePart, _ on: Bool) {
        let rows = engineRows(part).filter { engineSelectable($0) && engineKept($0) != on }
        guard !rows.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = on ? "Install \(part.title) into \(rows.count) CrossOver install(s)?"
            : "Remove \(part.title) from \(rows.count) CrossOver install(s)?"
        alert.informativeText = rows.map(\.target.name).joined(separator: "\n")
        alert.addButton(withTitle: on ? "Install" : "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if on, rows.contains(where: { $0.target.app != nil }), !confirmApp(rows.filter { $0.target.app != nil }) { return }
        setEngineSelection(rows, on)
    }

    private func setEngineSelection(_ rows: [EngineRow], _ on: Bool) {
        mutateSettings({ settings in
            for row in rows { settings.setKept(row.part, row.target.key, on) }
        }) {
            await self.runEngineBatch(rows, install: on)
        }
    }

    func confirmApp(_ rows: [EngineRow]) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Change CrossOver itself?"
        alert.informativeText = "MacGameFix puts " + ListFormatter.localizedString(byJoining: Array(Set(rows.map(\.part.title))).sorted())
            + " into " + Array(Set(rows.map(\.target.name))).sorted().joined(separator: ", ")
            + ". macOS asks you to allow MacGameFix under App Management, and the app is signed again ad hoc, "
            + "so CodeWeavers' signature no longer covers it. Turning it off puts CrossOver's own files back."
        alert.addButton(withTitle: "Install")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    nonisolated static func mayChange(_ target: EngineTarget) -> Bool {
        guard target.app != nil else { return true }
        let probe = target.root.appendingPathComponent("lib/wine/.macgamefix-access")
        guard FileManager.default.createFile(atPath: probe.path, contents: Data()) else { return false }
        try? FileManager.default.removeItem(at: probe)
        return true
    }

    private func checkEnginePermissions(_ rows: [EngineRow]) async -> (allowed: [EngineRow], refused: [String]) {
        let may = await Task.detached {
            var result: [String: Bool] = [:]
            for row in rows where result[row.target.root.path] == nil {
                result[row.target.root.path] = Model.mayChange(row.target)
            }
            return result
        }.value
        let refused = rows.filter { may[$0.target.root.path] == false }.map(\.target.name)
        appManagementBlocked = Model.blockedNames(before: appManagementBlocked, checked: rows.map(\.target.name),
                                                  refused: refused)
        return (rows.filter { may[$0.target.root.path] != false }, refused)
    }

    nonisolated static func blockedNames(before: [String], checked: [String], refused: [String]) -> [String] {
        var names: [String] = []
        for name in before.filter({ !checked.contains($0) }) + refused where !names.contains(name) { names.append(name) }
        return names
    }

    func checkAppManagement() async {
        _ = await checkEnginePermissions(engineRows.filter {
            $0.target.app != nil && (engineKept($0) || appManagementBlocked.contains($0.target.name))
        })
    }

    func openAppManagement() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
            NSWorkspace.shared.open(url)
        }
    }

    func engineBatch(_ rows: [EngineRow], install: Bool) {
        Task { await runEngineBatch(rows, install: install) }
    }

    func runEngineBatch(_ rows: [EngineRow], install: Bool) async {
        guard !busy, !rows.isEmpty else { return }
        busy = true
        defer { busy = false }
        let (allowed, blocked) = await checkEnginePermissions(rows)
        let refused = Set(blocked).sorted()
        let needs = refused.isEmpty ? "" : " " + ListFormatter.localizedString(byJoining: refused)
            + " " + (refused.count == 1 ? "needs" : "need") + " App Management: see Improvements."
        guard !allowed.isEmpty else { status = needs.trimmingCharacters(in: .whitespaces); return }
        let rows = allowed
        var failed = 0
        for (n, row) in rows.enumerated() {
            status = "\(install ? "Installing \(row.part.title) into" : "Removing \(row.part.title) from") \(row.target.name)"
                + (rows.count > 1 ? " (\(n + 1) of \(rows.count))…" : "…")
            note(""); note("▸ \(row.part.title) — \(row.target.name) — \(row.target.root.path)")
            let code = await Engine.run(row.target, part: row.part, catalog: modulesDir, install ? [] : ["--restore"]) { line in
                Task { @MainActor in self.note("  " + line) }
            }
            await Task.yield()
            let state = await Engine.status(row.target, part: row.part, catalog: modulesDir)
            let took = install ? state == .installed : state == .absent
            if let i = engineRows.firstIndex(where: { $0.id == row.id }) {
                engineRows[i].state = state
                engineRows[i].outcome = code == 0 && took ? nil : "Failed — see the log in Settings"
            }
            if code != 0 || !took { failed += 1 }
        }
        status = (failed == 0 ? "Done." : "\(failed) of \(rows.count) need attention — see the log in Settings.") + needs
    }

    func scanEngine() {
        guard !busy else { scanEngineWaits = true; return }
        scanEngineWaits = false
        busy = true
        status = "Looking at CrossOver and the NotProton runners…"
        Task {
            let found = await Task.detached { Engine.targets() }.value
            var rows = EnginePart.allCases.flatMap { part in found.map { EngineRow(target: $0, part: part) } }
            for i in rows.indices { rows[i].state = await Engine.status(rows[i].target, part: rows[i].part, catalog: modulesDir) }
            engineRows = rows
            busy = false
            status = found.isEmpty ? "No CrossOver or NotProton runner found." : "\(found.count) CrossOver install(s) found."
            logEvent("Engine scan: \(found.count) CrossOver/NotProton target(s) found.")
            if settings.gameMode {
                _ = await GameMode.keepAsync()
                gameModeLine = GameMode.coverage()
            }
            if !appManagementChecked {
                appManagementChecked = true
                _ = await checkEnginePermissions(rows.filter { $0.target.app != nil && engineKept($0) })
            }
            writePadOnce()
        }
    }

    // MARK: - NotProton Plugins

    func refreshNotProtonPlugins() {
        Task {
            let (states, ver) = await Task.detached(priority: .utility) {
                (NotProtonPlugins.states() ?? [], NotProtonVersion.line())
            }.value
            notProtonPlugins = states
            notProtonVersionLine = ver
            writePadOnce()
        }
    }

    func installNotProtonPlugins(only id: String? = nil) {
        guard !busy else { return }
        busy = true
        notProtonPluginsMessage = ""
        Task {
            let res = await Task.detached(priority: .utility) {
                let r = NotProtonPlugins.install(only: id)
                if !r.refused {
                    _ = NotProtonRow.keepAll()
                    _ = RowsByGame.pass()
                }
                return r
            }.value
            busy = false
            let summary = res.said.joined(separator: " · ")
            notProtonPluginsMessage = summary
            if !summary.isEmpty { logEvent("NotProton plugins: \(summary)") }
            refreshNotProtonPlugins()
        }
    }

    func removeNotProtonPlugin(_ id: String) {
        guard !busy else { return }
        busy = true
        notProtonPluginsMessage = ""
        Task {
            let res = await Task.detached(priority: .utility) {
                NotProtonPlugins.remove(id)
            }.value
            busy = false
            let summary = res.said.joined(separator: " · ")
            notProtonPluginsMessage = summary
            if !summary.isEmpty { logEvent("NotProton plugins: \(summary)") }
            refreshNotProtonPlugins()
        }
    }

    // MARK: - CrossOver Bottle Plugins & Codecs

    func refreshCrossOverPlugins() {
        Task {
            let store = await Task.detached(priority: .utility) { CrossOverPlugins.loadStore() }.value
            crossOverPluginStore = store
        }
    }

    func applyCrossOverPlugins(bottle: URL?, config: CrossOverPlugins.BottleConfig) {
        guard !busy else { return }
        busy = true
        crossOverPluginsMessage = ""
        let catalogDir = resources
        Task {
            let msg = await Task.detached(priority: .utility) {
                if let bottle {
                    return CrossOverPlugins.apply(to: bottle, config: config, catalog: catalogDir)
                } else {
                    return CrossOverPlugins.applyToAllBottles(config: config, catalog: catalogDir)
                }
            }.value
            let updated = await Task.detached(priority: .utility) { CrossOverPlugins.loadStore() }.value
            busy = false
            crossOverPluginStore = updated
            crossOverPluginsMessage = msg
            logEvent("CrossOver plugins: \(msg)")
        }
    }
}
