// Core game discovery, prefix resolution, shortcut parsing, and local game launching.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// A Steam app, a non-store game added to Steam, or a CrossOver shortcut.
struct InstalledGame: Hashable, Identifiable, Sendable {
    let appid: String
    var name: String
    /// Steam's shortcut game ID is retained for profiles written by Wine.
    var nonSteam = false
    var executable: URL? = nil
    var launchScript: URL? = nil
    var bottle: URL? = nil
    var iconURL: URL? = nil
    var id: String { appid }
    var isSteam: Bool { !LocalGames.isLocalID(appid) }
}

/// A discovered game with an optional exact shortcut target and originating prefix.
struct ProbeGame: Identifiable, Hashable, Sendable {
    let appid: String
    let name: String
    let folder: URL
    /// The prefixes and bottles it can run in, in words.
    var places: [String] = []
    var executable: URL? = nil
    var iconURL: URL? = nil
    var prefixes: [Prefix] = []
    var profile: InstalledGame { InstalledGame(appid: appid, name: name, executable: executable, iconURL: iconURL) }
    var isSteam: Bool { !appid.isEmpty && !LocalGames.isLocalID(appid) }
    /// The same app can sit in two libraries, a Steam Play one and a bottle's.
    var id: String { appid + "|" + folder.path }
}

/// Added folders are shared with the background agent through the app's defaults.
/// Local profiles use a reserved 19-digit numeric namespace understood by the
/// existing Wine modules, without sending invented app IDs to Steam services.
enum LocalGames {
    static var folders: [URL] {
        let added = (UserDefaults.standard.stringArray(forKey: "extraFolders") ?? []).map { URL(fileURLWithPath: $0) }
        var seen = Set<String>()
        return (added + Libraries.bottleRoots()).filter {
            seen.insert($0.canonicalPath).inserted
        }
    }

    static func profileID(_ executable: URL) -> String {
        let hash = FNV1a.hash64(executable.canonicalPath)
        let id = "9" + String(format: "%018llu", hash % 1_000_000_000_000_000_000)
        // Steam shortcuts also use 64-bit IDs; reserve their low-word marker.
        return SteamShortcuts.isGameID(id) ? String(UInt64(id)! + 1) : id
    }

    static func isLocalID(_ id: String) -> Bool {
        id.count == 19 && id.hasPrefix("9") && !SteamShortcuts.isGameID(id)
    }
    static func identityLabel(_ id: String) -> String {
        isLocalID(id) ? "Local profile \(id)" : SteamGames.label(id)
    }

    /// Local games come exclusively from CrossOver's named launchers.
    static func catalog(shortcuts: [InstalledGame]? = nil) -> [InstalledGame] {
        let shortcuts = shortcuts ?? CrossOverShortcuts.installed()
        return Dictionary(shortcuts.map { ($0.appid, $0) }, uniquingKeysWith: { a, _ in a })
            .values.sorted { ($0.name, $0.appid) < ($1.name, $1.appid) }
    }
}

enum SteamGames {
    /// Steamworks' redistributables and such, which are not games.
    static let notGames: Set<String> = ["228980"]

    /// Both tabs and the agent use the same Steam/shortcut identity merge.
    static func installed(extra: [URL] = LocalGames.folders, context: Libraries.ScanContext? = nil) -> [InstalledGame] {
        let ctx = context ?? Libraries.ScanContext()
        let steam = ProbeGames.steam(extra: extra, context: ctx)
        let shortcuts = CrossOverShortcuts.installed(directory: ctx.programsFolder, bottles: ctx.bottles)
        return GameLibrary.profiles(GameLibrary.assemble(steam: steam, shortcuts: shortcuts, hits: [], context: ctx))
    }

    /// How a report or an issue names a game: its Steam app id, or what it is
    /// when it is a game outside Steam.
    static func label(_ appid: String) -> String {
        SteamShortcuts.isGameID(appid) ? "a non-Steam game added to Steam, game id \(appid)" : "Steam app \(appid)"
    }

    /// The top-level "key" "value" pairs of an appmanifest.
    static func manifest(_ text: String) -> [String: String] {
        KeyValueParser.dictionary(in: text, lowercaseKeys: true)
    }
}

/// The games outside Steam the user added to Steam ("Add a Non-Steam Game"), from
/// each account's config/shortcuts.vdf. Steam starts one with SteamGameId set to
/// the shortcut's game id, (app id << 32) | 0x02000000, and that is the id the
/// modules log and read pad.d/<id>.conf by (measured 2026-11-13: FC 27, app id
/// 4227251710, logged as game=18155907846443630592).
enum SteamShortcuts {
    static func all() -> [InstalledGame] {
        let userdata = Paths.home.appendingPathComponent("Library/Application Support/Steam/userdata")
        var found: [String: InstalledGame] = [:]
        for user in ((try? FileManager.default.contentsOfDirectory(atPath: userdata.path)) ?? []).sorted() {
            let file = userdata.appendingPathComponent(user).appendingPathComponent("config/shortcuts.vdf")
            guard let data = try? Data(contentsOf: file) else { continue }
            for game in games(in: data) where found[game.appid] == nil { found[game.appid] = game }
        }
        return Array(found.values)
    }

    static func gameID(_ appid: UInt32) -> String { String((UInt64(appid) << 32) | 0x0200_0000) }

    /// Whether an id is a shortcut's game id rather than a Steam app id.
    static func isGameID(_ id: String) -> Bool {
        guard let n = UInt64(id), n > UInt64(UInt32.max) else { return false }
        return n & 0xFFFF_FFFF == 0x0200_0000
    }

    /// Each shortcut of a binary shortcuts.vdf with an app id and a name.
    static func games(in data: Data) -> [InstalledGame] {
        let bytes = [UInt8](data)
        var i = 0
        func cstring() -> String? {
            guard let end = bytes[i...].firstIndex(of: 0) else { return nil }
            let s = String(decoding: bytes[i..<end], as: UTF8.self)
            i = end + 1
            return s
        }
        // A map's fields, by key in lower case; a nested map's own fields are
        // gathered in maps, by its key, for the shortcuts under "shortcuts".
        func map(depth: Int) -> (fields: [String: Any], maps: [[String: Any]])? {
            var fields: [String: Any] = [:], maps: [[String: Any]] = []
            while i < bytes.count {
                let type = bytes[i]; i += 1
                if type == 0x08 { return (fields, maps) }
                guard let key = cstring()?.lowercased() else { return nil }
                switch type {
                case 0x00:
                    guard depth < 8, let inner = map(depth: depth + 1) else { return nil }
                    maps.append(inner.fields)
                    if key == "shortcuts" { return (fields, inner.maps) }
                case 0x01:
                    guard let value = cstring() else { return nil }
                    fields[key] = value
                case 0x02:
                    guard i + 4 <= bytes.count else { return nil }
                    fields[key] = UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24
                    i += 4
                default:
                    return nil
                }
            }
            return (fields, maps)
        }
        guard let top = map(depth: 0) else { return [] }
        return top.maps.compactMap { entry in
            guard let appid = entry["appid"] as? UInt32, appid != 0,
                  let name = (entry["appname"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty
            else { return nil }
            return InstalledGame(appid: gameID(appid), name: name, nonSteam: true)
        }
    }
}

/// What Steam says about a game folder.
struct SteamApp {
    let appid: String
    let buildid: String
    /// 4 is "fully installed"; anything else is Steam still writing the game.
    let stateFlags: String

    var settled: Bool { stateFlags == "4" }

    /// The appmanifest whose installdir is this folder, beside its library.
    static func of(folder: URL) -> SteamApp? {
        let common = folder.deletingLastPathComponent(), steamapps = common.deletingLastPathComponent()
        guard common.lastPathComponent == "common", steamapps.lastPathComponent == "steamapps" else { return nil }
        let manifests = ((try? FileManager.default.contentsOfDirectory(at: steamapps, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("appmanifest_") && $0.pathExtension == "acf" }
        for m in manifests {
            guard let text = try? String(contentsOf: m, encoding: .utf8) else { continue }
            let fields = KeyValueParser.dictionary(in: text)
            guard fields["installdir"] == folder.lastPathComponent else { continue }
            return SteamApp(appid: fields["appid"] ?? "", buildid: fields["buildid"] ?? "",
                            stateFlags: fields["StateFlags"] ?? "")
        }
        return nil
    }
}

/// Runs the originating CrossOver shortcut wrapper, preserving its engine,
/// Windows .lnk arguments and working-directory behavior.
enum LocalGameLaunch {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func environment(game: InstalledGame, inherited: [String: String]) throws -> [String: String] {
        guard let bottle = game.bottle else { throw Failure(message: "This shortcut has no originating bottle. Use Look Again to refresh it.") }
        var env = inherited
        env["WINEPREFIX"] = bottle.path
        env["CX_BOTTLE"] = bottle.lastPathComponent
        env["CX_BOTTLE_PATH"] = bottle.deletingLastPathComponent().path
        return env
    }

    static func start(game: InstalledGame) throws {
        guard let script = game.launchScript, let bottle = game.bottle,
              FileManager.default.fileExists(atPath: script.path),
              FileManager.default.fileExists(atPath: bottle.appendingPathComponent("cxbottle.conf").path) else {
            throw Failure(message: "The originating CrossOver shortcut or bottle is missing. Use Look Again to refresh it.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path]
        process.environment = try environment(game: game, inherited: ProcessInfo.processInfo.environment)
        try process.run()
    }
}

/// Reads CrossOver's launcher metadata; never executes a shortcut or its script.
enum CrossOverShortcuts {
    static func words(_ text: String) -> [String]? {
        var words: [String] = [], word = ""
        var quote: Character?, escaped = false, started = false
        for char in text {
            if escaped { word.append(char); escaped = false; started = true; continue }
            if char == "\\", quote != "'" { escaped = true; continue }
            if let current = quote {
                if char == current { quote = nil } else { word.append(char) }
                started = true
            } else if char == "\"" || char == "'" { quote = char; started = true }
            else if char.isWhitespace {
                if started { words.append(word); word = ""; started = false }
            } else { word.append(char); started = true }
        }
        guard quote == nil, !escaped else { return nil }
        if started { words.append(word) }
        return words
    }

    /// MS-SHLLINK LinkInfo local path, with bounds checks and Unicode support.
    /// https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-shllink/6813269d-0cc8-4be2-933f-e96e8e3412dc
    static func linkTarget(_ data: Data) -> String? {
        let bytes = Array(data)
        func integer(_ offset: Int, _ count: Int = 4) -> Int? {
            guard offset >= 0, offset <= bytes.count - count else { return nil }
            return (0..<count).reduce(0) { $0 | Int(bytes[offset + $1]) << ($1 * 8) }
        }
        guard bytes.count >= 76, integer(0) == 76,
              Array(bytes[4..<20]) == [1,20,2,0,0,0,0,0,192,0,0,0,0,0,0,70],
              let flags = integer(20), flags & 2 != 0 else { return nil }
        var start = 76
        if flags & 1 != 0 {
            guard let size = integer(start, 2) else { return nil }
            start += 2 + size
        }
        guard let size = integer(start), size >= 28, start <= bytes.count - size,
              let header = integer(start + 4), header >= 28, header <= size,
              let infoFlags = integer(start + 8), infoFlags & 1 != 0 else { return nil }
        func string(_ field: Int, unicode: Bool) -> String? {
            guard let offset = integer(start + field), offset >= header, offset < size else { return nil }
            let begin = start + offset, limit = start + size, step = unicode ? 2 : 1
            var end = begin
            while end + step <= limit {
                if bytes[end] == 0 && (!unicode || bytes[end + 1] == 0) {
                    let data = Data(bytes[begin..<end])
                    return String(data: data, encoding: unicode ? .utf16LittleEndian : .windowsCP1252)
                }
                end += step
            }
            return nil
        }
        if header >= 36, let path = string(28, unicode: true), !path.isEmpty { return path }
        return string(16, unicode: false)
    }

    static func installed(directory: URL = Libraries.programsFolder(),
                          bottles: [URL] = Libraries.bottles()) -> [InstalledGame] {
        let fm = FileManager.default
        guard let walk = fm.enumerator(at: directory, includingPropertiesForKeys: nil,
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [String: InstalledGame] = [:]
        for case let app as URL in walk where app.pathExtension.lowercased() == "app" {
            guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  let command = info["CrossOverHelperCommand"] as? String,
                  let commandWords = words(command), let first = commandWords.first else { continue }
            var script = URL(fileURLWithPath: first)
            var bottle: URL?
            if let range = script.path.range(of: "/desktopdata/") {
                let candidate = URL(fileURLWithPath: String(script.path[..<range.lowerBound]), isDirectory: true)
                if fm.fileExists(atPath: candidate.appendingPathComponent("cxbottle.conf").path) { bottle = candidate }
                else if let name = info["CXHelperAppBottleName"] as? String {
                    let matches = bottles.filter { $0.lastPathComponent == name }
                    if matches.count == 1 {
                        bottle = matches[0]
                        script = matches[0].appendingPathComponent("desktopdata/" + String(script.path[range.upperBound...]))
                    }
                }
            }
            guard let bottle, let text = try? String(contentsOf: script, encoding: .utf8),
                  let exec = text.split(separator: "\n").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("exec ") }),
                  let args = words(String(exec)), let index = args.firstIndex(of: "--start"), index + 1 < args.count,
                  var target = Libraries.translate(args[index + 1], inBottle: bottle) else { continue }
            if target.pathExtension.lowercased() == "lnk" {
                guard let link = try? Data(contentsOf: target), let path = linkTarget(link),
                      let executable = Libraries.translate(path, inBottle: bottle) else { continue }
                target = executable
            }
            guard target.pathExtension.lowercased() == "exe", fm.fileExists(atPath: target.path) else { continue }
            target = target.canonicalURL
            let id = LocalGames.profileID(target)
            // Finder's filename takes precedence over stale CFBundleName metadata.
            let name = app.deletingPathExtension().lastPathComponent
            let iconURL: URL? = (info["CFBundleIconFile"] as? String).flatMap { name in
                let filename = (name as NSString).pathExtension.isEmpty ? name + ".icns" : name
                let icon = app.appendingPathComponent("Contents/Resources").appendingPathComponent(filename)
                return fm.fileExists(atPath: icon.path) ? icon : nil
            }
            if found[id] == nil {
                found[id] = InstalledGame(appid: id, name: name, executable: target, launchScript: script,
                                          bottle: bottle.resolvingSymlinksInPath(), iconURL: iconURL)
            }
        }
        return found.values.sorted { ($0.name, $0.appid) < ($1.name, $1.appid) }
    }
}

// MARK: - Finding libraries and prefixes

enum Libraries {
    static var home: URL { Paths.home }

    /// Cached filesystem discovery context built once per scan so prefix, manifest,
    /// bottle, and library queries do not repeat directory walks or VDF/ACF reads.
    final class ScanContext {
        let bottleRoots: [URL]
        let bottles: [URL]
        let bottleDriveCPaths: [(bottle: URL, canonicalBottle: URL, driveCPrefix: String)]
        let bottleDeclaredLibraries: [(bottle: URL, declaredPaths: Set<String>)]
        let bottleCommonLibraries: [URL]
        let nativeSteamLibraries: [URL]
        let nativeSteamLibraryPaths: Set<String>
        let programsFolder: URL
        let programsFolderExists: Bool
        private var manifestCache: [String: [String: String]] = [:]

        init() {
            let fm = FileManager.default
            let roots = Libraries.bottleRoots()
            self.bottleRoots = roots

            var foundBottles: [URL] = []
            var seenBottles = Set<String>()
            for root in roots {
                for b in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
                where fm.fileExists(atPath: b.appendingPathComponent("drive_c").path) {
                    if seenBottles.insert(b.standardizedFileURL.path).inserted { foundBottles.append(b) }
                }
            }
            self.bottles = foundBottles
            self.bottleDriveCPaths = foundBottles.map { bottle in
                let canonical = bottle.resolvingSymlinksInPath()
                let driveCPrefix = bottle.appendingPathComponent("drive_c").resolvingSymlinksInPath().path + "/"
                return (bottle, canonical, driveCPrefix)
            }

            var commonLibs: [URL] = []
            var seenCommon = Set<String>()
            var declaredByBottle: [(bottle: URL, declaredPaths: Set<String>)] = []
            for bottle in foundBottles {
                let vdf = bottle.appendingPathComponent("drive_c/Program Files (x86)/Steam/config/libraryfolders.vdf")
                guard let text = try? String(contentsOf: vdf, encoding: .utf8) else { continue }
                let hasDinput = fm.fileExists(atPath: bottle.appendingPathComponent("drive_c/windows/system32/dinput8.dll").path)
                var declared = Set<String>()
                for p in Libraries.paths(in: text) {
                    guard let mac = Libraries.translate(p, inBottle: bottle) else { continue }
                    let common = mac.appendingPathComponent("steamapps/common")
                    if seenCommon.insert(common.standardizedFileURL.path.lowercased()).inserted {
                        commonLibs.append(common)
                    }
                    if hasDinput {
                        declared.insert(mac.path.lowercased())
                    }
                }
                if hasDinput {
                    declaredByBottle.append((bottle, declared))
                }
            }
            self.bottleCommonLibraries = commonLibs
            self.bottleDeclaredLibraries = declaredByBottle

            let native = Libraries.nativeSteamLibraries()
            self.nativeSteamLibraries = native
            self.nativeSteamLibraryPaths = Set(native.map { $0.resolvingSymlinksInPath().path })

            let programs = Libraries.programsFolder()
            self.programsFolder = programs
            self.programsFolderExists = fm.fileExists(atPath: programs.path)
        }

        func appID(forFolderName folderName: String, inSteamApps steamapps: URL) -> String? {
            let key = steamapps.path
            if manifestCache[key] == nil {
                let fm = FileManager.default
                var map: [String: String] = [:]
                let manifests = ((try? fm.contentsOfDirectory(at: steamapps, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.lastPathComponent.hasPrefix("appmanifest_") && $0.pathExtension == "acf" }
                for m in manifests {
                    guard let text = try? String(contentsOf: m, encoding: .utf8),
                          let dir = KeyValueParser.firstValue(forKey: "installdir", in: text),
                          map[dir] == nil else { continue }
                    let appid = m.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "appmanifest_", with: "")
                    map[dir] = appid
                }
                manifestCache[key] = map
            }
            return manifestCache[key]?[folderName]
        }
    }

    /// Every steamapps/common worth scanning: the native Steam's libraries (a
    /// Steam Play tool installs Windows games there), the libraries of the Steam
    /// inside each CrossOver bottle, and the folders the user added.
    static func all(extra: [URL], context: ScanContext? = nil) -> [URL] {
        var found: [URL] = []
        var seen = Set<String>()
        func add(_ common: URL) {
            let key = common.standardizedFileURL.path.lowercased()
            guard seen.insert(key).inserted else { return }
            found.append(common)
        }
        let native = context?.nativeSteamLibraries ?? nativeSteamLibraries()
        for common in native { add(common) }
        for common in (context?.bottleCommonLibraries ?? bottleLibraries()) { add(common) }
        for u in extra { add(u) }
        return found
    }

    static func nativeSteamLibraries() -> [URL] {
        let steam = home.appendingPathComponent("Library/Application Support/Steam")
        var folders = [steam.appendingPathComponent("steamapps/common")]
        for relative in ["config/libraryfolders.vdf", "steamapps/libraryfolders.vdf"] {
            guard let text = try? String(contentsOf: steam.appendingPathComponent(relative), encoding: .utf8) else { continue }
            folders += paths(in: text).filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).appendingPathComponent("steamapps/common") }
        }
        return folders
    }

    /// The steamapps/common of the Steam inside each CrossOver bottle, wherever its
    /// libraries are.
    static func bottleLibraries() -> [URL] {
        var found: [URL] = []
        var seen = Set<String>()
        for bottle in bottles() {
            let vdf = bottle.appendingPathComponent(
                "drive_c/Program Files (x86)/Steam/config/libraryfolders.vdf")
            guard let text = try? String(contentsOf: vdf, encoding: .utf8) else { continue }
            for p in paths(in: text) {
                guard let mac = translate(p, inBottle: bottle) else { continue }
                let common = mac.appendingPathComponent("steamapps/common")
                if seen.insert(common.standardizedFileURL.path.lowercased()).inserted { found.append(common) }
            }
        }
        return found
    }

    /// CrossOver's preference, default root and roots configured by installed copies.
    static func bottleRoots() -> [URL] {
        // Disposable-home tests must never reconcile the user's real bottles.
        if ProcessInfo.processInfo.environment["MACGAMEFIX_HOME"] != nil {
            return bottleRoots(home: home, configuredPath: nil, configurationFiles: [])
        }
        let fm = FileManager.default
        let apps = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
            .flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension == "app" }
        return bottleRoots(home: home,
                           configuredPath: UserDefaults(suiteName: "com.codeweavers.CrossOver")?.string(forKey: "BottleDir"),
                           configurationFiles: apps.map { $0.appendingPathComponent("Contents/SharedSupport/CrossOver/etc/CrossOver.conf") })
    }

    static func bottleRoots(home: URL, configuredPath: String?, configurationFiles: [URL]) -> [URL] {
        var paths = [home.appendingPathComponent("Library/Application Support/CrossOver/Bottles").path]
        if let configuredPath { paths.append(configuredPath) }
        for conf in configurationFiles {
            guard let text = try? String(contentsOf: conf, encoding: .utf8) else { continue }
            paths += KeyValueParser.allValues(forKey: "CX_BOTTLE_PATH", in: text)
        }
        var seen = Set<String>()
        return paths.compactMap { path in
            let expanded = path == "~" ? home.path : path.hasPrefix("~/") ? home.path + path.dropFirst() : path
            guard expanded.hasPrefix("/") else { return nil }
            let url = URL(fileURLWithPath: expanded).canonicalURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  seen.insert(url.path).inserted else { return nil }
            return url
        }
    }

    /// CrossOver's System Integration preference; a configured but unavailable
    /// folder remains authoritative rather than silently scanning another folder.
    static func programsFolder(home: URL = Paths.home, configuredPath: String? = nil) -> URL {
        let value = configuredPath ?? (ProcessInfo.processInfo.environment["MACGAMEFIX_HOME"] == nil
            ? UserDefaults(suiteName: "com.codeweavers.CrossOver")?.string(forKey: "ProgramsFolderPath") : nil)
        guard let value, !value.isEmpty else { return home.appendingPathComponent("Applications/CrossOver") }
        let path = value.hasPrefix("~/") ? home.path + value.dropFirst() : value
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    /// Actual bottles beneath all configured roots.
    static func bottles() -> [URL] {
        let fm = FileManager.default
        let roots = bottleRoots()
        var out: [URL] = []
        var seen = Set<String>()
        for root in roots {
            for b in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            where fm.fileExists(atPath: b.appendingPathComponent("drive_c").path) {
                if seen.insert(b.standardizedFileURL.path).inserted { out.append(b) }
            }
        }
        return out
    }

    /// The "path" values of a libraryfolders.vdf, unescaped.
    static func paths(in vdf: String) -> [String] {
        KeyValueParser.allValues(forKey: "path", in: vdf)
            .map { $0.replacingOccurrences(of: "\\\\", with: "\\") }
    }

    /// A Windows path to a macOS one, through the bottle's own drive map.
    static func translate(_ windowsPath: String, inBottle bottle: URL) -> URL? {
        let chars = Array(windowsPath)
        guard chars.count >= 2, chars[1] == ":" else { return nil }
        let link = bottle.appendingPathComponent("dosdevices/\(String(chars[0]).lowercased()):")
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) else { return nil }
        let base = target.hasPrefix("/") ? URL(fileURLWithPath: target)
            : bottle.appendingPathComponent("dosdevices").appendingPathComponent(target)
        let rest = String(chars.dropFirst(2)).replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return (rest.isEmpty ? base : base.appendingPathComponent(rest)).standardizedFileURL
    }

    /// The places a game's registry keys could go.
    static func prefixes(for folder: URL, context: ScanContext? = nil) -> [Prefix] {
        let fm = FileManager.default
        let resolvedFolderPath = folder.resolvingSymlinksInPath().path
        var out: [Prefix] = []
        if let context {
            for entry in context.bottleDriveCPaths where resolvedFolderPath.hasPrefix(entry.driveCPrefix) {
                out.append(Prefix(kind: .bottle, path: entry.canonicalBottle))
            }
        } else {
            for bottle in bottles() where resolvedFolderPath.hasPrefix(bottle.appendingPathComponent("drive_c").resolvingSymlinksInPath().path + "/") {
                out.append(Prefix(kind: .bottle, path: bottle.resolvingSymlinksInPath()))
            }
        }
        let common = folder.deletingLastPathComponent()
        let steamapps = common.deletingLastPathComponent()
        if common.lastPathComponent == "common", steamapps.lastPathComponent == "steamapps" {
            let appid: String?
            if let context {
                appid = context.appID(forFolderName: folder.lastPathComponent, inSteamApps: steamapps)
            } else {
                let manifests = ((try? fm.contentsOfDirectory(at: steamapps, includingPropertiesForKeys: nil)) ?? [])
                    .filter { $0.lastPathComponent.hasPrefix("appmanifest_") && $0.pathExtension == "acf" }
                var foundID: String?
                for m in manifests {
                    guard let text = try? String(contentsOf: m, encoding: .utf8),
                          KeyValueParser.firstValue(forKey: "installdir", in: text) == folder.lastPathComponent else { continue }
                    foundID = m.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "appmanifest_", with: "")
                    break
                }
                appid = foundID
            }
            if let appid {
                let pfx = steamapps.appendingPathComponent("compatdata/\(appid)/pfx")
                if fm.fileExists(atPath: pfx.appendingPathComponent("user.reg").path) {
                    out.append(Prefix(kind: .steamPlay, path: pfx))
                }
            }
            let library = steamapps.deletingLastPathComponent().standardizedFileURL.path.lowercased()
            if let context {
                for entry in context.bottleDeclaredLibraries where entry.declaredPaths.contains(library) {
                    out.append(Prefix(kind: .bottle, path: entry.bottle))
                }
            } else {
                for bottle in bottles() {
                    let vdf = bottle.appendingPathComponent(
                        "drive_c/Program Files (x86)/Steam/config/libraryfolders.vdf")
                    guard let text = try? String(contentsOf: vdf, encoding: .utf8),
                          fm.fileExists(atPath: bottle.appendingPathComponent("drive_c/windows/system32/dinput8.dll").path)
                    else { continue }
                    let declared = paths(in: text).compactMap { translate($0, inBottle: bottle)?.path.lowercased() }
                    if declared.contains(library) { out.append(Prefix(kind: .bottle, path: bottle)) }
                }
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.path.resolvingSymlinksInPath().path).inserted }
    }
}

/// The key settings and state keep a game folder under. The same folder can
/// be written /var/... or /private/var/..., depending on which call returned
/// it; resolving it makes the two one.
func gameKey(_ folder: URL, _ name: String) -> String {
    folder.canonicalPath + "|" + name
}

// MARK: - Finding the games

extension Libraries {
    /// Every supported game in these libraries, with the prefixes a fix that
    /// writes registry keys could use and what the game runs on.
    static func find(_ games: [Game], extra: [URL], shortcuts: [InstalledGame]? = nil,
                     context: ScanContext? = nil) -> (libraries: [URL], hits: [Hit]) {
        let fm = FileManager.default
        let ctx = context ?? ScanContext()
        let libs = all(extra: extra, context: ctx)
        var hits: [Hit] = []
        var seen = Set<String>()
        for lib in libs {
            // A folder the user added may be a game folder itself.
            var candidates = [lib]
            candidates += ((try? fm.contentsOfDirectory(at: lib, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            for folder in candidates {
                let subdirs = ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
                for g in games where g.isRooted(at: folder, subdirectories: subdirs) {
                    let key = gameKey(folder, g.name)
                    guard seen.insert(key).inserted else { continue }
                    var h = Hit(game: g, folder: folder)
                    if g.needsPrefix {
                        h.prefixes = prefixes(for: folder, context: ctx)
                        h.chosen = Array(h.prefixes.prefix(1))
                    }
                    hits.append(h)
                }
            }
        }
        let shortcuts = shortcuts ?? CrossOverShortcuts.installed(directory: ctx.programsFolder, bottles: ctx.bottles)
        let index = Dictionary(grouping: games.flatMap { game in
            ([game.exe] + (game.alsoRuns ?? [])).map { ($0.lowercased(), game) }
        }, by: { $0.0 })
        for shortcut in shortcuts {
            guard let executable = shortcut.executable else { continue }
            let matches: [(Game, URL)] = (index[executable.lastPathComponent.lowercased()] ?? []).compactMap { _, game in
                guard !game.inApp, let root = game.root(for: executable) else { return nil }
                return (game, root)
            }
            // Executable aliases must identify one catalog entry, never an arbitrary winner.
            guard Set(matches.map { $0.0.name }).count == 1 else { continue }
            for (game, root) in matches {
                let known = shortcut.bottle.map { Prefix(kind: .bottle, path: $0) }
                if let i = hits.firstIndex(where: { $0.key == gameKey(root, game.name) }) {
                    if game.needsPrefix, let known {
                        if !hits[i].prefixes.contains(known) { hits[i].prefixes.append(known) }
                        if hits[i].chosen.isEmpty { hits[i].chosen = [known] }
                    }
                } else {
                    var hit = Hit(game: game, folder: root)
                    if game.needsPrefix {
                        hit.prefixes = prefixes(for: root, context: ctx)
                        if let known, !hit.prefixes.contains(known) { hit.prefixes.append(known) }
                        hit.chosen = known.map { [$0] } ?? Array(hit.prefixes.prefix(1))
                    }
                    hits.append(hit)
                }
            }
        }
        hits.sort { $0.game.name.lowercased() < $1.game.name.lowercased() }
        return (libs, hits)
    }

    /// Where the window keeps the folders the user added, in the app's defaults.
    static let extraKey = "extraFolders"

    /// Those folders, for the agent, which is this app too and reads the same defaults.
    /// None under MACGAMEFIX_HOME: the tests' home holds no folder of the user's.
    static var extraFolders: [URL] {
        guard ProcessInfo.processInfo.environment["MACGAMEFIX_HOME"] == nil else { return [] }
        return (UserDefaults.standard.stringArray(forKey: extraKey) ?? []).map { URL(fileURLWithPath: $0) }
    }
}

/// The installed library is independent of whether the patch catalog covers it.
struct LibraryEntry: Identifiable {
    var profile: InstalledGame
    let folder: URL
    let canonicalFolderPath: String
    var hitID: String?
    var steamBottles: [URL] = []
    var nativeSteam = false
    var prefixes: [Prefix] = []
    var id: String { profile.appid + "|" + canonicalFolderPath }

    init(profile: InstalledGame, folder: URL, hitID: String? = nil,
         steamBottles: [URL] = [], nativeSteam: Bool = false, prefixes: [Prefix] = []) {
        self.profile = profile
        self.folder = folder
        self.canonicalFolderPath = folder.resolvingSymlinksInPath().path
        self.hitID = hitID
        self.steamBottles = steamBottles
        self.nativeSteam = nativeSteam
        self.prefixes = prefixes
    }
}

enum ProbeGames {
    /// Report consumes the same installed library as Games and Game Feel.
    static func all(extra: [URL] = LocalGames.folders) -> [ProbeGame] {
        let snapshot = GameLibrary.scan(catalog: Catalog.games(in: Catalog.active().dir), extra: extra)
        return snapshot.probeGames
    }

    static func from(_ entries: [LibraryEntry], context: Libraries.ScanContext? = nil) -> [ProbeGame] {
        entries.map { entry in
            var prefixes = entry.prefixes.isEmpty ? Libraries.prefixes(for: entry.folder, context: context) : entry.prefixes
            if let bottle = entry.profile.bottle {
                let canonicalBottle = bottle.resolvingSymlinksInPath().path
                if !prefixes.contains(where: { $0.path.resolvingSymlinksInPath().path == canonicalBottle }) {
                    prefixes.append(Prefix(kind: .bottle, path: bottle))
                }
            }
            return ProbeGame(appid: entry.profile.appid, name: entry.profile.name, folder: entry.folder,
                             places: prefixes.map(\.label), executable: entry.profile.executable,
                             iconURL: entry.profile.iconURL,
                             prefixes: entry.profile.bottle.map { [Prefix(kind: .bottle, path: $0)] } ?? [])
        }
    }

    /// Every app in the Steam libraries whose folder is on disk, by name.
    static func steam(extra: [URL] = [], context: Libraries.ScanContext? = nil) -> [ProbeGame] {
        let fm = FileManager.default
        var found: [ProbeGame] = []
        var seen = Set<String>()
        for common in Libraries.all(extra: extra, context: context) {
            let steamapps = common.deletingLastPathComponent()
            for file in (try? fm.contentsOfDirectory(at: steamapps, includingPropertiesForKeys: nil)) ?? []
            where file.lastPathComponent.hasPrefix("appmanifest_") && file.pathExtension == "acf" {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let fields = SteamGames.manifest(text)
                guard let appid = fields["appid"], let name = fields["name"], let dir = fields["installdir"], !dir.isEmpty,
                      !SteamGames.notGames.contains(appid) else { continue }
                let folder = common.appendingPathComponent(dir)
                guard fm.fileExists(atPath: folder.path), seen.insert(appid + "|" + folder.path).inserted else { continue }
                let prefixes = Libraries.prefixes(for: folder, context: context)
                var places: [String] = []
                for label in prefixes.map(\.label) where !places.contains(label) { places.append(label) }
                found.append(ProbeGame(appid: appid, name: name, folder: folder, places: places, prefixes: prefixes))
            }
        }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

enum GameLibrary {
    struct Snapshot {
        var libraries: [URL]
        var hits: [Hit]
        var entries: [LibraryEntry]
        var shortcuts: [InstalledGame]
        var probeGames: [ProbeGame]
        var bottles: [URL]
        var bottleRoots: [URL]
        var programsFolder: URL
        var programsFolderExists: Bool
    }

    static func scan(catalog: [Game], extra: [URL]) -> Snapshot {
        let context = Libraries.ScanContext()
        let shortcuts = CrossOverShortcuts.installed(directory: context.programsFolder, bottles: context.bottles)
        let patches = Libraries.find(catalog, extra: extra, shortcuts: shortcuts, context: context)
        let steam = ProbeGames.steam(extra: extra, context: context)
        let entries = assemble(steam: steam, shortcuts: shortcuts, hits: patches.hits, context: context)
        let probeGames = ProbeGames.from(entries, context: context)
        return Snapshot(
            libraries: patches.libraries,
            hits: patches.hits,
            entries: entries,
            shortcuts: shortcuts,
            probeGames: probeGames,
            bottles: context.bottles,
            bottleRoots: context.bottleRoots,
            programsFolder: context.programsFolder,
            programsFolderExists: context.programsFolderExists
        )
    }

    private static func isAuxiliaryShortcutExecutable(_ exe: URL) -> Bool {
        let lower = exe.lastPathComponent.lowercased()
        let exact: Set<String> = [
            "uninstall.exe", "uninst.exe", "setup.exe", "dxsetup.exe", "dotnetfx.exe",
            "crashreporter.exe", "crashreportclient.exe", "unitycrashhandler64.exe",
            "unitycrashhandler32.exe", "werfault.exe"
        ]
        if exact.contains(lower) { return true }
        return lower.hasPrefix("unins") || lower.hasPrefix("vcredist")
            || lower.contains("prereqsetup") || lower.contains("crashhandler") || lower.contains("crashreport")
    }

    private static func shortcutMatchScore(_ shortcut: InstalledGame, exe: URL, steamName: String, hit: Hit?) -> Int {
        if isAuxiliaryShortcutExecutable(exe) { return -1000 }
        let exeName = exe.lastPathComponent.lowercased()
        let exeStem = exe.deletingPathExtension().lastPathComponent.lowercased()
        let shortLower = shortcut.name.lowercased()
        let steamLower = steamName.lowercased()
        var score = 0
        if let hit {
            if hit.game.exe.lowercased() == exeName { score += 100 }
            else if (hit.game.alsoRuns ?? []).contains(where: { $0.lowercased() == exeName }) { score += 80 }
        }
        func alphanumeric(_ s: String) -> String { String(s.unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }
        let normSteam = alphanumeric(steamLower)
        if !normSteam.isEmpty {
            if alphanumeric(shortLower) == normSteam || alphanumeric(exeStem) == normSteam { score += 50 }
            else if shortLower.contains(steamLower) || steamLower.contains(exeStem) { score += 25 }
        }
        let toolWords = ["config", "configuration", "settings", "setup", "uninstall", "benchmark", "modmanager", "crash", "diagnostic"]
        if toolWords.contains(where: { (shortLower.contains($0) || exeStem.contains($0)) && !steamLower.contains($0) }) {
            score -= 40
        }
        return score
    }

    static func assemble(steam: [ProbeGame], shortcuts: [InstalledGame], hits: [Hit],
                         context: Libraries.ScanContext? = nil) -> [LibraryEntry] {
        let nativeLibraries = context?.nativeSteamLibraryPaths
            ?? Set(Libraries.nativeSteamLibraries().map { $0.resolvingSymlinksInPath().path })
        let steamNames = steam.map(\.name)
        var bestScore = [Int: Int]()
        var hitByFolderPath: [String: Hit] = [:]
        for hit in hits {
            let path = hit.folder.resolvingSymlinksInPath().path
            if hitByFolderPath[path] == nil { hitByFolderPath[path] = hit }
        }
        var entries = steam.map { game -> LibraryEntry in
            let prefixes = game.prefixes.isEmpty ? Libraries.prefixes(for: game.folder, context: context) : game.prefixes
            return LibraryEntry(profile: InstalledGame(appid: game.appid, name: game.name), folder: game.folder,
                                steamBottles: prefixes.filter { $0.kind == .bottle }.map(\.path),
                                nativeSteam: nativeLibraries.contains(game.folder.deletingLastPathComponent().resolvingSymlinksInPath().path) || prefixes.isEmpty,
                                prefixes: prefixes)
        }
        for shortcut in shortcuts {
            guard let exe = shortcut.executable else { continue }
            let resolvedExe = exe.resolvingSymlinksInPath()
            if let i = entries[0..<steamNames.count].firstIndex(where: { resolvedExe.path.hasPrefix($0.canonicalFolderPath + "/") }) {
                let hit = hitByFolderPath[entries[i].canonicalFolderPath]
                let score = shortcutMatchScore(shortcut, exe: resolvedExe, steamName: steamNames[i], hit: hit)
                guard score >= 0, score > (bestScore[i] ?? Int.min) else { continue }
                bestScore[i] = score
                // Keep Steam's profile ID/presets while using the friendly launcher name and exact launch source.
                entries[i].profile.name = shortcut.name
                entries[i].profile.executable = exe
                entries[i].profile.launchScript = shortcut.launchScript
                entries[i].profile.bottle = shortcut.bottle
                entries[i].profile.iconURL = shortcut.iconURL
            } else {
                let patch = hits.first { hit in
                    hit.game.root(for: resolvedExe)?.path == hit.folder.resolvingSymlinksInPath().path
                }
                let folder = patch?.folder ?? exe.deletingLastPathComponent()
                let prefixes = Libraries.prefixes(for: folder, context: context)
                entries.append(LibraryEntry(profile: shortcut, folder: folder, hitID: patch?.id, prefixes: prefixes))
            }
        }
        for i in entries.indices where entries[i].hitID == nil {
            entries[i].hitID = hitByFolderPath[entries[i].canonicalFolderPath]?.id
        }
        // Retain supported installations found through explicit patch folders too.
        for hit in hits where !entries.contains(where: { $0.hitID == hit.id }) {
            let executable = hit.game.mainExecutable(in: hit.folder)
            let profile = InstalledGame(appid: LocalGames.profileID(executable ?? hit.folder), name: hit.game.name,
                                        executable: executable)
            entries.append(LibraryEntry(profile: profile, folder: hit.folder, hitID: hit.id,
                                        steamBottles: hit.prefixes.filter { $0.kind == .bottle }.map(\.path),
                                        prefixes: hit.prefixes))
        }
        var seen = Set<String>()
        return entries.filter { seen.insert($0.id).inserted }
            .sorted { ($0.profile.name, $0.id) < ($1.profile.name, $1.id) }
    }

    static func profiles(_ entries: [LibraryEntry]) -> [InstalledGame] {
        var seen = Set<String>()
        // Keep upstream's non-store Steam shortcuts, which have no appmanifest.
        return (entries.map(\.profile) + SteamShortcuts.all())
            .filter { seen.insert($0.appid).inserted }
            .sorted { ($0.name, $0.appid) < ($1.name, $1.appid) }
    }
}
