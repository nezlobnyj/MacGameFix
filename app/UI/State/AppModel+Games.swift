// Game discovery, patch installation/removal, prefix selection, and game launching.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation

extension Model {
    func isKept(_ hit: Hit) -> Bool {
        settings.kept.contains { $0.key == hit.key }
    }

    func setKept(_ hit: Hit, _ on: Bool) {
        if on, hit.game.inApp, !isKept(hit), !confirmGameApps([hit], keep: true) { objectWillChange.send(); return }
        saveKept(hit, on)
    }

    private func saveKept(_ hit: Hit, _ on: Bool) {
        mutateSettings({ settings in
            settings.kept.removeAll { $0.key == hit.key }
            if on {
                settings.kept.append(KeptGame(name: hit.game.name, folder: hit.folder.path,
                    prefixes: hit.game.needsPrefix ? hit.chosen.map(\.path.path) : []))
            }
        }) {
            self.refreshEvents()
            if on && !self.agentOn { self.setAgent(true) }
        }
    }

    func forget(_ line: KeptLine) {
        mutateSettings({ $0.kept.removeAll { $0.key == line.key } }) { self.refreshEvents() }
    }

    func choosePrefix(_ hit: Hit, _ prefix: Prefix, _ on: Bool) {
        guard let i = hits.firstIndex(where: { $0.id == hit.id }) else { return }
        hits[i].chosen = hits[i].prefixes.filter { $0 == prefix ? on : hits[i].chosen.contains($0) }
        if !hits[i].selectable { hits[i].selected = false }
        let chosenPaths = hits[i].chosen.map(\.path.path)
        if settings.kept.contains(where: { $0.key == hit.key }) || settingsTask != nil {
            mutateSettings {
                if let k = $0.kept.firstIndex(where: { $0.key == hit.key }) {
                    $0.kept[k].prefixes = chosenPaths
                }
            }
        }
        let id = hit.id
        Task {
            guard let j = hits.firstIndex(where: { $0.id == id }) else { return }
            let probed = await probe(hits[j])
            if let j = hits.firstIndex(where: { $0.id == id }) { hits[j].state = probed.state }
        }
    }

    func setTestingFixes(_ on: Bool) {
        mutateSettings({ $0.testingFixes = on }) {
            self.loadCatalog()
            let listed = Set(self.games.map(\.name))
            self.hits.removeAll { !listed.contains($0.game.name) }
            self.scan()
        }
    }

    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = "Choose a Steam library, its steamapps/common folder, or a game folder."
        guard panel.runModal() == .OK else { return }
        var list = extraFolders
        for u in panel.urls where !list.contains(u) { list.append(u) }
        extraFolders = list
        scan()
    }

    func removeExtra(_ url: URL) {
        extraFolders = extraFolders.filter { $0 != url }
        scan()
    }

    func scan() {
        guard !busy else { scanWaits = true; return }
        busy = true
        status = "Looking for games…"
        let extra = LocalGames.folders
        let games = self.games
        Task {
            let snapshot = await Task.detached { GameLibrary.scan(catalog: games, extra: extra) }.value
            libraries = snapshot.libraries
            hits = snapshot.hits
            libraryEntries = snapshot.entries
            cachedBottles = snapshot.bottles
            bottleRoots = snapshot.bottleRoots
            programsFolderPath = snapshot.programsFolder.path
            programsFolderExists = snapshot.programsFolderExists
            updateProbeGames(entries: snapshot.entries, probeGames: snapshot.probeGames)
            let gameMode = settings.gameMode
            await Task.detached {
                _ = PadExes.keep(libraries: snapshot.libraries, shortcuts: snapshot.shortcuts)
            }.value
            if gameMode { _ = await GameMode.keepAsync(shortcuts: snapshot.shortcuts) }
            for i in hits.indices where hits[i].game.needsPrefix {
                if let kept = settings.kept.first(where: { $0.key == hits[i].key }) {
                    let chosen = hits[i].prefixes.filter { kept.prefixes.contains($0.path.path) }
                    if !chosen.isEmpty { hits[i].chosen = chosen }
                }
            }
            for id in hits.map(\.id) {
                guard let i = hits.firstIndex(where: { $0.id == id }) else { continue }
                let probed = await probe(hits[i])
                if let j = hits.firstIndex(where: { $0.id == id }) { hits[j] = probed }
            }
            busy = false
            status = "\(libraryEntries.count) game(s), \(hits.count) with available patches."
            logEvent("Scanned \(libraries.count) folder(s): \(libraryEntries.count) game(s), \(hits.count) with available patches.")
            if engineRows.isEmpty { scanEngine() }
            let profiles = await Task.detached { GameLibrary.profiles(snapshot.entries) }.value
            await updatePadGames(profiles, bottles: snapshot.bottles)
        }
    }

    func probe(_ hit: Hit) async -> Hit {
        var hit = hit
        if hit.game.needsPrefix && hit.chosen.isEmpty {
            hit.state = .unknown
            return hit
        }
        let look = await Fixer.look(hit.game, folder: hit.folder, prefixes: hit.chosen.map(\.path.path),
                                    catalog: resources)
        hit.state = look.state
        if !hit.game.needsPrefix { (hit.build, hit.note) = (look.build, look.note) }
        if !hit.selectable { hit.selected = false }
        return hit
    }

    func setFH6Diagnostics(_ on: Bool, hit explicitHit: Hit? = nil) {
        let hit: Hit?
        if let explicitHit, explicitHit.game.exe.lowercased() == "forzahorizon6.exe" {
            hit = explicitHit
        } else {
            let targets = selected.filter { $0.game.exe.lowercased() == "forzahorizon6.exe" }
            hit = targets.count == 1 ? targets.first : nil
        }
        guard !busy, let hit else { return }
        busy = true
        Task {
            let code = await Fixer.run(hit.game, folder: hit.folder, prefixes: hit.chosen.map(\.path.path),
                catalog: resources, [on ? "--diagnostics-on" : "--diagnostics-off"]) { line in
                    Task { @MainActor in self.note(line) }
                }
            status = code == 0 ? "FH6 diagnostics \(on ? "enabled" : "disabled") for the next launch."
                : "Could not change diagnostics — see the log."
            busy = false
        }
    }

    func patchAction(_ hit: Hit, install: Bool, reinstall: Bool = false, keep: Bool = false) {
        guard !busy else { return }
        for i in hits.indices { hits[i].selected = hits[i].id == hit.id && hits[i].selectable }
        if !install && (isKept(hit) || settingsTask != nil) {
            mutateSettings({ $0.kept.removeAll { $0.key == hit.key } }) {
                self.refreshEvents()
                self.apply(install: false, reinstall: reinstall, keep: keep, only: [hit])
            }
            return
        }
        apply(install: install, reinstall: reinstall, keep: keep)
    }

    func apply(install: Bool, reinstall: Bool = false, keep: Bool = false, only: [Hit]? = nil) {
        guard !busy else { return }
        let targets = (only ?? selected).filter { install ? $0.blocker == nil && (reinstall || $0.state != .installed) : $0.state != .absent }
        guard !targets.isEmpty else {
            status = install ? "Nothing selected needs installing." : "Nothing selected is installed."
            return
        }
        if install, !confirmGameApps(targets.filter(\.game.inApp), keep: keep) { return }
        busy = true
        Task {
            var failed = 0
            for (index, hit) in targets.enumerated() {
                let doing = "\(install ? "Installing" : "Removing") \(hit.game.name) (\(index + 1) of \(targets.count))"
                status = doing + "…"
                note(""); note("▸ \(hit.game.name) — \(hit.folder.path)")
                if hit.game.needsPrefix { for p in hit.chosen { note("  into the \(p.label)") } }
                let started = Date()
                let code = await Fixer.run(hit.game, folder: hit.folder, prefixes: hit.chosen.map(\.path.path),
                                           catalog: resources, install ? [] : ["--restore"],
                                           onProgress: { fraction in
                    Task { @MainActor in
                        self.progress = fraction
                        self.status = doing + ": \(Int(fraction * 100)) %"
                    }
                }) { line in
                    Task { @MainActor in self.note("  " + line) }
                }
                await Task.yield()
                progress = nil
                let long = install && Date().timeIntervalSince(started) >= Self.longInstall
                if let i = hits.firstIndex(where: { $0.id == hit.id }) {
                    var h = await probe(hits[i])
                    guard let j = hits.firstIndex(where: { $0.id == hit.id }) else { continue }
                    let took = install ? h.state == .installed
                        : h.state == .absent || (hit.state == .noRecipe && h.state == .noRecipe)
                    if code != 0 { failed += 1; h.outcome = "Failed — see the log" }
                    else if !took { failed += 1; h.outcome = "Did not take — see the log" }
                    else {
                        h.outcome = nil
                        if install && keep && h.keepable { saveKept(h, true) }
                    }
                    h.selected = false
                    hits[j] = h
                    if long {
                        let name = hit.game.name, good = code == 0 && took
                        Task.detached {
                            await Notifier.say(name, good ? "The fix is installed: the game is ready to play."
                                                          : "The install did not finish. MacGameFix's log says why.")
                        }
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            }
            busy = false
            status = failed == 0 ? "Done: \(targets.count) game(s)." : "Done, \(failed) of \(targets.count) need attention."
        }
    }

    func confirmGameApps(_ hits: [Hit], keep: Bool = false) -> Bool {
        guard !hits.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = hits.count == 1 ? "Change \(hits[0].game.name)'s app?" : "Change \(hits.count) games' apps?"
        alert.informativeText = (hits.count == 1
            ? "MacGameFix writes the recipe's bytes into its executable and signs it again ad hoc, so the developer's "
                + "signature no longer covers the executable."
            : "MacGameFix writes the recipe's bytes into the executables of "
                + ListFormatter.localizedString(byJoining: hits.map(\.game.name))
                + " and signs each again ad hoc, so the developers' signatures no longer cover them.")
            + " macOS may ask you to allow MacGameFix under App Management. Remove puts the original back from the "
            + "copy MacGameFix keeps."
            + (keep ? " With Keep on, the agent does this in the background whenever the fix is missing, after a game "
                + "update too, without asking again." : "")
        alert.addButton(withTitle: keep ? "Keep" : "Install")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func launch(_ entry: LibraryEntry, bottle: URL? = nil) {
        if entry.profile.launchScript != nil { launchLocalGame(entry.profile); return }
        if entry.profile.isSteam && bottle == nil {
            if let url = URL(string: "steam://rungameid/" + entry.profile.appid) { NSWorkspace.shared.open(url) }
            return
        }
        if let patch = hitsByID[entry.hitID ?? ""], patch.game.inApp,
           let appIndex = patch.game.carrierDir.split(separator: "/").firstIndex(where: { $0.lowercased().hasSuffix(".app") }) {
            let components = patch.game.carrierDir.split(separator: "/")
            let appPath = components[...appIndex].joined(separator: "/")
            NSWorkspace.shared.open(entry.folder.appendingPathComponent(appPath))
            return
        }
        var origin = bottle ?? entry.profile.bottle ?? entry.steamBottles.first
        if origin == nil {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true; panel.canChooseFiles = false
            panel.message = "This manually added game has no shortcut. Choose its existing CrossOver bottle."
            guard panel.runModal() == .OK, let chosen = panel.url,
                  FileManager.default.fileExists(atPath: chosen.appendingPathComponent("cxbottle.conf").path) else { return }
            origin = chosen
        }
        guard let origin else { return }
        var targets = Engine.targets().filter { $0.app != nil }
        let matching = targets.filter { target in
            let conf = target.root.appendingPathComponent("etc/CrossOver.conf")
            return Libraries.bottleRoots(home: Paths.home, configuredPath: nil, configurationFiles: [conf])
                .contains { $0.path == origin.deletingLastPathComponent().resolvingSymlinksInPath().path }
        }
        if !matching.isEmpty { targets = matching }
        guard !targets.isEmpty else { status = "No CrossOver installation is available to launch this bottle."; return }
        var selected = 0
        if targets.count > 1 {
            let alert = NSAlert()
            alert.messageText = "Launch with CrossOver"
            alert.informativeText = "Choose the installation for “\(origin.lastPathComponent)”."
            let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 400, height: 28))
            picker.addItems(withTitles: targets.map(\.name))
            alert.accessoryView = picker
            alert.addButton(withTitle: "Launch"); alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            selected = picker.indexOfSelectedItem
        }
        do {
            let process = Process()
            process.executableURL = targets[selected].root.appendingPathComponent("bin/wine")
            process.arguments = ["--bottle", origin.lastPathComponent, "--start",
                                 entry.profile.isSteam ? "steam://rungameid/" + entry.profile.appid : (entry.profile.executable?.path ?? entry.folder.path)]
            var env = ProcessInfo.processInfo.environment
            env["WINEPREFIX"] = origin.path
            env["CX_BOTTLE_PATH"] = origin.deletingLastPathComponent().path
            process.environment = env
            try process.run()
            logEvent("Launched \(entry.profile.name) with \(targets[selected].name) in \(origin.lastPathComponent).")
        } catch {
            status = "Could not launch \(entry.profile.name): \(error.localizedDescription)"
            logEvent("Could not launch \(entry.profile.name): \(error.localizedDescription)")
        }
    }

    /// Launch the original shortcut in its own bottle, as CrossOver does.
    func launchLocalGame(_ game: InstalledGame) {
        do {
            pad.writeConfig(presets: padPresets)
            let bottles = cachedBottles.isEmpty ? Libraries.bottles() : cachedBottles
            localProfileNotes = LocalBottleProfiles.sync(store: pad, games: padGames, bottles: bottles)
            PadExes.keep()
            if settings.gameMode { GameMode.keep() }
            try LocalGameLaunch.start(game: game)
            status = "Started \(game.name) in \(game.bottle?.lastPathComponent ?? "its original bottle")."
            logEvent("Started \(game.name) in \(game.bottle?.lastPathComponent ?? "its original bottle").")
        } catch {
            status = error.localizedDescription
            logEvent("Could not launch \(game.name): \(error.localizedDescription)")
            let failure = NSAlert()
            failure.messageText = "Could not launch \(game.name)"
            failure.informativeText = error.localizedDescription
            failure.runModal()
        }
    }

    func refreshSteamShortcuts() {
        Task {
            steamShortcuts = await Task.detached(priority: .utility) {
                SteamArtwork.shortcuts()
            }.value
        }
    }

    func matchingSteamShortcut(for entry: LibraryEntry) -> SteamArtwork.Shortcut? {
        guard !steamShortcuts.isEmpty else { return nil }
        let targetExe = entry.profile.executable?.canonicalPath.lowercased()
        let targetName = entry.profile.name.lowercased()
        return steamShortcuts.first { sc in
            let scExe = sc.exe.trimmingCharacters(in: CharacterSet(charactersIn: "\"")).lowercased()
            if let targetExe, !scExe.isEmpty, scExe == targetExe { return true }
            return sc.appname.lowercased() == targetName
        }
    }

    func launchViaNotProton(_ shortcut: SteamArtwork.Shortcut) {
        guard let url = SteamArtwork.launchURL(shortcut: shortcut) else { return }
        NSWorkspace.shared.open(url)
        status = "Launching \(shortcut.appname) via NotProton (Steam)…"
        logEvent("Launched \(shortcut.appname) via NotProton (\(url.absoluteString)).")
    }
}
