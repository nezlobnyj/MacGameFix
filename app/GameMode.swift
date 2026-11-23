// Game Mode for CrossOver's games.
//
// macOS turns Game Mode on for the app in front, in full screen, when its bundle
// says it is a game (LSApplicationCategoryType public.app-category.games). A game
// in CrossOver never is one: CrossOver's ntdll (CW HACK 22144, create_preloader_link
// in dlls/ntdll/unix/loader.c) starts each process again from a link named after
// its exe, in $TMPDIR/winetemp-<inode>-<size>-<mtime>-<nsec>/ of the loader, and
// that link is in no bundle. ntdll keeps a link that is already there. So for each
// game's exe this leaves one pointing at a copy of the loader inside a bundle that
// says it is a game; beside the copy, a symlink to CrossOver's ntdll.so, whose real
// path is where Wine finds the rest of itself. CrossOver itself is not changed.
//
// Measured on 2026-10-19 with NotProton's launcher bundle, which works the same
// way: Spider-Man 2 in full screen ran with Game Mode on, and Game Mode doubles
// what a DualSense's Bluetooth link carries (engine/README.md).
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum GameMode {
    /// Activity and enablement policy are independent; Automatic is not an
    /// activity state. Unknown/error must never be displayed as Off.
    struct PolicyStatus: Sendable {
        var activity = "Checking…"
        var policy = "Checking…"
        var detail: String?
        var checked: Date?
    }

    private static let policyTool: String? = {
        // Respect xcode-select before considering separately installed copies.
        if let path = policyOutput("/usr/bin/xcrun", arguments: ["--find", "gamepolicyctl"])?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) { return path }
        return ["/usr/local/bin/gamepolicyctl", "/opt/homebrew/bin/gamepolicyctl"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    /// Runs off the UI thread. A stalled XPC reply must not hang the window or
    /// accumulate polling processes. This code only ever invokes `status`.
    private static func policyOutput(_ executable: String, arguments: [String]) -> String? {
        let process = Process(), pipe = Pipe(), ended = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = "C"
        process.environment = environment
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in ended.signal() }
        do { try process.run() } catch { return nil }
        if ended.wait(timeout: .now() + 3) == .timedOut {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data.prefix(16384), as: UTF8.self)
    }

    static func readPolicyStatus() -> PolicyStatus {
        guard let tool = policyTool else {
            return PolicyStatus(activity: "Unavailable", policy: "Unknown",
                                detail: "gamepolicyctl was not found. Install Xcode or provide the command-line tool.")
        }
        guard let output = policyOutput(tool, arguments: ["game-mode", "status"]) else {
            return PolicyStatus(activity: "Unavailable", policy: "Unknown",
                                detail: "macOS did not return Game Mode status. No policy was changed.")
        }
        let plain = output.replacingOccurrences(of: "\u{1b}\\[[0-?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .lowercased()
        let activity: String
        if plain.contains("game mode is on.") { activity = "On" }
        else if plain.contains("game mode is off.") { activity = "Off" }
        else { activity = "Unknown" }
        let policy: String
        // "Policy ... disabled" means automatic evaluation is disabled for
        // BOTH overrides. Only the following forced-always line identifies which.
        if plain.contains("game mode is forced always on") { policy = "Forced On" }
        else if plain.contains("game mode is forced always off") { policy = "Forced Off" }
        else if plain.contains("policy is currently automatic") { policy = "Automatic" }
        else { policy = "Unknown" }
        return PolicyStatus(activity: activity, policy: policy,
                            detail: activity == "Unknown" || policy == "Unknown"
                                ? "The installed gamepolicyctl returned an unrecognized status. No policy was changed." : nil,
                            checked: Date())
    }

    struct ExcludedGame: Codable, Identifiable, Hashable, Sendable {
        let id: String
        let name: String
        let folder: String
        let executable: String?

        init(_ game: LibraryEntry) {
            id = game.id
            name = game.profile.name
            folder = game.folder.resolvingSymlinksInPath().standardizedFileURL.path
            executable = game.profile.executable?.resolvingSymlinksInPath().standardizedFileURL.path
        }
    }
    struct ExclusionFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    // Outside GameMode/: toggling integration off must not erase preferences.
    static var exclusionsFile: URL { Paths.support.appendingPathComponent("game-mode-exclusions.json") }

    static func exclusionData() throws -> Data {
        guard FileManager.default.fileExists(atPath: exclusionsFile.path) else { return Data() }
        let info = try FileManager.default.attributesOfItem(atPath: exclusionsFile.path)
        guard info[.type] as? FileAttributeType == .typeRegular,
              ((info[.size] as? NSNumber)?.intValue ?? 1048577) <= 1048576 else {
            throw ExclusionFailure(message: "The Game Mode exclusions file must be a regular file no larger than 1 MB.")
        }
        return try Data(contentsOf: exclusionsFile)
    }
    static func excludedGames(in data: Data) throws -> [ExcludedGame] {
        if data.isEmpty { return [] }
        let games = try JSONDecoder().decode([ExcludedGame].self, from: data)
        guard games.count <= 4096, Set(games.map(\.id)).count == games.count,
              games.allSatisfy({ $0.folder.hasPrefix("/") && ($0.executable?.hasPrefix("/") ?? true) }) else {
            throw ExclusionFailure(message: "Invalid Game Mode exclusions file. Existing links were left unchanged.")
        }
        return games
    }
    static func saveExclusions(_ games: [ExcludedGame], replacing original: Data) throws {
        let lock: InstallLock
        do {
            lock = try InstallLock.acquireSync()
        } catch {
            throw ExclusionFailure(message: "Could not lock Game Mode settings: \(error.localizedDescription)")
        }
        defer { lock.release() }
        guard try exclusionData() == original else {
            throw ExclusionFailure(message: "Exclusions changed outside this dialog. Reopen Exclude Games to load the latest choices.")
        }
        let data = try JSONEncoder().encode(games.sorted { $0.id < $1.id })
        _ = try excludedGames(in: data)
        guard data.count <= 1048576 else { throw ExclusionFailure(message: "Too many Game Mode exclusions.") }
        try FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        try data.write(to: exclusionsFile, options: .atomic)
    }

    /// The CrossOver releases enabled for the loader-link mechanism above:
    /// 26.1 and 26.3, Preview 20261006, 20261015 and 20261111 (build 41303).
    static let checked = ["26.1.0.", "26.3.0.", "27.0.0.41069", "27.0.0.41073", "27.0.0.41303"]

    /// One loader a CrossOver app starts games with: its Intel side, and on a
    /// CrossOver with FEX the arm64 one, kept in a wine.app (CW HACK 27336).
    struct Loader {
        let target: EngineTarget
        let arch: String
        let path: URL
        /// The folder of its ntdll.so.
        let unix: URL
    }

    static var root: URL { Paths.support.appendingPathComponent("GameMode") }

    static func loaders() -> [Loader] {
        let fm = FileManager.default
        var out: [Loader] = []
        for target in Engine.targets() where target.app != nil {
            guard checked.contains(where: { target.build == $0 || ($0.hasSuffix(".") && target.build.hasPrefix($0)) })
            else { continue }
            let wine = target.root.appendingPathComponent("lib/wine")
            for (arch, dir) in [("x86_64", "x86_64-unix"), ("arm64", "aarch64-unix")] {
                let unix = wine.appendingPathComponent(dir)
                guard fm.fileExists(atPath: unix.appendingPathComponent("ntdll.so").path) else { continue }
                // Where ntdll's init_paths looks: wine.app/Contents/MacOS/wine first, then wine.
                let inApp = unix.appendingPathComponent("wine.app/Contents/MacOS/wine")
                let flat = unix.appendingPathComponent("wine")
                let path = fm.isReadableFile(atPath: inApp.path) ? inApp : flat
                guard fm.isExecutableFile(atPath: path.path) else { continue }
                out.append(Loader(target: target, arch: arch, path: path, unix: unix))
            }
        }
        return out
    }

    /// One per CrossOver app and side: two apps of one build (CrossOver.app and a copy) each have theirs.
    static func bundle(for loader: Loader) -> URL {
        let app = loader.target.app?.deletingPathExtension().lastPathComponent ?? "CrossOver"
        return root.appendingPathComponent("\(app) \(loader.target.build) \(loader.arch)/CrossOver Game.app")
    }

    /// The user's temporary folder, as ntdll asks for it; MACGAMEFIX_TEMP_DIR for the tests.
    static var temporary: URL {
        if let dir = ProcessInfo.processInfo.environment["MACGAMEFIX_TEMP_DIR"] { return URL(fileURLWithPath: dir) }
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else {
            return URL(fileURLWithPath: NSTemporaryDirectory())
        }
        return URL(fileURLWithPath: String(cString: buffer))
    }

    /// ntdll's folder for a loader: "winetemp-%llu-%llu-%lu-%lu", its inode, size,
    /// and modification time in seconds and nanoseconds.
    static func winetemp(for loader: URL) -> URL? {
        var st = stat()
        guard stat(loader.path, &st) == 0 else { return nil }
        let name = "winetemp-\(st.st_ino)-\(st.st_size)-\(st.st_mtimespec.tv_sec)-\(st.st_mtimespec.tv_nsec)"
        return temporary.appendingPathComponent(name)
    }

    /// Puts the bundle in place, or brings its copy of the loader up to date: the
    /// copy, and whether anything had to change.
    static func makeBundle(for loader: Loader) -> (copy: URL, changed: Bool)? {
        let fm = FileManager.default
        let app = bundle(for: loader)
        let macos = app.appendingPathComponent("Contents/MacOS")
        let copy = macos.appendingPathComponent("wine")
        let launcher = macos.appendingPathComponent("launcher")
        let source = macos.appendingPathComponent(".source")
        let ntdll = macos.appendingPathComponent("ntdll.so")
        let plist = app.appendingPathComponent("Contents/Info.plist")
        let info: [String: Any] = [
            "CFBundleName": "CrossOver Game",
            "CFBundleIdentifier": "io.github.macgamefix.game-mode.\(loader.target.build).\(loader.arch)",
            // Not the copy of the loader: a main executable is checked against the bundle's
            // Info.plist, and CodeWeavers sign the loader with an Info.plist of its own, so
            // the copy read as modified. NotProton's launcher bundles keep it beside a script.
            "CFBundleExecutable": "launcher",
            "CFBundlePackageType": "APPL",
            "CFBundleInfoDictionaryVersion": "6.0",
            "LSApplicationCategoryType": "public.app-category.games",
            // Explicitly opt in: the games category alone does not guarantee
            // automatic Game Mode eligibility on current macOS releases.
            "LSSupportsGameMode": true,
            // As CrossOver's own loader declares: Wine shows a process in the Dock when it opens a window.
            "LSUIElement": true,
            "NSPrincipalClass": "WineApplication",
            "NSHighResolutionCapable": true,
            "NSMicrophoneUsageDescription": "This game would like to access your microphone.",
            "NSCameraUsageDescription": "This game would like to access your camera.",
        ]
        var changed = false
        do {
            try fm.createDirectory(at: macos, withIntermediateDirectories: true)
            // The copy is redone when CrossOver's loader changes, which its stamp says;
            // comparing contents would redo a copy that had to be signed again every time.
            let stamp = winetemp(for: loader.path)?.lastPathComponent ?? ""
            if (try? String(contentsOf: source, encoding: .utf8)) != stamp || !fm.fileExists(atPath: copy.path) {
                try? fm.removeItem(at: copy)
                try fm.copyItem(at: loader.path, to: copy)
                // The arm64 loader is signed as the executable of its own wine.app, whose
                // sealed resources a copy leaves behind: such a copy is signed again, ad hoc,
                // with its entitlements, as NotProton's runners have it.
                if !codesign(["-v", copy.path]) {
                    _ = codesign(["--force", "--sign", "-", "--preserve-metadata=entitlements,flags,runtime", copy.path])
                }
                try stamp.write(to: source, atomically: true, encoding: .utf8)
                changed = true
            }
            let target = loader.unix.appendingPathComponent("ntdll.so").path
            if (try? fm.destinationOfSymbolicLink(atPath: ntdll.path)) != target {
                try? fm.removeItem(at: ntdll)
                try fm.createSymbolicLink(atPath: ntdll.path, withDestinationPath: target)
                changed = true
            }
            let script = Data("#!/bin/sh\n# Only there to name the bundle's executable: games run from wine beside it.\nexit 0\n".utf8)
            if (try? Data(contentsOf: launcher)) != script {
                try script.write(to: launcher, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)
                changed = true
            }
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            if (try? Data(contentsOf: plist)) != data {
                try data.write(to: plist, options: .atomic)
                changed = true
            }
        } catch {
            return nil
        }
        return (copy, changed)
    }

    // Runtime coverage is deliberately separate from LocalGames.catalog and
    // GameLibrary: shipping children must not become extra UI/profile entries.
    private struct DirectoryStamp: Codable {
        let path: String
        let modified: TimeInterval
    }
    private struct RuntimeScan: Codable {
        let inputs: [String]
        let at: Date
        let directories: [DirectoryStamp]
        let names: [String]
    }
    private static var runtimeScanFile: URL { root.appendingPathComponent("runtime-executables.json") }

    /// Do not turn a shortcut directly in C:\\ or Program Files into a scan of
    /// the entire bottle. Such a shortcut still gets its explicit target link.
    private static func gameDirectory(_ directory: URL) -> Bool {
        let generic: Set<String> = ["drive_c", "windows", "system32", "syswow64", "program files",
                                    "program files (x86)", "programdata", "users", "steamapps", "common",
                                    "steam", "bottles", "games"]
        return directory.path != "/" && !generic.contains(directory.lastPathComponent.lowercased())
    }

    /// A shortcut may point straight into Project/Binaries/Win64. Include its
    /// install's neighbouring runtime folders, rather than scanning the bottle.
    private static func shortcutDirectory(_ executable: URL) -> URL {
        var directory = executable.deletingLastPathComponent()
        let runtimeFolders: Set<String> = ["binaries", "bin", "bin32", "bin64", "win32", "win64", "x86", "x64", "launcher"]
        while runtimeFolders.contains(directory.lastPathComponent.lowercased()) {
            let parent = directory.deletingLastPathComponent()
            guard gameDirectory(parent) else { break }
            directory = parent
        }
        return directory
    }

    /// CrossOver's Steam manifests supply install roots even without a desktop
    /// shortcut. Native-only Steam/NotProton libraries are not added here.
    private static func runtimeDirectories(shortcuts: [InstalledGame]) -> [URL] {
        var common = Libraries.bottleLibraries()
        for bottle in Libraries.bottles() {
            for programFiles in ["Program Files (x86)", "Program Files"] {
                common.append(bottle.appendingPathComponent("drive_c/\(programFiles)/Steam/steamapps/common"))
            }
        }
        var uniqueCommon = Set<String>()
        common = common.filter { uniqueCommon.insert($0.resolvingSymlinksInPath().standardizedFileURL.path).inserted }
        var directories = PadExes.games(in: common).map { $0.folder.resolvingSymlinksInPath().standardizedFileURL }
        for shortcut in shortcuts {
            guard let executable = shortcut.executable else { continue }
            let resolved = executable.resolvingSymlinksInPath().standardizedFileURL
            // A matching Steam install already covers bootstrap and children.
            if directories.contains(where: { resolved.path.hasPrefix($0.path + "/") }) { continue }
            let directory = shortcutDirectory(resolved)
            if gameDirectory(directory) { directories.append(directory) }
        }
        var roots: [URL] = []
        for directory in directories.sorted(by: { ($0.path.count, $0.path) < ($1.path.count, $1.path) }) {
            if roots.contains(where: { directory.path == $0.path || directory.path.hasPrefix($0.path + "/") }) { continue }
            roots.append(directory)
        }
        return roots
    }

    private static func directoryStamp(_ directory: URL) -> DirectoryStamp? {
        guard let values = try? directory.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey]),
              values.isDirectory == true, let modified = values.contentModificationDate else { return nil }
        return DirectoryStamp(path: directory.path, modified: modified.timeIntervalSince1970)
    }

    /// Header-only validation: no executable is launched, and no imports or
    /// entire multi-hundred-MB shipping image need to be read.
    private static func windowsExecutable(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        do {
            guard let dos = try file.read(upToCount: 64), dos.count == 64,
                  dos[0] == 0x4d, dos[1] == 0x5a else { return false }
            let offset = (0..<4).reduce(UInt64(0)) { $0 | UInt64(dos[60 + $1]) << ($1 * 8) }
            guard offset >= 64, offset <= 4 * 1024 * 1024 else { return false }
            try file.seek(toOffset: offset)
            return try file.read(upToCount: 4) == Data([0x50, 0x45, 0, 0])
        } catch { return false }
    }

    /// Include every valid runtime executable under known game installations,
    /// at arbitrary depth. No bottle-wide scan and no additions to the UI catalog.
    static func currentNames(_ loaders: [Loader], now: Date = Date(),
                             shortcuts: [InstalledGame]? = nil, exclusions: [ExcludedGame]? = nil) -> Set<String> {
        guard let optedOut = exclusions ?? (try? excludedGames(in: exclusionData())) else { return [] }
        let shortcuts = shortcuts ?? CrossOverShortcuts.installed()
        let excluded = wineOwn(loaders).union(["steam.exe", "steamwebhelper.exe", "uninstall.exe", "unins000.exe"])
        let blockedRoots = optedOut.map { game -> String in
            if let path = game.executable {
                let directory = shortcutDirectory(URL(fileURLWithPath: path))
                let installation = URL(fileURLWithPath: game.folder)
                // A Steam/patch install root can be wider than Project/Binaries;
                // exclude its bootstrap as well as the shipping executable.
                if gameDirectory(installation), path.hasPrefix(installation.path + "/"),
                   directory.path == installation.path || directory.path.hasPrefix(installation.path + "/") {
                    return installation.path
                }
                return gameDirectory(directory) ? directory.path : ""
            }
            return gameDirectory(URL(fileURLWithPath: game.folder)) ? game.folder : ""
        }.filter { !$0.isEmpty }
        let blockedTargets = Set(optedOut.compactMap(\.executable))
        var directories = runtimeDirectories(shortcuts: shortcuts)
        // Saved opt-outs must still veto shared aliases after their shortcut is
        // removed. These extra roots only contribute blocked names, never UI rows.
        for path in blockedRoots where !directories.contains(where: { path == $0.path || path.hasPrefix($0.path + "/") }) {
            directories.append(URL(fileURLWithPath: path))
        }
        let targets = shortcuts.compactMap(\.executable) + blockedTargets.map { URL(fileURLWithPath: $0) }
        let inputs = directories.map { "directory:" + $0.path }.sorted()
            + targets.map { "target:" + $0.path }.sorted() + excluded.sorted().map { "excluded:" + $0 }
            + optedOut.map { "opt-out:" + $0.id + "|" + $0.folder + "|" + ($0.executable ?? "") }.sorted()
        if let data = try? Data(contentsOf: runtimeScanFile),
           let scan = try? JSONDecoder().decode(RuntimeScan.self, from: data), scan.inputs == inputs,
           now >= scan.at, now.timeIntervalSince(scan.at) < 1800,
           scan.directories.allSatisfy({ stamp in
               directoryStamp(URL(fileURLWithPath: stamp.path))?.modified == stamp.modified
           }) {
            return Set(scan.names)
        }
        var names: [String: String] = [:]
        var blockedNames = Set<String>()
        func blocked(_ url: URL) -> Bool {
            let path = url.resolvingSymlinksInPath().standardizedFileURL.path
            return blockedTargets.contains(path) || blockedRoots.contains { path.hasPrefix($0 + "/") }
        }
        func include(_ url: URL) {
            let name = url.lastPathComponent, lower = name.lowercased()
            guard lower.hasSuffix(".exe"), !excluded.contains(lower) else { return }
            if blocked(url) { blockedNames.insert(lower) }
            else if names[lower] == nil { names[lower] = name }
        }
        // Explicit targets retain coverage even if directory traversal is denied.
        for executable in targets.sorted(by: { $0.path < $1.path }) { include(executable) }
        var stamps: [DirectoryStamp] = []
        var complete = true
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        for directory in directories {
            guard let stamp = directoryStamp(directory) else { complete = false; continue }
            stamps.append(stamp)
            guard let walk = fm.enumerator(at: directory, includingPropertiesForKeys: Array(keys),
                                           options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                           errorHandler: { _, _ in complete = false; return true }) else {
                complete = false; continue
            }
            for case let url as URL in walk {
                guard let values = try? url.resourceValues(forKeys: keys) else { complete = false; continue }
                if values.isSymbolicLink == true { walk.skipDescendants(); continue }
                if values.isDirectory == true {
                    if let stamp = directoryStamp(url) { stamps.append(stamp) } else { complete = false }
                } else if values.isRegularFile == true, url.pathExtension.lowercased() == "exe",
                          !excluded.contains(url.lastPathComponent.lowercased()), windowsExecutable(url) {
                    include(url)
                }
            }
        }
        // Loader aliases are per-name, not per-bottle. An exclusion vetoes a
        // shared basename too; otherwise the excluded game would stay eligible.
        let result = names.filter { !blockedNames.contains($0.key) }.map(\.value).sorted()
        if complete, let data = try? JSONEncoder().encode(RuntimeScan(inputs: inputs, at: now, directories: stamps, names: result)) {
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
            try? data.write(to: runtimeScanFile, options: .atomic)
        }
        return Set(result)
    }

    /// The exes Wine itself ships: services, explorer and the rest.
    static func wineOwn(_ loaders: [Loader]) -> Set<String> {
        var own = Set<String>()
        for loader in loaders {
            let windows = loader.unix.deletingLastPathComponent()
                .appendingPathComponent(loader.arch == "arm64" ? "aarch64-windows" : "x86_64-windows")
            for url in (try? FileManager.default.contentsOfDirectory(at: windows, includingPropertiesForKeys: nil)) ?? []
            where url.pathExtension.lowercased() == "exe" {
                own.insert(url.lastPathComponent.lowercased())
            }
        }
        return own
    }

    /// Puts every bundle and link in place; what it changed, for the log.
    @discardableResult
    static func keep(shortcuts: [InstalledGame]? = nil) -> [String] {
        guard let lock = try? InstallLock.acquireSync() else {
            return ["Game Mode: could not acquire installer lock; existing links left unchanged."]
        }
        defer { lock.release() }
        return keepUnlocked(shortcuts: shortcuts)
    }

    @discardableResult
    static func keepAsync(shortcuts: [InstalledGame]? = nil, ifEnabled: Bool = false) async -> [String] {
        guard let lock = try? await InstallLock.acquire() else {
            return ["Game Mode: could not acquire installer lock; existing links left unchanged."]
        }
        defer { lock.release() }
        if ifEnabled {
            do {
                guard try AutoSettings.read().gameMode else { return [] }
            } catch {
                return ["Game Mode: could not read settings: \(error.localizedDescription)"]
            }
        }
        return keepUnlocked(shortcuts: shortcuts)
    }

    private static func keepUnlocked(shortcuts: [InstalledGame]?) -> [String] {
        let optedOut: [ExcludedGame]
        do { optedOut = try excludedGames(in: exclusionData()) }
        catch { return ["Game Mode: could not read exclusions; existing links left unchanged. " + error.localizedDescription] }
        let fm = FileManager.default
        let loaders = loaders()
        guard !loaders.isEmpty else { return [] }
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        let names = currentNames(loaders, shortcuts: shortcuts, exclusions: optedOut)
        var changed: [String] = []
        for loader in loaders {
            guard let bundled = makeBundle(for: loader), let dir = winetemp(for: loader.path) else { continue }
            let copy = bundled.copy
            if bundled.changed { register(bundle(for: loader)) }
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Remove only our links whose game installation/target disappeared.
            let lowerNames = Set(names.map { $0.lowercased() })
            for link in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where !lowerNames.contains(link.lastPathComponent.lowercased()) {
                if let destination = try? fm.destinationOfSymbolicLink(atPath: link.path),
                   destination.hasPrefix(root.path + "/") { try? fm.removeItem(at: link) }
            }
            var linked = 0
            for name in names {
                // The loader again under the exe's name, as ntdll's own link has it, so the
                // Dock names the game: a hard link to the copy, which takes no room.
                let named = copy.deletingLastPathComponent().appendingPathComponent(name)
                if !sameFile(named, copy) {
                    try? fm.removeItem(at: named)
                    guard (try? fm.linkItem(at: copy, to: named)) != nil else { continue }
                }
                let link = dir.appendingPathComponent(name)
                if let to = try? fm.destinationOfSymbolicLink(atPath: link.path) {
                    // Ours already, or somebody else's link, which is left alone.
                    if to == named.path || !to.hasPrefix(root.path) { continue }
                }
                try? fm.removeItem(at: link)   // ntdll's own link, in no bundle
                if (try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: named.path)) != nil { linked += 1 }
            }
            if linked > 0 { changed.append("Game Mode: \(linked) exe(s) linked for \(loader.target.name) (\(loader.arch)).") }
        }
        return changed
    }

    /// What the settings say beside the switch: the CrossOvers it covers.
    static func coverage() -> String {
        var sides: [String: [String]] = [:]
        var order: [String] = []
        for loader in loaders() {
            if sides[loader.target.name] == nil { order.append(loader.target.name) }
            sides[loader.target.name, default: []].append(loader.arch == "arm64" ? "FEX" : "Intel")
        }
        guard !order.isEmpty else {
            return "No CrossOver of a release this was checked with: 26.1, 26.3, Preview 20261006, 20261015 or 20261111 (27.0.0.41303)."
        }
        return "For " + order.map { "\($0) (\(sides[$0]!.joined(separator: " and ")))" }.joined(separator: ", ") + "."
    }

    /// Takes every link of ours out of ntdll's folders, and the bundles with them.
    static func remove() {
        guard let lock = try? InstallLock.acquireSync() else { return }
        defer { lock.release() }
        removeUnlocked()
    }

    static func removeAsync() async {
        guard let lock = try? await InstallLock.acquire() else { return }
        defer { lock.release() }
        removeUnlocked()
    }

    private static func removeUnlocked() {
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil)) ?? []
        where dir.lastPathComponent.hasPrefix("winetemp-") {
            for link in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                if let to = try? fm.destinationOfSymbolicLink(atPath: link.path), to.hasPrefix(root.path) {
                    try? fm.removeItem(at: link)
                }
            }
        }
        try? fm.removeItem(at: root)
    }

    private static func sameFile(_ a: URL, _ b: URL) -> Bool {
        var sa = stat(), sb = stat()
        return lstat(a.path, &sa) == 0 && lstat(b.path, &sb) == 0 && sa.st_ino == sb.st_ino && sa.st_dev == sb.st_dev
    }

    private static func codesign(_ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Tells Launch Services about a bundle, as NotProton does for its launchers.
    private static func register(_ app: URL) {
        let tool = "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/"
            + "LaunchServices.framework/Support/lsregister"
        guard FileManager.default.isExecutableFile(atPath: tool) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = ["-f", app.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }
}
