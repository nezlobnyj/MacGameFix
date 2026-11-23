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
            let error = await Task.detached { Fans.change(install: on) }.value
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

    func refreshFans() {
        fansState = Fans.state()
        fansLine = Fans.lastLine()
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
        mutateSettings({ $0.setKept(row.part, row.target.key, on) }) {
            await self.runEngineBatch([row], install: on)
        }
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

    func allowedToChange(_ rows: [EngineRow]) -> [EngineRow] {
        var may: [String: Bool] = [:]
        for row in rows where may[row.target.root.path] == nil { may[row.target.root.path] = Model.mayChange(row.target) }
        let blocked = rows.filter { may[$0.target.root.path] == false }
        appManagementBlocked = Model.blockedNames(before: appManagementBlocked, checked: rows.map(\.target.name),
                                                  refused: blocked.map(\.target.name))
        return rows.filter { row in !blocked.contains { $0.id == row.id } }
    }

    nonisolated static func blockedNames(before: [String], checked: [String], refused: [String]) -> [String] {
        var names: [String] = []
        for name in before.filter({ !checked.contains($0) }) + refused where !names.contains(name) { names.append(name) }
        return names
    }

    func checkAppManagement() {
        _ = allowedToChange(engineRows.filter {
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
        let allowed = allowedToChange(rows)
        let refused = Array(Set(rows.filter { row in !allowed.contains { $0.id == row.id } }.map(\.target.name))).sorted()
        let needs = refused.isEmpty ? "" : " " + ListFormatter.localizedString(byJoining: refused)
            + " " + (refused.count == 1 ? "needs" : "need") + " App Management: see Improvements."
        guard !allowed.isEmpty else { status = needs.trimmingCharacters(in: .whitespaces); return }
        let rows = allowed
        busy = true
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
        busy = false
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
                let apps = rows.filter { $0.target.app != nil && engineKept($0) }
                    .reduce(into: [EngineRow]()) { kept, row in if !kept.contains(where: { $0.target.id == row.target.id }) { kept.append(row) } }
                if !apps.isEmpty { _ = allowedToChange(apps) }
            }
            if padAvailable && !padWritten {
                padWritten = true
                let fresh = !PadStore.exists
                setPad { if fresh { $0 = PadStore() } }
            }
        }
    }
}
