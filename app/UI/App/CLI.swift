// Entry point and headless CLI commands for the agent, reports, and tests.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CryptoKit
import Foundation

#if !MACGAMEFIX_TEST
@main
#endif
enum Entry {
    static func main() {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        func wait(_ work: @escaping @Sendable () async -> Int32) -> Never {
            let done = DispatchSemaphore(value: 0)
            let box = ExitBox()
            Task.detached { box.code = await work(); done.signal() }
            done.wait()
            exit(box.code)
        }
        if args.contains("--agent") {
            handoffIfAlreadyRunning(openWindow: false, review: false)
            MainActor.assumeIsolated { Agent.runForever() }
        }
        if args.contains("--menu-report") {
            let settings = AutoSettings.load(), state = AgentState.load()
            let lines = KeptLine.all(settings: settings, state: state)
            print("news | \(state.news(since: settings.seen) ? "yes" : "no")")
            for group in KeptLine.summary(lines) { print("summary | \(group.text)") }
            for line in lines {
                print("\(line.name) | \(line.word)\(line.detail.map { " | " + $0 } ?? "")\(line.report == nil ? "" : " | report")")
            }
            if let version = state.waitingApp { print("app | Update to MacGameFix \(version)…") }
            exit(0)
        }
        if args.contains("--updates-report") {
            let downloaded = args.contains("--downloaded")
            wait {
                let settings = AutoSettings.load(), state = AgentState.load()
                print("app | MacGameFix \(Catalog.appVersion)")
                print("fixes | \(UpdateWords.catalog(Catalog.active().manifest?.version ?? 0))")
                print("modules | \(UpdateWords.catalog(Catalog.active(.modules).manifest?.version ?? 0))")
                print("plugins | \(UpdateWords.catalog(Catalog.active(.plugins).manifest?.version ?? 0))")
                print("looks | \(settings.updatesOff ? "never" : settings.updateWords)")
                print("looked | \(UpdateWords.looked(state.lastLook))")
                let dir = Catalog.active().dir
                var behind: [String] = []
                for hit in Libraries.find(Catalog.games(in: dir), extra: []).hits
                where !(hit.game.needsPrefix && hit.chosen.isEmpty) {
                    let word = await Fixer.status(hit.game, folder: hit.folder, prefixes: hit.chosen.map(\.path.path), catalog: dir)
                    if word == .outdated, !behind.contains(hit.game.name) { behind.append(hit.game.name) }
                }
                print("games | \(behind.isEmpty ? "none" : UpdateWords.behind(behind))")
                let offer = settings.appUpdates ? try? await AppUpdate.check() : nil
                let cannot = AppUpdate.whyNot()
                var ready: String?
                if downloaded, let offer, cannot == nil {
                    do {
                        let checked = try await AppUpdate.prepare(offer)
                        ready = checked.version
                        try? FileManager.default.removeItem(at: checked.staging)
                    } catch {
                        print("refused | \(error.localizedDescription)")
                    }
                }
                let parts = (offer.map { ["MacGameFix \($0.version)"] } ?? [])
                    + (state.waiting != nil ? ["new fixes"] : []) + (state.waitingModules != nil ? ["new Wine modules"] : [])
                    + (state.waitingPlugins != nil ? ["new NotProton plugins"] : [])
                guard !parts.isEmpty else { print("notice | none"); return 0 }
                let step = UpdateWords.step(catalogsWait: state.catalogsWait,
                                            appReady: ready != nil, appCannot: cannot != nil)
                print("notice | \(UpdateWords.notice(step, parts: parts, ready: ready))")
                print("button | \(step.rawValue)")
                if offer != nil, let cannot { print("cannot | \(cannot)") }
                return 0
            }
        }
        if args.contains("--app-update-check") || args.contains("--app-update") {
            let install = args.contains("--app-update")
            wait {
                do {
                    guard let offer = try await AppUpdate.check() else {
                        print("up to date (\(Catalog.appVersion))")
                        return 0
                    }
                    print("available \(offer.version)")
                    let brings = Notes.line(offer.notes)
                    if !brings.isEmpty { print("brings \(brings)") }
                    guard install else { return 0 }
                    try AppUpdate.install(try await AppUpdate.prepare(offer))
                    print("installed \(offer.version)")
                    return 0
                } catch {
                    print("refused: \(error.localizedDescription)")
                    return 1
                }
            }
        }
        if args.contains("--agent-once") {
            wait {
                for e in await Agent.pass(notify: false) {
                    print("\(e.failed ? "FAILED" : "ok") \(e.game): \(e.message)")
                    if let r = e.report { print("report \(r)") }
                }
                return 0
            }
        }
        if args.contains("--pad-write") {
            wait {
                let installed = SteamGames.installed()
                let nameLookup = Dictionary(installed.map { ($0.appid, $0.name) }, uniquingKeysWith: { a, _ in a })
                guard var store = try? PadStore.update({ _ = $0.absorbLog(names: { nameLookup }) }) else { return 1 }
                _ = await store.learnStore(installed)
                try? store.save()
                store.writeConfig(presets: PadPresets.load())
                PadExes.keep()
                print("pad.conf and \((try? FileManager.default.contentsOfDirectory(atPath: PadStore.perGame.path).count) ?? 0) per-game file(s) written")
                return 0
            }
        }
        if let i = args.firstIndex(of: "--pad-export"), i + 1 < args.count {
            try? PadStore.load().export(presets: PadPresets.load()).write(to: URL(fileURLWithPath: args[i + 1]))
            exit(0)
        }
        if args.contains("--pad-report") {
            let store = (try? PadStore.load()) ?? PadStore(), presets = PadPresets.load()
            print("every game | " + store.defaults.lines.joined(separator: " "))
            for appid in Set(store.games.keys).union(presets.keys).sorted() {
                let seen = (store.games[appid]?.seen.keys.sorted() ?? []).map(\.rawValue).joined(separator: ",")
                print("\(appid) | \(store.games[appid]?.name ?? presets[appid]?.title ?? "") | "
                      + store.effective(appid, presets: presets).lines.joined(separator: " ") + " | seen \(seen)")
            }
            exit(0)
        }
        if args.contains("--games-report") {
            let (dir, _) = Catalog.active()
            for hit in Libraries.find(Catalog.games(in: dir), extra: []).hits {
                var parts = [hit.game.name, hit.game.requirementNote ?? "no special requirement"]
                if hit.game.byHand != nil { parts.append("installed from the window only") }
                if hit.game.needsPrefix {
                    parts.append(hit.chosen.isEmpty ? "no prefix"
                                 : (hit.game.prefixDLLs ? "DLLs into the " : "keys into the ")
                                   + hit.chosen.map(\.label).joined(separator: " and the "))
                }
                print(parts.joined(separator: " | "))
            }
            exit(0)
        }
        if let i = args.firstIndex(of: "--blocked-names"), i + 3 < args.count {
            func list(_ s: String) -> [String] { s.split(separator: ";").map(String.init) }
            print(Model.blockedNames(before: list(args[i + 1]), checked: list(args[i + 2]), refused: list(args[i + 3]))
                .joined(separator: ";"))
            exit(0)
        }
        if let i = args.firstIndex(where: { $0.hasPrefix("--fans-") }) {
            if args[i] == "--fans-install" || args[i] == "--fans-remove" {
                if let error = Fans.change(install: args[i] == "--fans-install") { print(error); exit(1) }
            }
            print(Fans.state().rawValue)
            exit(0)
        }
        if args.contains("--shader-cache-keep") || args.contains("--shader-cache-report") {
            if args.contains("--shader-cache-keep") { ShaderCache.keepAll().forEach { print($0) } }
            print(ShaderCache.coverage())
            exit(0)
        }
        if args.contains("--game-mode-keep") || args.contains("--game-mode-remove") || args.contains("--game-mode-report") {
            if args.contains("--game-mode-remove") { GameMode.remove(); exit(0) }
            if args.contains("--game-mode-keep") { GameMode.keep().forEach { print($0) } }
            for loader in GameMode.loaders() {
                let dir = GameMode.winetemp(for: loader.path)
                let macos = GameMode.bundle(for: loader).appendingPathComponent("Contents/MacOS").path + "/"
                let links = ((try? FileManager.default.contentsOfDirectory(atPath: dir?.path ?? "")) ?? [])
                    .filter { (try? FileManager.default.destinationOfSymbolicLink(atPath: dir!.appendingPathComponent($0).path))?
                        .hasPrefix(macos) == true }
                print("\(loader.target.name) | \(loader.arch) | \(dir?.lastPathComponent ?? "no folder") | \(links.count) linked")
            }
            exit(0)
        }
        if args.contains("--engine-report") {
            let (dir, _) = Catalog.active(.modules)
            let builds = Engine.builds(in: dir)
            wait {
                for t in Engine.targets() {
                    var line = "\(t.name) | \(t.build)\(t.fex ? " | fex" : "") | \(await Engine.status(t, catalog: dir))"
                    if builds.first(where: { $0.build == t.build })?.kept ?? false { line += " | kept" }
                    for part in EnginePart.allCases { line += " | \(part.rawValue) \(await Engine.status(t, part: part, catalog: dir))" }
                    print(line)
                }
                return 0
            }
        }
        if let i = args.firstIndex(of: "--pad-game-report"), i + 2 < args.count {
            let (dir, _) = Catalog.active(.modules)
            let appid = args[i + 1], path = args[i + 2]
            wait {
                var engines: [(name: String, build: String, state: String)] = []
                for t in Engine.targets() { engines.append((t.name, t.build, await Engine.status(t, catalog: dir).label)) }
                let store = (try? PadStore.load()) ?? PadStore()
                let name = store.games[appid]?.name ?? SteamGames.installed().first { $0.appid == appid }?.name ?? appid
                try? store.report(appid: appid, name: name, presets: PadPresets.load(), engines: engines)
                    .write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
                return 0
            }
        }
        if let i = args.firstIndex(of: "--probe-report"), i + 2 < args.count {
            let appid = args[i + 1], path = args[i + 2]
            guard let game = ProbeGames.all().first(where: { $0.appid == appid }) else { print("no such game: \(appid)"); exit(1) }
            let symptom = i + 3 < args.count ? ProbeSymptom.allCases.first { "\($0)" == args[i + 3] } ?? .other : .other
            let fix = Catalog.games(in: Catalog.active().dir).first { $0.isRooted(at: game.folder) }?.name
            let log = (try? String(contentsOf: PadStore.log, encoding: .utf8)) ?? ""
            let text = Probe.report(game, symptom: symptom.rawValue, findings: Probe.look(game), fix: fix, engines: [],
                                    padLines: log.split(separator: "\n").map(String.init).filter { $0.contains(" game=\(appid) ") })
            try? text.write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
            exit(0)
        }
        if args.contains("--probe-games") {
            for game in ProbeGames.all() { print("\(game.appid) | \(game.name) | \(game.places.joined(separator: ", "))") }
            exit(0)
        }
        let sessionLog = ProcessInfo.processInfo.environment["MACGAMEFIX_SESSION_LOG"]
            .flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?.components(separatedBy: "\n") ?? []
        if let i = args.firstIndex(of: "--fix-report"), i + 2 < args.count {
            let name = args[i + 1], path = args[i + 2]
            let kind = i + 3 < args.count ? FixReport.Kind(rawValue: args[i + 3]) ?? .works : .works
            let (dir, _) = Catalog.active(), (modules, _) = Catalog.active(.modules)
            wait {
                let row = await FixReport.row(name, kind: kind, catalog: dir)
                guard let hit = row.hit else { print(row.why); return 1 }
                var engines: [(name: String, build: String, state: String)] = []
                for t in Engine.targets() { engines.append((t.name, t.build, await Engine.status(t, catalog: modules).label)) }
                let session = FixReport.session(sessionLog, game: hit.game.name, folder: hit.folder)
                let made = await FixReport.make(hit, kind: kind, catalog: dir, session: session, engines: engines)
                try? made.text.write(to: URL(fileURLWithPath: path), atomically: true, encoding: .utf8)
                return 0
            }
        }
        if let name = value("--fix-works-url") ?? value("--works-without-url") {
            let kind: FixReport.Kind = value("--fix-works-url") != nil ? .works : .without
            let (dir, _) = Catalog.active()
            wait {
                let row = await FixReport.row(name, kind: kind, catalog: dir)
                guard let hit = row.hit else { print(row.why); return 1 }
                let session = FixReport.session(sessionLog, game: hit.game.name, folder: hit.folder)
                print(FixReport.issue(await FixReport.facts(hit, kind: kind, catalog: dir, session: session))?.absoluteString ?? "")
                return 0
            }
        }
        if let appid = value("--pad-share-url") {
            let store = (try? PadStore.load()) ?? PadStore()
            let name = store.games[appid]?.name ?? SteamGames.installed().first { $0.appid == appid }?.name ?? appid
            print(store.shareIssue(appid: appid, name: name, presets: PadPresets.load())?.absoluteString ?? "")
            exit(0)
        }
        if let appid = value("--pad-vibrates-url") {
            let store = (try? PadStore.load()) ?? PadStore()
            let name = store.games[appid]?.name ?? SteamGames.installed().first { $0.appid == appid }?.name ?? appid
            let library = ProbeGames.all().first { $0.appid == appid }.flatMap { Probe.look($0).padLibrary }
            let log = (try? String(contentsOf: PadStore.log, encoding: .utf8)) ?? ""
            print(store.vibratesIssue(appid: appid, name: name, presets: PadPresets.load(), library: library,
                                      log: log)?.absoluteString ?? "")
            exit(0)
        }
        #if DEBUG
        if let root = value("--engine-install") ?? value("--engine-remove") {
            let (dir, _) = Catalog.active(.modules)
            let path = Engine.resolved(root)
            guard let target = Engine.targets().first(where: { $0.key == path })
            else { print("not a CrossOver this app knows: \(root)"); exit(1) }
            let part = value("--part").flatMap(EnginePart.init(rawValue:))
            if value("--part") != nil, part == nil { print("unknown improvement: \(value("--part")!)"); exit(2) }
            let remove = args.contains("--engine-remove")
            wait {
                let code = await Engine.run(target, part: part, catalog: dir, remove ? ["--restore"] : []) { print($0) }
                if code == 0 {
                    do {
                        try await AutoSettings.updateAsync { settings in
                            for p in part.map({ [$0] }) ?? EnginePart.allCases { settings.setKept(p, target.key, !remove) }
                        }
                    } catch {
                        print("Could not save settings: \(error.localizedDescription)")
                        return 1
                    }
                }
                return code
            }
        }
        if let source = value("--update-from") {
            let key = value("--pubkey") ?? Updater.publicKey
            let kind = CatalogKind(rawValue: value("--kind") ?? "fixes") ?? .fixes
            wait {
                do {
                    print(try await Updater.update(kind, from: URL(fileURLWithPath: source), publicKey: key))
                    return 0
                } catch {
                    print("refused: \(error.localizedDescription)")
                    return 1
                }
            }
        }
        #endif
        if let path = value("--new-signing-key") {
            let key = Curve25519.Signing.PrivateKey()
            guard FileManager.default.createFile(atPath: path, contents: Data((key.rawRepresentation
                .base64EncodedString() + "\n").utf8), attributes: [.posixPermissions: 0o600]) else { exit(1) }
            print(key.publicKey.rawRepresentation.base64EncodedString())
            exit(0)
        }
        if let out = value("--make-catalog"), let key = value("--key") {
            let resources = value("--from").map { URL(fileURLWithPath: $0) }
                ?? Bundle.main.resourceURL ?? URL(fileURLWithPath: ".")
            let kinds = CatalogKind.allCases.filter { Catalog.manifest(in: resources, $0) != nil }
            guard !kinds.isEmpty else { print("no catalog.json"); exit(1) }
            do {
                for kind in kinds {
                    let manifest = Catalog.manifest(in: resources, kind)!
                    try Updater.makeRelease(kind, from: resources, to: URL(fileURLWithPath: out),
                                            keyFile: URL(fileURLWithPath: key), version: manifest.version,
                                            minimumApp: manifest.minimumApp, names: manifest.files.keys.sorted(),
                                            notes: manifest.notes)
                    print("\(kind.stem) \(manifest.version) written to \(out)")
                }
                exit(0)
            } catch {
                print("could not write the catalog: \(error.localizedDescription)")
                exit(1)
            }
        }
        handoffIfAlreadyRunning(openWindow: true, review: args.contains("--review"))
        MainActor.assumeIsolated {
            MenuBarAgent.runApp(showWindow: true, review: args.contains("--review"))
        }
    }

    /// Single-instance guard: if another MacGameFix process with the same bundle
    /// identifier is already running, ask it to open/focus its window (when not
    /// `--agent`) and exit immediately so duplicate Dock icons and processes never appear.
    private static func handoffIfAlreadyRunning(openWindow: Bool, review: Bool) {
        guard let bid = Bundle.main.bundleIdentifier, !bid.isEmpty else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        guard let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bid)
            .first(where: { $0.processIdentifier != me }) else { return }
        if openWindow {
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("\(bid).open-window"),
                object: nil,
                userInfo: ["review": review],
                deliverImmediately: true
            )
            existing.activate(options: [.activateAllWindows])
        }
        exit(0)
    }
}

private final class ExitBox: @unchecked Sendable { var code: Int32 = 0 }
