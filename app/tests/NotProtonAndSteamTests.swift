// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum NotProtonAndSteamTests {
    static func runAll() {
        checkSteamIDs()
        do { try checkShortcuts() }
        catch { preconditionFailure("Steam shortcut fixture failed: \(error)") }
        checkNotProtonVersion()
        checkProcessorsRow()
    }

    private static let legacyExe = "\"/Applications/Demo Game.app\""
    private static let legacyName = "Démo "

    private static func checkSteamIDs() {
        precondition(SteamArtwork.crc32("123456789".utf8) == 0xCBF4_3926)
        precondition(SteamArtwork.crc32([UInt8]()) == 0)
        precondition(SteamArtwork.gridId(exe: legacyExe, appname: legacyName) == 0xF385_3FA0)
        precondition(SteamArtwork.gridId(exe: "/Applications/Demo Game.app", appname: legacyName) == 0xA425_03B1)
        precondition(SteamArtwork.runGameId(gridId: 0xF385_3FA0) == 17_547_501_479_579_877_376)
        precondition(SteamArtwork.launchURL(steamAppID: "400")?.absoluteString == "steam://rungameid/400")
        for invalid in ["", "0", "-1", "4294967296", "400/1", "400?other=1"] {
            precondition(SteamArtwork.launchURL(steamAppID: invalid) == nil)
        }
    }

    private static func checkShortcuts() throws {
        let fm = FileManager.default
        let steam = fm.temporaryDirectory.appendingPathComponent("mgf-steam-tests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: steam) }
        let entry0 = object("0",
                            field("AppName", legacyName),
                            field("Exe", legacyExe),
                            field("StartDir", "\"/Applications\""),
                            field("icon", "/Applications/Demo Game.app/icon.icns"),
                            field("LaunchOptions", "--windowed"),
                            number("IsHidden", 1),
                            number("AllowOverlay", 1),
                            object("tags", field("10", "Mac"), field("2", "Favorites")))
        let entry1 = object("1",
                            field("appname", "Current shortcut"),
                            field("exe", "/Applications/Current.app"),
                            number("appid", 0xFEDC_BA98),
                            number("IsHidden", 0))
        let multiEntry = Data(object("shortcuts", entry0, entry1) + [0x08])
        let otherAccount = Data(object("shortcuts", entry1) + [0x08])
        let invalid = Data(object("shortcuts", entry0))
        for (account, data) in [("10", multiEntry), ("20", otherAccount), ("30", invalid),
                                ("0", multiEntry), ("anonymous", multiEntry)] {
            let config = steam.appendingPathComponent("userdata/\(account)/config")
            try fm.createDirectory(at: config, withIntermediateDirectories: true)
            try data.write(to: config.appendingPathComponent("shortcuts.vdf"))
        }
        try Data().write(to: steam.appendingPathComponent("userdata/40"))
        let config = steam.appendingPathComponent("userdata/10/config")
        let shortcuts = try SteamArtwork.parseShortcuts(multiEntry, configDirectory: config)
        precondition(shortcuts.count == 2)
        let legacy = shortcuts[0]
        precondition(legacy.configDirectory == config && legacy.appname == legacyName && legacy.exe == legacyExe)
        precondition(legacy.startDir == "\"/Applications\"")
        precondition(legacy.icon == "/Applications/Demo Game.app/icon.icns")
        precondition(legacy.launchOptions == "--windowed" && legacy.isHidden && legacy.tags == ["Favorites", "Mac"])
        precondition(legacy.appid == nil && legacy.gridId == 0xF385_3FA0)
        precondition(SteamArtwork.launchURL(shortcut: legacy)?.absoluteString == "steam://rungameid/17547501479579877376")

        let modern = shortcuts[1]
        precondition(modern.appid == 0xFEDC_BA98 && modern.gridId == 0xFEDC_BA98)
        precondition(modern.legacyGridId != modern.gridId && !modern.isHidden && modern.tags.isEmpty)
        precondition(SteamArtwork.launchURL(shortcut: modern)?.absoluteString == "steam://rungameid/18364758542541389824")
        let discovered = SteamArtwork.shortcuts(in: steam)
        precondition(discovered.map(\.appname) == [legacyName, "Current shortcut", "Current shortcut"])
        precondition(discovered.last?.configDirectory.deletingLastPathComponent().lastPathComponent == "20")
        for end in [0, 1, multiEntry.count / 2, multiEntry.count - 1] {
            let truncated = try? SteamArtwork.parseShortcuts(Data(multiEntry.prefix(end)), configDirectory: config)
            precondition(truncated == nil)
        }
    }

    private static func object(_ key: String, _ children: [UInt8]...) -> [UInt8] {
        [0x00] + Array(key.utf8) + [0x00] + children.flatMap { $0 } + [0x08]
    }

    private static func field(_ key: String, _ value: String) -> [UInt8] {
        [0x01] + Array(key.utf8) + [0x00] + Array(value.utf8) + [0x00]
    }

    private static func number(_ key: String, _ value: UInt32) -> [UInt8] {
        [0x02] + Array(key.utf8) + [0x00] + withUnsafeBytes(of: value.littleEndian, Array.init)
    }

    private static func checkNotProtonVersion() {
        let table = NotProtonVersion.Table(schema: 1, oldest: "1.2.8", newest: "1.2.10",
            notes: [.init(from: "1.2.9.4", to: "1.2.9.5", text: "Known regression")])
        precondition(NotProtonVersion.numbers("1.2.9.4-plugins.1") == "1.2.9.4")
        precondition(NotProtonVersion.standing("1.2.7", table) == .older(than: "1.2.8"))
        precondition(NotProtonVersion.standing("1.2.9.4-plugins.1", table) == .noted("Known regression"))
        precondition(NotProtonVersion.standing("1.2.9.5", table) == .noted("Known regression"))
        precondition(NotProtonVersion.standing("1.2.9.6", table) == .tested)
        precondition(NotProtonVersion.standing("1.2.10.0", table) == .tested)
        precondition(NotProtonVersion.standing("1.2.11", table) == .newer(than: "1.2.10"))
    }

    private static func checkProcessorsRow() {
        precondition(ProcessorsRow.choices(all: 16, performance: 12) == [4, 6, 8, 10, 12, 14])
        precondition(ProcessorsRow.choices(all: 10, performance: 5) == [4, 5, 6, 8])
        precondition(ProcessorsRow.choices(all: 4, performance: 4).isEmpty)
        let many = ProcessorsRow.choices(all: 128, performance: 61)
        precondition(many.count < ProcessorsRow.maxChoices && many.contains(61) && many.allSatisfy { $0 <= 64 })
        let row = ProcessorsRow.text(all: 16, performance: 12, grouped: true)
        precondition(row.contains("default = 0\nchoice = 0 = All (16)"))
        precondition(row.contains("choice = 12 = 12 (performance cores)"))
    }
}
