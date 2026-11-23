// Game Feel (controller profiles, export, and diagnostics) state management.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import UniformTypeIdentifiers

extension Model {
    var padAvailable: Bool {
        engineRows(.controls).contains { row in
            [.installed, .outdated].contains(row.state) && (engineBuilds.first { $0.build == row.target.build }?.files.keys
                .contains { $0.hasSuffix("unix/winebus.so") } ?? false)
        }
    }

    func scanPad() { scan() }

    func updatePadGames(_ games: [InstalledGame], bottles: [URL]? = nil) async {
        padGames = games
        let nameLookup = Dictionary(games.map { ($0.appid, $0.name) }, uniquingKeysWith: { a, _ in a })
        var store: PadStore
        do {
            store = try await PadStore.updateAsync { current in
                for game in games {
                    if var entry = current.games[game.appid], entry.name != game.name {
                        entry.name = game.name
                        current.games[game.appid] = entry
                    }
                }
                _ = current.absorbLog(names: { nameLookup })
            }
        } catch {
            status = "Controller settings could not be read: \(error.localizedDescription)"
            return
        }
        pad = store
        let resolvedBottles: [URL]
        if let bottles {
            resolvedBottles = bottles
        } else {
            resolvedBottles = await Task.detached { Libraries.bottles() }.value
        }
        localProfileNotes = await LocalBottleProfiles.syncAsync(store: store, games: games, bottles: resolvedBottles)
        if padAvailable, await store.learnStore(games) {
            store.writeConfig(presets: padPresets)
            pad = store
        }
    }

    func setPad(_ change: (inout PadStore) -> Void) {
        do {
            let store = try PadStore.update(change)
            store.writeConfig(presets: padPresets)
            pad = store
            let games = padGames
            let bottles = cachedBottles
            Task {
                let resolvedBottles = bottles.isEmpty ? await Task.detached { Libraries.bottles() }.value : bottles
                localProfileNotes = await LocalBottleProfiles.syncAsync(store: store, games: games, bottles: resolvedBottles)
            }
        } catch {
            status = "Controller settings could not be saved: \(error.localizedDescription)"
        }
    }

    func setPadGame(_ game: InstalledGame, _ change: (inout PadOptions) -> Void) {
        setPad { store in
            var entry = store.games[game.appid] ?? PadGame(name: game.name)
            entry.name = game.name
            change(&entry.options)
            store.games[game.appid] = entry.isEmpty ? nil : entry
        }
    }

    func setPadDiagnose(_ game: InstalledGame, _ on: Bool) {
        setPad { store in
            var entry = store.games[game.appid] ?? PadGame(name: game.name)
            entry.name = game.name
            entry.diagnose = on
            store.games[game.appid] = entry.isEmpty ? nil : entry
        }
    }

    func padReport(_ game: InstalledGame) {
        guard savePadReport(game, as: "MacGameFix report") else { return }
        if let link = Issue.new(template: "controller.yml",
                                ["title": "[Controller] \(game.name)",
                                 "game": "\(game.name) (\(LocalGames.identityLabel(game.appid)))"]) {
            NSWorkspace.shared.open(link)
        }
    }

    func padShare(_ game: InstalledGame) {
        guard savePadReport(game, as: "MacGameFix settings") else { return }
        let store = (PadStore.exists ? try? PadStore.load() : nil) ?? pad
        if let link = store.shareIssue(appid: game.appid, name: game.name, presets: padPresets) {
            NSWorkspace.shared.open(link)
        }
    }

    func padVibrates(_ game: InstalledGame) {
        guard savePadReport(game, as: "MacGameFix vibration report") else { return }
        let store = (PadStore.exists ? try? PadStore.load() : nil) ?? pad
        let presets = padPresets, extra = LocalGames.folders
        let log = (try? String(contentsOf: PadStore.log, encoding: .utf8)) ?? ""
        Task {
            let library = await Task.detached {
                ProbeGames.all(extra: extra).first { $0.appid == game.appid }.flatMap { Probe.look($0).padLibrary }
            }.value
            if let link = store.vibratesIssue(appid: game.appid, name: game.name, presets: presets,
                                              library: library, log: log) {
                NSWorkspace.shared.open(link)
            }
        }
    }

    func savePadReport(_ game: InstalledGame, as kind: String) -> Bool {
        let store = (PadStore.exists ? try? PadStore.load() : nil) ?? pad
        let text = store.report(appid: game.appid, name: game.name, presets: padPresets,
                                engines: engineRows.map { ("\($0.target.name) — \($0.part.short)", $0.target.build, engineStateLine($0)) })
        return saveReport(text, as: kind, for: game.name)
    }

    func saveReport(_ text: String, as kind: String, for name: String) -> Bool {
        let day = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate])
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: " ")
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(kind) - \(safe) - \(day).md"
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch {
            logEvent("The report could not be saved: \(error.localizedDescription)")
            return false
        }
        logEvent("Saved \(kind) for \(name).")
        NSWorkspace.shared.activateFileViewerSelecting([url])
        return true
    }

    func exportPad() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MacGameFix controllers.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try pad.export(presets: padPresets).write(to: url, options: .atomic)
            status = "Exported the controller settings of \(pad.games.count) game(s)."
        } catch {
            status = "Could not export: \(error.localizedDescription)"
        }
    }
}
