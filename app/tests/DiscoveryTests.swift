// Discovery, CrossOver shortcuts, .lnk parsing, bottle roots, and launch environment tests.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum DiscoveryTests {
    static func run(root: URL) async throws {
        let fm = FileManager.default
        let first = root.appendingPathComponent("First/Game.exe")
        let second = root.appendingPathComponent("Second/Game.exe")
        let unique = root.appendingPathComponent("First/Unique.EXE")
        for exe in [first, second, unique] {
            try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: exe)
        }
        let fixtures = [first, second, unique].map {
            InstalledGame(appid: LocalGames.profileID($0), name: $0.deletingPathExtension().lastPathComponent, executable: $0)
        }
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
        precondition(Set(roots.map(\.path)) == Set([configured, other, standard].map(\.canonicalPath)),
                     "preference, default and engine roots must merge and deduplicate")

        try checkSteamPrefixes(in: standard, library: root.appendingPathComponent("Shared Steam Library"))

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

        let realHome = FileManager.default.homeDirectoryForCurrentUser
        let real = CrossOverShortcuts.installed(directory: realHome.appendingPathComponent("Applications/CrossOver"))
        print("Resolved \(real.count) existing CrossOver application shortcuts (read-only).")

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
        precondition(definition.root(for: shipping)?.path == patchRoot.canonicalPath)
        precondition(definition.root(for: alternative)?.path == patchRoot.canonicalPath)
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
    }

    private static func checkSteamPrefixes(in bottleRoot: URL, library: URL) throws {
        let fm = FileManager.default
        let bottle = bottleRoot.appendingPathComponent("Steam Bottle")
        let config = bottle.appendingPathComponent("drive_c/Program Files (x86)/Steam/config")
        let registry = bottle.appendingPathComponent("drive_c/windows/system32")
        let drives = bottle.appendingPathComponent("dosdevices")
        let steamapps = library.appendingPathComponent("steamapps")
        let common = steamapps.appendingPathComponent("common")
        let game = common.appendingPathComponent("Game")
        let prefix = steamapps.appendingPathComponent("compatdata/4242/pfx")
        defer { try? fm.removeItem(at: bottle) }
        for folder in [config, registry, drives, game, prefix] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try fm.createSymbolicLink(at: drives.appendingPathComponent("s:"), withDestinationURL: library)
        try #""path" "S:""#.write(to: config.appendingPathComponent("libraryfolders.vdf"), atomically: true, encoding: .utf8)
        try #""installdir" "Game""#.write(to: steamapps.appendingPathComponent("appmanifest_4242.acf"), atomically: true, encoding: .utf8)
        try Data().write(to: prefix.appendingPathComponent("user.reg"))
        let dinput = registry.appendingPathComponent("dinput8.dll")
        try Data().write(to: dinput)

        let context = Libraries.ScanContext()
        precondition(context.bottleCommonLibraries == Libraries.bottleLibraries())
        precondition(context.bottleCommonLibraries.map(\.canonicalPath).contains(common.canonicalPath))
        let prefixes = Libraries.prefixes(for: game, context: context)
        precondition(prefixes == Libraries.prefixes(for: game))
        precondition(prefixes.map(\.kind) == [.steamPlay, .bottle])
        precondition(prefixes.map { $0.path.canonicalPath } == [prefix.canonicalPath, bottle.canonicalPath])

        try fm.removeItem(at: dinput)
        let withoutDinput = Libraries.ScanContext()
        precondition(Libraries.prefixes(for: game, context: withoutDinput) == [prefixes[0]])
        precondition(Libraries.prefixes(for: game) == [prefixes[0]])
        precondition(withoutDinput.bottleCommonLibraries == context.bottleCommonLibraries)
    }

}
