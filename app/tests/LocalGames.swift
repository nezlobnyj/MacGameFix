import AppKit
import CryptoKit
import Foundation

@main struct LocalGamesTests {
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--hold-settings-lock" {
            try FileLock.withExclusiveLock(for: Paths.settings) {
                FileHandle.standardOutput.write(Data("ready".utf8))
                _ = FileHandle.standardInput.readData(ofLength: 1)
                var other = AutoSettings()
                other.suppressAWDL = true
                try FileLock.atomicWrite(JSONEncoder().encode(other), to: Paths.settings)
            }
            return
        }
        let fm = FileManager.default
        let root = Paths.home.appendingPathComponent("fixtures")
        let first = root.appendingPathComponent("First/Game.exe")
        let second = root.appendingPathComponent("Second/Game.exe")
        let unique = root.appendingPathComponent("First/Unique.EXE")
        for exe in [first, second, unique] {
            try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: exe)
        }
        let fixtures = [first, second, unique].map { InstalledGame(appid: LocalGames.profileID($0), name: $0.deletingPathExtension().lastPathComponent, executable: $0) }
        let discovered = LocalGames.catalog(shortcuts: fixtures + [fixtures[0]])
        precondition(discovered.count == 3, "duplicate shortcut targets must deduplicate")
        precondition(Set(discovered.map(\.appid)).count == 3, "same-named executables need distinct profiles")
        precondition(discovered.allSatisfy { !$0.isSteam && LocalGames.isLocalID($0.appid) })
        let alias = root.appendingPathComponent("Alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: first.deletingLastPathComponent())
        precondition(LocalGames.profileID(alias.appendingPathComponent("Game.exe")) == LocalGames.profileID(first))
        let ids = discovered.map { (appid: $0.appid, folder: $0.executable!) }
        let map = PadExes.map(ids)
        precondition(map["game.exe"] == nil, "ambiguous executable names must not select another game's profile")
        precondition(map["unique.exe"] == LocalGames.profileID(unique))
        precondition(GameMode.currentNames([], shortcuts: fixtures).contains("Unique.EXE"))
        precondition(GameMode.currentNames([], shortcuts: []).isEmpty)
        precondition(GameMode.checked.contains("27.0.0.41303"))
        let configured = root.appendingPathComponent("Custom Bottles")
        let other = Paths.home.appendingPathComponent("Other Bottles")
        let standard = Paths.home.appendingPathComponent("Library/Application Support/CrossOver/Bottles")
        for folder in [configured, other, standard] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let conf = root.appendingPathComponent("CrossOver.conf")
        try "  \"CX_BOTTLE_PATH\" = \"~/Other Bottles\"\n".write(to: conf, atomically: true, encoding: .utf8)
        let roots = Libraries.bottleRoots(home: Paths.home, configuredPath: configured.path,
                                         configurationFiles: [conf, conf])
        precondition(Set(roots.map(\.path)) == Set([configured, other, standard].map { $0.resolvingSymlinksInPath().standardizedFileURL.path }), "preference, default and engine roots must merge and deduplicate")

        let game = discovered.first { $0.executable == unique }!
        var store = PadStore()
        let learned = await store.learnStore([game])
        precondition(!learned, "local profiles must not be sent to the Steam store")
        var entry = PadGame(name: game.name)
        entry.options = PadOptions(xinput: "pad", triggerR2: "weapon@6")
        store.games[game.appid] = entry
        store.writeConfig(presets: [:])
        let config = try String(contentsOf: PadStore.perGame.appendingPathComponent("\(game.appid).conf"), encoding: .utf8)
        precondition(config.contains("xinput=pad") && config.contains("weapon@6"))
        let bottle = root.appendingPathComponent("Bottles/With spaces")
        try fm.createDirectory(at: bottle.appendingPathComponent("drive_c"), withIntermediateDirectories: true)
        try Data().write(to: bottle.appendingPathComponent("cxbottle.conf"))
        let ordinary = bottle.appendingPathComponent("drive_c/My Game/Binaries/Game.exe")
        try fm.createDirectory(at: ordinary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: ordinary)
        let normalGame = InstalledGame(appid: LocalGames.profileID(ordinary), name: "My Game", executable: ordinary)
        var normalStore = PadStore()
        var normalEntry = PadGame(name: normalGame.name)
        normalEntry.options = PadOptions(xinput: "pad", triggerR2: "weapon@6")
        normalStore.games[normalGame.appid] = normalEntry
        normalStore.writeConfig(presets: [:])
        let seed = "[Bottle]\n\"Name\" = \"With spaces\"\n\n[EnvironmentVariables]\n\"UNRELATED\" = \"preserve me\"\n"
        let configFile = bottle.appendingPathComponent("cxbottle.conf")
        try seed.write(to: configFile, atomically: true, encoding: .utf8)
        let notes = LocalBottleProfiles.sync(store: normalStore, games: [normalGame], bottles: [bottle])
        precondition(notes[normalGame.appid]?.contains("enabled for normal") == true)
        let enabled = try String(contentsOf: configFile, encoding: .utf8)
        precondition(enabled.contains("\"STEAM_COMPAT_APP_ID\" = \"\(normalGame.appid)\""))
        precondition(enabled.contains("\"UNRELATED\" = \"preserve me\""))
        let repeated = try LocalBottleProfiles.configuration(enabled, profile: normalGame.appid)
        precondition(repeated == enabled)
        let crlf = seed.replacingOccurrences(of: "\n", with: "\r\n")
        let crlfEnabled = try LocalBottleProfiles.configuration(crlf, profile: normalGame.appid)
        let crlfRestored = try LocalBottleProfiles.configuration(crlfEnabled, profile: nil)
        precondition(crlfRestored == crlf)
        let restored = try LocalBottleProfiles.configuration(enabled, profile: nil)
        precondition(restored == seed)
        // Use the installed CrossOver parser/environment routine when available.
        let perlLibrary = "/Applications/CrossOver Preview.app/Contents/SharedSupport/CrossOver/lib/perl"
        if fm.fileExists(atPath: perlLibrary + "/CXBottle.pm") {
            let parser = Process(), result = Pipe()
            parser.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
            parser.arguments = ["-I" + perlLibrary, "-MCXConfig", "-MCXBottle", "-e",
                "my $c=CXConfig->new($ARGV[0]); CXBottle::set_environment($c, 'Test'); print $ENV{STEAM_COMPAT_APP_ID};", configFile.path]
            parser.standardOutput = result
            try parser.run()
            let actual = result.fileHandleForReading.readDataToEndOfFile()
            parser.waitUntilExit()
            precondition(parser.terminationStatus == 0)
            precondition(String(decoding: actual, as: UTF8.self) == normalGame.appid,
                         "CrossOver itself must read the saved identity without the MacGameFix launcher")
            print("Installed CrossOver parser selected the local profile from cxbottle.conf.")
        }
        // Realistic CrossOver .app -> cxmenu shell wrapper -> Windows .lnk.
        let applications = root.appendingPathComponent("Applications/CrossOver")
        let shortcut = applications.appendingPathComponent("Friendly Game.app")
        try fm.createDirectory(at: shortcut.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let desktop = bottle.appendingPathComponent("desktopdata/cxmenu/Main.lnk")
        try fm.createDirectory(at: desktop.deletingLastPathComponent(), withIntermediateDirectories: true)
        let drives = bottle.appendingPathComponent("dosdevices")
        try fm.createDirectory(at: drives, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: drives.appendingPathComponent("c:"), withDestinationURL: bottle.appendingPathComponent("drive_c"))
        let linkFile = bottle.appendingPathComponent("drive_c/Main.lnk")
        func shellLink(path: String) -> Data {
            var bytes = [UInt8](repeating: 0, count: 76 + 28)
            func put(_ value: Int, at offset: Int) {
                for i in 0..<4 { bytes[offset + i] = UInt8((value >> (i * 8)) & 255) }
            }
            put(76, at: 0)
            bytes.replaceSubrange(4..<20, with: [1,20,2,0,0,0,0,0,192,0,0,0,0,0,0,70])
            put(2, at: 20)
            let target = Array(path.utf8) + [0]
            put(28 + target.count + 1, at: 76)
            put(28, at: 80)
            put(1, at: 84)
            put(28, at: 92)
            put(28 + target.count, at: 100)
            bytes += target + [0]
            return Data(bytes)
        }
        let linkData = shellLink(path: "C:\\My Game\\Binaries\\Game.exe")
        try linkData.write(to: linkFile)
        precondition(CrossOverShortcuts.linkTarget(linkData) == "C:\\My Game\\Binaries\\Game.exe")
        precondition(CrossOverShortcuts.linkTarget(Data(linkData.prefix(80))) == nil)
        try "#!/bin/sh\nexec \"/CrossOver/bin/wine\" --bottle \"With spaces\" --start \"C:/Main.lnk\" \"$@\"\n".write(to: desktop, atomically: true, encoding: .utf8)
        let plist: [String: Any] = ["CFBundleName": "Obnoxious Internal Name",
                                   "CrossOverHelperCommand": "\"\(desktop.path)\"",
                                   "CXHelperAppBottleName": bottle.lastPathComponent]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: shortcut.appendingPathComponent("Contents/Info.plist"))
        let named = CrossOverShortcuts.installed(directory: applications, bottles: [bottle])
        precondition(named[0].launchScript == desktop && named[0].bottle?.path == bottle.resolvingSymlinksInPath().path)
        let env = try LocalGameLaunch.environment(game: named[0], inherited: ["KEEP": "unchanged"])
        precondition(env["WINEPREFIX"] == bottle.resolvingSymlinksInPath().path)
        precondition(env["CX_BOTTLE"] == "With spaces" && env["KEEP"] == "unchanged")
        // Execute a fake shortcut wrapper and verify the origin reaches the child.
        let fixtureScript = root.appendingPathComponent("Launch fixture.sh")
        try "#!/bin/sh\n/usr/bin/env > \"$WINEPREFIX/launched-environment\"\n".write(to: fixtureScript, atomically: true, encoding: .utf8)
        var launchFixture = named[0]
        launchFixture.launchScript = fixtureScript
        try LocalGameLaunch.start(game: launchFixture)
        let launchedFile = bottle.appendingPathComponent("launched-environment")
        for _ in 0..<200 {
            if fm.fileExists(atPath: launchedFile.path) { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let launched = try String(contentsOf: launchedFile, encoding: .utf8)
        precondition(launched.contains("CX_BOTTLE=With spaces\n"))
        precondition(launched.contains("WINEPREFIX=\(bottle.resolvingSymlinksInPath().path)\n"))

        precondition(named.count == 1 && named[0].appid == normalGame.appid && named[0].name == "Friendly Game")
        let renamed = applications.appendingPathComponent("Renamed Game.app")
        try fm.moveItem(at: shortcut, to: renamed)
        let updatedNames = CrossOverShortcuts.installed(directory: applications, bottles: [bottle])
        precondition(updatedNames[0].appid == normalGame.appid && updatedNames[0].name == "Renamed Game")
        let curated = LocalGames.catalog(shortcuts: updatedNames)
        precondition(curated.count == 1 && curated[0].name == "Renamed Game", "shortcut bottles must hide helper executables")
        precondition(LocalGames.catalog(shortcuts: []).isEmpty, "unlinked executables must not appear as local games")
        var relocatedPlist = plist
        relocatedPlist["CrossOverHelperCommand"] = "\"/old/user/Bottles/With spaces/desktopdata/cxmenu/Main.lnk\""
        try PropertyListSerialization.data(fromPropertyList: relocatedPlist, format: .xml, options: 0)
            .write(to: renamed.appendingPathComponent("Contents/Info.plist"))
        let relocated = CrossOverShortcuts.installed(directory: applications, bottles: [bottle])
        precondition(relocated.count == 1 && relocated[0].appid == normalGame.appid)
        // Read real launchers for format coverage; this never edits them or their bottles.
        let realHome = FileManager.default.homeDirectoryForCurrentUser
        let real = CrossOverShortcuts.installed(directory: realHome.appendingPathComponent("Applications/CrossOver"))
        print("Resolved \(real.count) existing CrossOver application shortcuts (read-only).")
        // Refuse unrelated identities, and never silently choose between profiles.
        do {
            _ = try LocalBottleProfiles.configuration(seed + "\"SteamAppId\" = \"42\"\n", profile: normalGame.appid)
            preconditionFailure("existing identities must be preserved")
        } catch is LocalGameLaunch.Failure {}
        let another = bottle.appendingPathComponent("drive_c/Another.exe")
        try Data().write(to: another)
        let otherGame = InstalledGame(appid: LocalGames.profileID(another), name: "Another", executable: another)
        normalStore.games[otherGame.appid] = normalEntry
        let conflicts = LocalBottleProfiles.sync(store: normalStore, games: [normalGame, otherGame], bottles: [bottle])
        precondition(conflicts[normalGame.appid]?.contains("Multiple configured") == true)
        precondition((try? String(contentsOf: configFile, encoding: .utf8)) == seed)
        normalStore.games.removeAll()
        _ = LocalBottleProfiles.sync(store: normalStore, games: [normalGame], bottles: [bottle])
        precondition((try? String(contentsOf: configFile, encoding: .utf8)) == seed)
        // Preference-selected Programs roots remain authoritative, including unavailable roots.
        precondition(Libraries.programsFolder(home: Paths.home, configuredPath: applications.path).path == applications.path)
        precondition(Libraries.programsFolder(home: Paths.home, configuredPath: "~/Custom Programs").path == Paths.home.appendingPathComponent("Custom Programs").path)
        let unavailablePrograms = root.appendingPathComponent("Unavailable Programs")
        precondition(Libraries.programsFolder(home: Paths.home, configuredPath: unavailablePrograms.path).path == unavailablePrograms.path)
        let preferenceLaunchers = CrossOverShortcuts.installed(directory: Libraries.programsFolder(home: Paths.home, configuredPath: applications.path), bottles: [bottle])
        precondition(preferenceLaunchers.count == 1 && preferenceLaunchers[0].name == "Renamed Game")
        func patchDefinition(_ name: String, executable: String, carrier: String, prefix: Bool) throws -> Game {
            let definition: [String: Any] = ["name": name, "exe": executable, "alsoRuns": ["Alternate.exe"],
                "carrierDir": carrier, "script": "install-fixture.sh", "needsPrefix": prefix, "scope": "folder",
                "symptom": "Fixture symptom", "backend": "d3dmetal", "gptk": "", "gptkAlso": "",
                "codecShippedBy": "", "engineFreeOn": "", "notNeededFrom": "", "why": "Fixture purpose"]
            return try JSONDecoder().decode(Game.self, from: JSONSerialization.data(withJSONObject: definition))
        }
        let patchRoot = bottle.appendingPathComponent("drive_c/Supported Game")
        let shipping = patchRoot.appendingPathComponent("Project/Binaries/Win64/Shipping.exe")
        let alternative = shipping.deletingLastPathComponent().appendingPathComponent("Alternate.exe")
        try fm.createDirectory(at: shipping.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: shipping)
        try Data().write(to: alternative)
        let definition = try patchDefinition("Supported Game", executable: "Shipping.exe", carrier: "Project/Binaries/Win64", prefix: true)
        precondition(definition.root(for: shipping)?.path == patchRoot.resolvingSymlinksInPath().path)
        precondition(definition.root(for: alternative)?.path == patchRoot.resolvingSymlinksInPath().path)
        precondition(definition.root(for: unique) == nil, "unrelated executable names must not match a patch")
        let patchShortcut = InstalledGame(appid: LocalGames.profileID(shipping), name: "Friendly Supported Game", executable: shipping,
                                         launchScript: desktop, bottle: bottle)
        let patchDiscovery = Libraries.find([definition], extra: [], shortcuts: [patchShortcut])
        precondition(patchDiscovery.hits.count == 1, "a deep shortcut target must find its patch without a Steam manifest")
        precondition(patchDiscovery.hits[0].chosen.map(\.path.path) == [bottle.path], "prefix patches must select the originating bottle")
        let ambiguousDefinition = try patchDefinition("Ambiguous Game", executable: "Shipping.exe", carrier: "Project/Binaries/Win64", prefix: false)
        let ambiguousMatches = Libraries.find([definition, ambiguousDefinition], extra: [], shortcuts: [patchShortcut])
        precondition(ambiguousMatches.hits.isEmpty, "ambiguous catalog names must not choose an arbitrary installer")
        let steamGame = ProbeGame(appid: "4242", name: "Steam Name", folder: patchRoot)
        let merged = GameLibrary.assemble(steam: [steamGame], shortcuts: [patchShortcut], hits: patchDiscovery.hits)
        precondition(merged.count == 1 && merged[0].profile.appid == "4242" && merged[0].profile.isSteam)
        precondition(merged[0].profile.name == "Friendly Supported Game" && merged[0].profile.launchScript == desktop)
        precondition(merged[0].hitID == patchDiscovery.hits[0].id, "the shared entry must retain real installer status/actions")
        let unsupported = GameLibrary.assemble(steam: [], shortcuts: [named[0]], hits: [])
        precondition(unsupported.count == 1 && unsupported[0].hitID == nil, "games without patches remain in the library")
        let steamOnly = GameLibrary.assemble(steam: [steamGame], shortcuts: [], hits: [])
        precondition(steamOnly.count == 1 && steamOnly[0].profile.isSteam)
        let twoCopies = GameLibrary.assemble(steam: [steamGame, ProbeGame(appid: "4242", name: "Second Copy", folder: root.appendingPathComponent("Second Installation"))], shortcuts: [patchShortcut], hits: patchDiscovery.hits)
        precondition(twoCopies.count == 2 && GameLibrary.profiles(twoCopies).count == 1, "Steam installations remain separate while controller presets retain their Steam ID")
        let reportGames = ProbeGames.from(unsupported + merged)
        precondition(reportGames.count == 2, "Report must include local and Steam games from the shared library")
        let localReport = reportGames.first { !$0.isSteam }!
        let steamReport = reportGames.first { $0.isSteam }!
        precondition(localReport.appid == named[0].appid && localReport.executable == named[0].executable)
        precondition(steamReport.appid == "4242", "Steam report identities must survive shortcut deduplication")
        precondition(localReport.prefixes.first?.path.path == named[0].bottle?.path)
        let largeHelper = localReport.folder.appendingPathComponent("LargerHelper.exe")
        try Data(repeating: 0, count: 4096).write(to: largeHelper)
        let localFindings = Probe.look(localReport)
        precondition(localFindings.exe == localReport.executable?.lastPathComponent,
                     "Report must inspect the shortcut target instead of guessing the largest executable")
        let reportText = Probe.report(localReport, symptom: nil, findings: localFindings, fix: nil, engines: [], padLines: [])
        precondition(reportText.contains("Local profile " + localReport.appid))
        precondition(!reportText.contains("Steam app " + localReport.appid), "local reports must not invent a Steam identity")
        precondition(reportText.contains("With spaces"), "local reports must retain the originating bottle")
        print("Shared Report library, exact executable selection, local identity and bottle provenance tests passed.")
        try fm.removeItem(at: shipping)
        precondition(definition.root(for: alternative) == nil, "an alternate executable alone must not satisfy the primary layout")
        print("Programs preference, shortcut patch matching, originating prefix, shared library and Steam deduplication tests passed.")

        // Signed module catalog verification + stdin execution + fail-closed tamper & symlink tests.
        let modRoot = root.appendingPathComponent("modules-test")
        let modSrc = modRoot.appendingPathComponent("src")
        let modOut = modRoot.appendingPathComponent("release")
        let modRunner = modRoot.appendingPathComponent("crossover-27.0.0.41069-fex/CrossOver")
        let sentinel = modRoot.appendingPathComponent("ran.sentinel")
        try fm.createDirectory(at: modSrc, withIntermediateDirectories: true)
        try fm.createDirectory(at: modRunner.appendingPathComponent("lib/wine/x86_64-unix"), withIntermediateDirectories: true)
        let modScript = """
        #!/bin/bash
        HERE="$(cd "$(dirname "$0")" && pwd)"
        [ -f "$HERE/engine-modules.json" ] || exit 11
        [ -f "$HERE/engine-27.0.0.41069-x86_64-unix-winecoreaudio.so" ] || exit 12
        touch "\(sentinel.path)"
        echo "installed_ok"
        """
        try Data(modScript.utf8).write(to: modSrc.appendingPathComponent("engine-modules.sh"))
        try Data("{\"builds\":[{\"build\":\"27.0.0.41069\",\"crossover\":\"Test\",\"wine\":\"11.17\",\"files\":{}}]}\n".utf8)
            .write(to: modSrc.appendingPathComponent("engine-modules.json"))
        try Data("stub".utf8).write(to: modSrc.appendingPathComponent("engine-27.0.0.41069-x86_64-unix-winecoreaudio.so"))
        let signingKey = Curve25519.Signing.PrivateKey()
        let keyFile = modRoot.appendingPathComponent("signing.key")
        try Data((signingKey.rawRepresentation.base64EncodedString() + "\n").utf8).write(to: keyFile)
        let pubKey = signingKey.publicKey.rawRepresentation.base64EncodedString()
        try Updater.makeRelease(.modules, from: modSrc, to: modOut, keyFile: keyFile, version: 4000000099,
                                minimumApp: "0",
                                names: ["engine-modules.sh", "engine-modules.json", "engine-27.0.0.41069-x86_64-unix-winecoreaudio.so"])
        _ = try await Updater.update(.modules, from: modOut, publicKey: pubKey)
        let activeModules = Catalog.active(.modules)
        let testTarget = EngineTarget(root: modRunner, build: "27.0.0.41069", name: "Test Runner",
                                      app: nil, fex: false, release: "Preview 20261006")
        let modLines = Collected()
        let okCode = await Engine.run(testTarget, catalog: activeModules.dir, []) { modLines.add($0) }
        precondition(okCode == 0 && fm.fileExists(atPath: sentinel.path) && modLines.all.contains("installed_ok"),
                     "valid signed module catalog must execute via /bin/bash -s stdin pipe")

        // 1-byte modification of engine-modules.sh in modules/current must fail closed before spawning /bin/bash.
        try? fm.removeItem(at: sentinel)
        let installedScript = Paths.modules.appendingPathComponent("current/engine-modules.sh").resolvingSymlinksInPath()
        var modifiedData = try Data(contentsOf: installedScript)
        modifiedData[modifiedData.count - 1] = 0x20
        try modifiedData.write(to: installedScript)
        let tamperLines = Collected()
        let tamperCode = await Engine.run(testTarget, catalog: activeModules.dir, []) { tamperLines.add($0) }
        precondition(tamperCode != 0 && !fm.fileExists(atPath: sentinel.path),
                     "1-byte modification to engine-modules.sh must fail closed before spawning /bin/bash")

        // Replacing engine-modules.sh with a symlink (even to identical valid bytes) must fail closed (O_NOFOLLOW).
        let backupScript = modRoot.appendingPathComponent("valid-copy.sh")
        try Data(modScript.utf8).write(to: backupScript)
        try fm.removeItem(at: installedScript)
        try fm.createSymbolicLink(at: installedScript, withDestinationURL: backupScript)
        let symlinkLines = Collected()
        let symlinkCode = await Engine.run(testTarget, catalog: activeModules.dir, []) { symlinkLines.add($0) }
        precondition(symlinkCode != 0 && !fm.fileExists(atPath: sentinel.path),
                     "symlinked engine-modules.sh must fail closed via O_NOFOLLOW before spawning /bin/bash")
        print("Signed module verification, O_NOFOLLOW symlink rejection and stdin execution tests passed.")

        try await testSettingsPersistence(runnerPath: modRunner.path)

        // 2. Corrupt pad.json causes PadStore.load() to throw and prevents subsequent update paths from overwriting it.
        let corruptPad = Data("{ invalid json !!!".utf8)
        try fm.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        try corruptPad.write(to: PadStore.file, options: .atomic)
        var loadThrew = false
        do {
            _ = try PadStore.load()
        } catch {
            loadThrew = true
        }
        precondition(loadThrew, "PadStore.load() must throw on corrupt pad.json instead of returning empty defaults")
        var updateThrew = false
        do {
            _ = try PadStore.update { $0.diagnostics = true }
        } catch {
            updateThrew = true
        }
        precondition(updateThrew, "PadStore.update must refuse to overwrite corrupt pad.json")
        var saveThrew = false
        do {
            try PadStore().save()
        } catch {
            saveThrew = true
        }
        precondition(saveThrew, "PadStore.save must refuse to overwrite corrupt pad.json")
        precondition((try? Data(contentsOf: PadStore.file)) == corruptPad,
                     "corrupt pad.json must remain untouched after failed load/update/save")
        try? fm.removeItem(at: PadStore.file)

        try await testConcurrentCatalogUpdates(modRoot: modRoot, keyFile: keyFile, pubKey: pubKey)

        try await testInstallerShutdown(modRoot: modRoot, keyFile: keyFile, pubKey: pubKey, testTarget: testTarget)

        // Moved app bundle resolution test: moving MacGameFix.app while MenuBarAgent holds an open fd
        // resolves to the new location via F_GETPATH, and falls back if bundleFD is unavailable.
        let bundleRoot = modRoot.appendingPathComponent("moved-bundle-test")
        let oldApp = bundleRoot.appendingPathComponent("Build/MacGameFix.app", isDirectory: true)
        let newApp = bundleRoot.appendingPathComponent("Applications/MacGameFix.app", isDirectory: true)
        try fm.createDirectory(at: oldApp.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: newApp.deletingLastPathComponent(), withIntermediateDirectories: true)
        let oldExe = oldApp.appendingPathComponent("Contents/MacOS/MacGameFix")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: oldExe)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: oldExe.path)
        let bundleFD = open(oldApp.path, O_RDONLY | O_CLOEXEC)
        precondition(bundleFD >= 0, "must open bundle directory descriptor for move tracking")
        try fm.moveItem(at: oldApp, to: newApp)
        let resolvedMoved = await MainActor.run {
            MenuBarAgent.resolveBundleURL(bundleFD: bundleFD, bundleURL: oldApp, fallbackCandidates: [])
        }
        close(bundleFD)
        precondition(resolvedMoved.resolvingSymlinksInPath().standardizedFileURL
                     == newApp.resolvingSymlinksInPath().standardizedFileURL,
                     "MenuBarAgent.resolveBundleURL must follow a moved bundle via F_GETPATH")
        let resolvedFallback = await MainActor.run {
            MenuBarAgent.resolveBundleURL(bundleFD: -1, bundleURL: oldApp, fallbackCandidates: [newApp])
        }
        precondition(resolvedFallback.resolvingSymlinksInPath().standardizedFileURL
                     == newApp.resolvingSymlinksInPath().standardizedFileURL,
                     "MenuBarAgent.resolveBundleURL must fall back to valid candidates when original path is gone")
        print("Moved app bundle resolution tests passed.")
        print("Local game discovery, identity, profile configuration, launch environment and Game Mode tests passed.")
    }
    private static func testSettingsPersistence(runnerPath: String) async throws {
        let fm = FileManager.default
        // 1. Interleaved AutoSettings updates retain both user toggle and agent modulesKept/rosettaKept updates.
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
        // The subprocess commits its independent field before releasing the lock.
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

    private static func testConcurrentCatalogUpdates(modRoot: URL, keyFile: URL, pubKey: String) async throws {
        let fm = FileManager.default
        // 3. Two concurrent Updater.update() calls targeting the same catalog version both succeed with no dangling symlink.
        let concSrc = modRoot.appendingPathComponent("conc-src")
        let concRel = modRoot.appendingPathComponent("conc-rel")
        try fm.createDirectory(at: concSrc, withIntermediateDirectories: true)
        try Data("{\"games\":[],\"testing\":[]}\n".utf8).write(to: concSrc.appendingPathComponent("games.json"))
        let script = """
        #!/bin/bash
        set -eu
        directory="$(dirname -- "$0")"
        [ "$directory" = "$MGVF_SCRIPT_DIR" ]
        [ ! -e "$directory/games.json" ]
        [ "$(cat "$directory/game asset.txt")" = "verified sibling" ]
        [ "$1" = "argument with spaces" ]
        echo "used verified sibling"
        exit 7
        """
        try Data(script.utf8).write(to: concSrc.appendingPathComponent("install-conc.sh"))
        try Data("verified sibling".utf8).write(to: concSrc.appendingPathComponent("game asset.txt"))
        try Updater.makeRelease(.fixes, from: concSrc, to: concRel, keyFile: keyFile, version: 4000000123,
                                minimumApp: "0", names: ["games.json", "install-conc.sh", "game asset.txt"])
        let currentFixLink = Paths.catalogs.appendingPathComponent("current")
        let targetFixDir = Paths.catalogs.appendingPathComponent("4000000123")
        final class MonitorFlag: @unchecked Sendable {
            private let l = NSLock()
            private var _stop = false
            private var _dangling = false
            var stop: Bool { get { l.withLock { _stop } } set { l.withLock { _stop = newValue } } }
            var dangling: Bool { get { l.withLock { _dangling } } set { l.withLock { _dangling = newValue } } }
        }
        let flag = MonitorFlag()
        let monitor = Task.detached {
            while !flag.stop {
                var st = stat()
                if lstat(currentFixLink.path, &st) == 0 {
                    var targetSt = stat()
                    if stat(currentFixLink.path, &targetSt) != 0 {
                        flag.dangling = true
                        break
                    }
                }
                try? await Task.sleep(nanoseconds: 100_000)
            }
        }
        let results = try await withThrowingTaskGroup(of: String.self) { group -> [String] in
            group.addTask { try await Updater.update(.fixes, from: concRel, publicKey: pubKey) }
            group.addTask { try await Updater.update(.fixes, from: concRel, publicKey: pubKey) }
            var out: [String] = []
            for try await line in group { out.append(line) }
            return out
        }
        flag.stop = true
        await monitor.value
        precondition(results.count == 2 && results.allSatisfy { $0.contains("4000000123") },
                     "both concurrent Updater.update calls targeting same version must succeed")
        precondition(!flag.dangling, "catalog current symlink must never dangle during concurrent updates")
        precondition(Updater.verifyInstalled(dir: targetFixDir, kind: .fixes),
                     "target catalog version directory must remain intact and verified")
        let temp = GameMode.temporary
        let before = try Set(fm.contentsOfDirectory(atPath: temp.path))
        let lines = Collected()
        let code = await Updater.runVerifiedScript(named: "install-conc.sh", in: targetFixDir, kind: .fixes,
                                                   assetFilter: { $0 == "game asset.txt" },
                                                   arguments: ["argument with spaces"], environment: [:]) { lines.add($0) }
        precondition(code == 7, "verified installer must receive its sibling and argument, then return its own exit status")
        let after = try Set(fm.contentsOfDirectory(atPath: temp.path))
        precondition(before == after, "installer failure must clean up verified staging")
        let asset = targetFixDir.appendingPathComponent("game asset.txt")
        let original = try Data(contentsOf: asset)
        try Data("tampered".utf8).write(to: asset)
        precondition(!Updater.verifyInstalled(dir: targetFixDir, kind: .fixes),
                     "verification without retained bytes must still reject a modified asset")
        try original.write(to: asset)
        print("Concurrent catalog installation and full asset verification tests passed.")
    }

    private static func testInstallerShutdown(modRoot: URL, keyFile: URL, pubKey: String, testTarget: EngineTarget) async throws {
        let fm = FileManager.default
        // Pass 3 tests: non-blocking fail-closed InstallLock, MenuBarAgent graceful shutdown, and relaunch() quit-all suppression.
        // 1. InstallLock.acquire() and runners fail closed when installer.lock is a symlink (O_NOFOLLOW).
        try fm.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        try? fm.removeItem(at: Paths.installLock)
        let lockAliasTarget = modRoot.appendingPathComponent("real-lock-target")
        try Data().write(to: lockAliasTarget)
        try fm.createSymbolicLink(at: Paths.installLock, withDestinationURL: lockAliasTarget)
        var lockThrew = false
        do {
            let unexpected = try await InstallLock.acquire()
            unexpected.release()
        } catch {
            lockThrew = true
        }
        precondition(lockThrew, "InstallLock.acquire() must fail closed when installer.lock is a symlink")
        try? fm.removeItem(at: Paths.installLock)

        // Prepare a fresh slow-running signed modules script for Engine.run + MenuBarAgent shutdown test.
        let slowSrc = modRoot.appendingPathComponent("slow-mod-src")
        let slowOut = modRoot.appendingPathComponent("slow-mod-rel")
        let slowStarted = modRoot.appendingPathComponent("slow-started.sentinel")
        let slowRelease = modRoot.appendingPathComponent("slow-release.sentinel")
        let slowDone = modRoot.appendingPathComponent("slow-done.sentinel")
        try fm.createDirectory(at: slowSrc, withIntermediateDirectories: true)
        let slowScript = """
        #!/bin/bash
        touch "\(slowStarted.path)"
        for ((attempt=0; attempt<200; attempt++)); do
          if [ -f "\(slowRelease.path)" ]; then break; fi
          sleep 0.025
        done
        [ -f "\(slowRelease.path)" ] || exit 1
        touch "\(slowDone.path)"
        echo "slow_done"
        """
        try Data(slowScript.utf8).write(to: slowSrc.appendingPathComponent("engine-modules.sh"))
        try Data("{\"builds\":[{\"build\":\"27.0.0.41069\",\"crossover\":\"Test\",\"wine\":\"11.17\",\"files\":{}}]}\n".utf8)
            .write(to: slowSrc.appendingPathComponent("engine-modules.json"))
        try Data("stub".utf8).write(to: slowSrc.appendingPathComponent("engine-27.0.0.41069-x86_64-unix-winecoreaudio.so"))
        try Updater.makeRelease(.modules, from: slowSrc, to: slowOut, keyFile: keyFile, version: 4000000199,
                                minimumApp: "0",
                                names: ["engine-modules.sh", "engine-modules.json", "engine-27.0.0.41069-x86_64-unix-winecoreaudio.so"])
        _ = try await Updater.update(.modules, from: slowOut, publicKey: pubKey)
        let slowCatalog = Catalog.active(.modules).dir

        // Helper to test whether installer.lock is currently held via non-blocking flock(LOCK_EX | LOCK_NB).
        func probeInstallLockFree() -> Bool {
            let fd = open(Paths.installLock.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return true }
            defer { close(fd) }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                _ = flock(fd, LOCK_UN)
                return true
            }
            return false
        }

        // 2. MenuBarAgent returns .terminateLater while child /bin/bash installer holds installer.lock,
        // keeps installer.lock held until /bin/bash exits, and replies to terminate only afterward.
        let agent = await MainActor.run { MenuBarAgent() }
        final class TerminateBox: @unchecked Sendable {
            private let l = NSLock()
            private var _replied = false
            var replied: Bool { get { l.withLock { _replied } } set { l.withLock { _replied = newValue } } }
        }
        let replyBox = TerminateBox()
        await MainActor.run {
            let app = NSApplication.shared
            _ = app
            agent.deferAppKitReplyForTesting = true
            agent.onTerminateReply = { _ in replyBox.replied = true }
            agent.performPassForTesting {
                _ = await Engine.run(testTarget, catalog: slowCatalog, []) { _ in }
            }
        }
        var waitTicks = 0
        while (!fm.fileExists(atPath: slowStarted.path) || probeInstallLockFree()) && waitTicks < 200 {
            try await Task.sleep(nanoseconds: 20_000_000)
            waitTicks += 1
        }
        precondition(fm.fileExists(atPath: slowStarted.path) && !probeInstallLockFree(),
                     "mock long-running installer must hold installer.lock before quit is requested")

        let quitReply = await MainActor.run { agent.applicationShouldTerminate(NSApplication.shared) }
        precondition(quitReply == .terminateLater,
                     "MenuBarAgent must return .terminateLater when quitting while an installer is active")
        let waitingImmediately = await MainActor.run { agent.quitWaiting }
        precondition(waitingImmediately && !replyBox.replied && !probeInstallLockFree(),
                     "MenuBarAgent must keep installer.lock held and defer termination reply until installer finishes")

        try Data().write(to: slowRelease)
        var doneTicks = 0
        while !replyBox.replied && doneTicks < 250 {
            try await Task.sleep(nanoseconds: 25_000_000)
            doneTicks += 1
        }
        let finishedLooking = await MainActor.run { !agent.looking && !agent.quitWaiting }
        precondition(replyBox.replied && finishedLooking && fm.fileExists(atPath: slowDone.path),
                     "MenuBarAgent must finish active child /bin/bash installer before replying to terminate")
        precondition(probeInstallLockFree() && !InstallLock.isHeldInProcess,
                     "installer.lock must be released before MenuBarAgent finishes termination")

        // 3. WindowApp suppresses quit-all broadcast when terminating for AppUpdate.relaunch()
        // and AppLifetime ignores self / stale-timestamp quit-all notifications.
        await MainActor.run {
            let app = NSApplication.shared
            let now = Date()
            let selfNote = Notification(name: AppLifetime.quitNotification, object: nil,
                                        userInfo: ["senderPID": Int(ProcessInfo.processInfo.processIdentifier),
                                                   "sentAt": now.addingTimeInterval(1).timeIntervalSince1970])
            let staleNote = Notification(name: AppLifetime.quitNotification, object: nil,
                                         userInfo: ["senderPID": 999999,
                                                    "sentAt": now.addingTimeInterval(-10).timeIntervalSince1970])
            let validPeerNote = Notification(name: AppLifetime.quitNotification, object: nil,
                                             userInfo: ["senderPID": 999999,
                                                        "sentAt": now.addingTimeInterval(1).timeIntervalSince1970])
            AppLifetime.relaunching = false
            AppLifetime.quitting = false
            precondition(!AppLifetime.shouldHonorQuitNotification(selfNote, processStartedAt: now),
                         "quit-all from same PID must be ignored")
            precondition(!AppLifetime.shouldHonorQuitNotification(staleNote, processStartedAt: now),
                         "stale quit-all sent before agent startup must be ignored")
            precondition(AppLifetime.shouldHonorQuitNotification(validPeerNote, processStartedAt: now),
                         "valid peer quit-all sent after startup must be honored when not relaunching")

            let windowDelegate = WindowApp()
            AppLifetime.relaunching = true
            AppLifetime.quitting = false
            WindowApp.busy = false
            let winReply = windowDelegate.applicationShouldTerminate(app)
            precondition(winReply == .terminateNow && !AppLifetime.quitting,
                         "WindowApp terminating during AppUpdate.relaunch() must not broadcast quit-all to newly bootstrapped MenuBarAgent")
            AppLifetime.relaunching = false
            AppLifetime.quitting = false
        }
        print("Pass 3 InstallLock fail-closed/non-blocking, MenuBarAgent graceful shutdown, and relaunch quit-all tests passed.")
    }

}
