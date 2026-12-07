// The Wine modules: the one part of MacGameFix that changes CrossOver itself.
//
// Patched Wine files (engine/README.md) go into a CrossOver app or a NotProton
// runner. They are two improvements, each turned on and off on its own in the
// Improvements tab: the DualSense's controls, and Rosetta's CPU for copy
// protection. As with the game fixes, the app decides nothing: engine-modules.sh,
// carried in the catalog with the modules, answers --status, installs on a plain
// run and undoes with --restore, for one improvement with --part. This file finds
// the places they can go and runs it.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A CrossOver the modules can go into: an app, or a NotProton runner.
struct EngineTarget: Identifiable, Hashable {
    /// The folder that holds lib/wine.
    let root: URL
    /// CrossOver's build, as CFBundleVersion and the runner folders name it.
    let build: String
    /// "CrossOver Preview 20261006", or "NotProton runner crossover-27.0.0.41069-fex".
    var name: String
    /// The app, for a CrossOver app; nil for a runner.
    let app: URL?
    /// Whether it has the FEX (arm64) side as well as the Intel one.
    let fex: Bool
    /// How people tell the release apart: "Preview 20261006", or "26.3" for a stable one.
    var release: String = ""

    var id: String { root.path }
    /// The folder with symlinks resolved, as the settings keep it: /var and
    /// /private/var are one place.
    var key: String { root.resolvingSymlinksInPath().path }
}

/// One improvement the Wine modules make, installed and removed on its own
/// (engine-modules.sh --part).
enum EnginePart: String, CaseIterable, Identifiable {
    case controls, rosetta

    var id: String { rawValue }
    var argument: String { "--part=\(rawValue)" }

    /// Hybrid mode keeps both DualSense controllers and Copy protection under Rosetta
    /// offered for standalone CrossOver.app (NotProton runners skip retired modules via LEAVE).
    static let offered: [EnginePart] = EnginePart.allCases

    var title: String {
        switch self {
        case .controls: return "DualSense controllers"
        case .rosetta: return "Copy protection under Rosetta"
        }
    }

    /// What it does, in one line under its title.
    var summary: String {
        switch self {
        case .controls: return "Haptics, adaptive triggers, Bluetooth as a cable, and XInput's vibration."
        case .rosetta: return "CPU compatibility under Rosetta, plus corrected timers and guarded exception acceleration for FH6 on Preview 41073."
        }
    }

    /// The longer account, for the section's help.
    var detail: String {
        switch self {
        case .controls:
            return "Patched winebus, hidclass, xinput, mmdevapi, setupapi, xaudio2 and winecoreaudio, on both sides. "
                + "Games find the pad's haptic output, set its trigger effects and rumble it as on Windows; "
                + "Game Feel sets the options per game."
        case .rosetta:
            return "Paired ntdll.so and ntdll.dll on Preview 41073's Intel side; ntdll.so on older supported builds. It runs a cpuid Rosetta skips after self-modifying code, "
                + "emulates CLWB, RDPID and hardware breakpoints, and reports faults as Windows does. "
                + "On Preview 41073 it also keeps the threadpool's timer thread from waking in a loop, on both sides, and on the FEX side "
                + "it stores async I/O status wherever a game puts it. "
                + "FH6 exception acceleration remains opt-in and game-build guarded; its fix applies the options. Other builds retain their existing CPU fixes."
        }
    }

    /// Its symbol beside the title.
    var symbol: String {
        switch self {
        case .controls: return "gamecontroller"
        case .rosetta: return "cpu"
        }
    }

    /// The one thing to know under its switches.
    var footer: String {
        switch self {
        case .controls: return "Game Feel sets its options per game. Quit a CrossOver's games before changing it."
        case .rosetta: return "The CPU changes are for the Intel side only. The CPUID bits a game asks for come with that game's fix."
        }
    }

    /// The short name in a status line or a log.
    var short: String {
        switch self {
        case .controls: return "controllers"
        case .rosetta: return "Rosetta CPU"
        }
    }

    /// Whether a build of the modules carries this improvement, from its file list.
    func carried(by build: EngineBuild) -> Bool {
        switch self {
        case .controls: return build.files.keys.contains { $0.hasSuffix("unix/winecoreaudio.so") }
        case .rosetta: return build.files.keys.contains("x86_64-unix/ntdll.so")
        }
    }
}

/// The installer's word for one CrossOver.
enum EngineState: Equatable {
    case unknown, installed, outdated, leaving, half, absent, noModules

    var label: String {
        switch self {
        case .unknown: return "…"
        case .installed: return "Installed"
        case .outdated: return "Update available"
        case .leaving: return "Retiring to NotProton plugins"
        case .half: return "Partly installed"
        case .absent: return "Not installed"
        case .noModules: return "Not available for this build yet"
        }
    }
}

/// One CrossOver build the catalog carries modules for, from engine-modules.json.
struct EngineBuild: Decodable {
    let build: String
    let crossover: String
    let wine: String
    let files: [String: String]
    /// "maintained" or "kept" (engine/support.json); a catalog older than that file says nothing.
    var support: String?

    /// An older Preview's modules: they stay as they were last built, and nothing new is
    /// built or checked for them. The stable CrossOver and the latest Preview are maintained.
    var kept: Bool { support == "kept" }
}

enum Engine {
    static let script = "engine-modules.sh"
    /// CrossOver's own files, kept while the modules are in.
    static var backups: URL { Paths.support.appendingPathComponent("engine-backup") }
    /// NotProton's folder, which holds its runners.
    static var notproton: URL { Paths.home.appendingPathComponent("Library/Application Support/notproton") }

    /// A value of a CrossOver .conf file, written as "Key" = "value".
    static func confValue(_ key: String, in conf: String) -> String? {
        KeyValueParser.firstValue(forKey: key, in: conf)
    }

    /// What a CrossOver whose modules are only kept is told, wherever it is listed.
    static let keptNote = "No longer maintained"
    static let keptDetail = "Its modules stay as they were last built: nothing new is built or tested for this CrossOver. "
        + "The stable CrossOver and the latest Preview are maintained."

    static func builds(in catalog: URL) -> [EngineBuild] {
        struct Table: Decodable { let builds: [EngineBuild] }
        guard let verified = Updater.loadVerifiedCatalog(dir: catalog, kind: .modules,
                                                         assetFilter: { $0 == "engine-modules.json" }),
              let data = verified.files["engine-modules.json"] else { return [] }
        return (try? JSONDecoder().decode(Table.self, from: data))?.builds ?? []
    }

    /// The release, from the BuildTag CodeWeavers writes into every CrossOver's
    /// etc/CrossOver.conf ("cxpreview-20261006-rc2"); a stable one by its version.
    static func release(of root: URL, build: String) -> String {
        let conf = (try? String(contentsOf: root.appendingPathComponent("etc/CrossOver.conf"), encoding: .utf8)) ?? ""
        if let tag = confValue("BuildTag", in: conf), tag.hasPrefix("cxpreview-") {
            return "Preview " + tag.dropFirst("cxpreview-".count).prefix(8)
        }
        let parts = build.split(separator: ".")
        return parts.count >= 2 ? "\(parts[0]).\(parts[1])" : build
    }

    static func targets() -> [EngineTarget] {
        let fm = FileManager.default
        var found: [EngineTarget] = []
        func sortedContents(of directory: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        func addTarget(root: URL, build: String, app: URL?) {
            guard fm.fileExists(atPath: root.appendingPathComponent("lib/wine/x86_64-unix/ntdll.so").path) else { return }
            let release = release(of: root, build: build)
            let name = (app == nil ? "NotProton runner · CrossOver " : "CrossOver ") + release
            let fex = fm.fileExists(atPath: root.appendingPathComponent("lib/wine/aarch64-unix").path)
            found.append(EngineTarget(root: root, build: build, name: name, app: app, fex: fex, release: release))
        }
        let appDirs = ProcessInfo.processInfo.environment["MACGAMEFIX_HOME"] == nil
            ? [URL(fileURLWithPath: "/Applications"), Paths.home.appendingPathComponent("Applications")]
            : [Paths.home.appendingPathComponent("Applications")]
        for dir in appDirs {
            for app in sortedContents(of: dir)
            where app.pathExtension == "app" && app.lastPathComponent.lowercased().hasPrefix("crossover") {
                let root = app.appendingPathComponent("Contents/SharedSupport/CrossOver")
                let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
                guard let build = info?["CFBundleVersion"] as? String else { continue }
                addTarget(root: root, build: build, app: app)
            }
        }
        for runner in sortedContents(of: notproton.appendingPathComponent("runners"))
        where runner.lastPathComponent.hasPrefix("crossover-") {
            let build = String(runner.lastPathComponent.dropFirst("crossover-".count).split(separator: "-").first ?? "")
            addTarget(root: runner.appendingPathComponent("CrossOver"), build: build, app: nil)
        }
        // Copies of the same release use their app or runner folder to distinguish them.
        let counts = found.reduce(into: [String: Int]()) { $0[$1.name, default: 0] += 1 }
        for i in found.indices where counts[found[i].name, default: 0] > 1 {
            let file = found[i].app?.lastPathComponent ?? found[i].root.deletingLastPathComponent().lastPathComponent
            found[i].name += " (\(file))"
        }
        return found
    }

    private static let installerStates: [String: EngineState] = [
        "installed": .installed, "outdated": .outdated, "leaving": .leaving, "half": .half,
        "absent": .absent, "nomodules": .noModules
    ]

    static func status(_ target: EngineTarget, part: EnginePart? = nil, catalog: URL) async -> EngineState {
        let out = Collected()
        let code = await run(target, part: part, catalog: catalog, ["--status"]) { out.add($0) }
        guard code == 0 else { return .unknown }
        let trimmed = out.all.map { $0.trimmingCharacters(in: .whitespaces) }
        if trimmed.contains("leaving") { return .leaving }
        return trimmed.lazy.compactMap { installerStates[$0] }.first ?? .unknown
    }

    /// Runs engine-modules.sh on one CrossOver, under the lock the game
    /// installers take, so it never runs beside one of them.
    static func run(_ target: EngineTarget, part: EnginePart? = nil, catalog: URL, _ extra: [String],
                    onLine: @escaping @Sendable (String) -> Void) async -> Int32 {
        let lock: InstallLock
        do {
            lock = try await InstallLock.acquire()
        } catch {
            onLine("refused: \(error.localizedDescription)")
            return 1
        }
        defer { lock.release() }
        return await Updater.runVerifiedScript(
            named: Self.script,
            in: catalog,
            kind: .modules,
            assetFilter: { $0 == "engine-modules.json" || $0.hasPrefix("engine-\(target.build)-") },
            arguments: [target.root.path] + extra + (part.map { [$0.argument] } ?? []),
            environment: ["MGVF_ENGINE_BACKUP": backups.path],
            onLine: onLine
        )
    }

    static func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    /// Whether a Wine of this CrossOver runs: its processes name its folder.
    static func running(_ target: EngineTarget, processSnapshot: String? = nil) -> Bool {
        guard let snapshot = processSnapshot ?? ProcessRunner.runningCommands() else { return true }
        return snapshot.contains(target.root.path + "/")
    }

    /// The agent's part. With the Wine modules on automatic it keeps each improvement
    /// in the NotProton runners the user put it into -- after a CrossOver or NotProton
    /// update put CrossOver's own files back, or when newer modules came -- and puts
    /// it into a runner that appears for a new CrossOver build, once it is in a
    /// runner already and the user left "new CrossOver builds" on; always after that
    /// CrossOver's games close. Asked first, it says so instead, once. A CrossOver
    /// app is only ever reported: changing one needs App Management and signs the
    /// app again, which is the user's to do. Off, it does nothing.
    static func keep(_ settings: inout AutoSettings, state: inout AgentState, now: Date) async -> [AgentEvent] {
        guard settings.modulesUpdates else { return [] }
        let catalog = Catalog.active(.modules).dir
        let targets = Engine.targets()
        let builds = Dictionary(Engine.builds(in: catalog).map { ($0.build, $0) }, uniquingKeysWith: { first, _ in first })
        // The first look only learns what is there: those runners are not new.
        let firstLook = state.engineSeen == nil
        let seen = Set(state.engineSeen ?? [])
        var deferred = Set<String>()
        var events: [AgentEvent] = []
        var processSnapshot: String?
        func once(_ key: String, _ message: String, failed: Bool) {
            guard state.engineNoted[key] != message else { return }
            state.engineNoted[key] = message
            events.append(AgentEvent(date: now, game: "", message: message, failed: failed))
        }
        for part in EnginePart.allCases {
            let runnerKept = targets.contains { $0.app == nil && settings.kept(part, $0.key) }
            for target in targets {
                let path = target.key
                // The controls keep the key they always had, so what was noted before stays noted.
                let noted = part == .controls ? path : "\(path)#\(part.rawValue)"
                guard !settings.declined(part, path) else { continue }
                let kept = settings.kept(part, path)
                let fresh = !firstLook && !seen.contains(path) && target.app == nil && runnerKept && settings.modulesNewBuilds
                guard let build = builds[target.build] else {
                    if fresh { deferred.insert(path) }
                    continue
                }
                guard part.carried(by: build) else { continue }
                guard kept || fresh else { continue }
                let before = await status(target, part: part, catalog: catalog)
                let needs: String
                if before == .outdated || before == .leaving {
                    needs = before == .leaving ? "to retire replaced Wine modules to NotProton plugins" : "a newer \(part.title) improvement"
                } else if before == .absent || before == .half {
                    needs = kept ? "the \(part.title) improvement again: something replaced it, such as a CrossOver or NotProton update"
                        : "the \(part.title) improvement: it is a new CrossOver build"
                } else {
                    state.engineNoted[noted] = nil
                    continue
                }
                if target.app != nil || settings.modulesAskFirst {
                    once(noted, "\(target.name) needs \(needs). Install it from MacGameFix's Improvements tab.", failed: false)
                    continue
                }
                if processSnapshot == nil { processSnapshot = ProcessRunner.runningCommands() ?? "" }
                if running(target, processSnapshot: processSnapshot?.isEmpty == true ? nil : processSnapshot) {
                    if fresh { deferred.insert(path) }
                    continue
                }
                let out = Collected()
                let code = await run(target, part: part, catalog: catalog, []) { out.add($0) }
                if code == 0, await status(target, part: part, catalog: catalog) == .installed {
                    if !kept { settings.setKept(part, path, true) }
                    state.engineNoted[noted] = nil
                    let did = before == .outdated ? "updated in" : kept ? "put back in" : "installed in the new"
                    events.append(AgentEvent(date: now, game: "", message: "\(part.title) \(did) \(target.name).", failed: false))
                } else {
                    once(noted, "\(part.title) could not go into \(target.name): \(out.all.last ?? "see the log").",
                         failed: true)
                }
            }
        }
        state.engineSeen = firstLook
            ? targets.map(\.key)
            : targets.map(\.key).filter { seen.contains($0) || !deferred.contains($0) }
        return events
    }

    /// The D3DMetal builds a CrossOver carries, by the folder each sits in and the
    /// version its framework's Info.plist gives: lib64/apple_gptk and
    /// lib64/apple_gptk_4 in stable 26.3, lib/apple_gptk and lib/apple_gptk3 in
    /// Preview 27 (read 2026-10-23). Which one a game ran on is not read here.
    static func d3dmetal(in root: URL) -> [(folder: String, version: String)] {
        let fm = FileManager.default
        var found: [(folder: String, version: String)] = []
        for lib in ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).sorted() where lib.hasPrefix("lib") {
            for gptk in ((try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(lib).path)) ?? []).sorted()
            where gptk.hasPrefix("apple_gptk") {
                let plist = root.appendingPathComponent("\(lib)/\(gptk)/external/D3DMetal.framework/Resources/Info.plist")
                if let version = NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String {
                    found.append(("\(lib)/\(gptk)", version))
                }
            }
        }
        return found
    }
}
