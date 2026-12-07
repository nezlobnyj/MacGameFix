// Unit tests for shared Core utilities, ScanContext consistency, and Report scrubbing.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Foundation

enum CoreUtilitiesTests {
    private static func checkGameModeAndAWDL() {
        let automatic = GameMode.parsePolicyStatus("Game mode is off.\nGame mode enablement policy is currently automatic.")
        precondition(automatic.activity == .off && automatic.policy == "Automatic")
        let forced = GameMode.parsePolicyStatus("\u{1b}[32mGame mode is on.\u{1b}[0m\nGame mode is forced always on.")
        precondition(forced.activity == .on && forced.policy == "Forced On")
        let policyOnly = GameMode.parsePolicyStatus("Game mode enablement policy is currently automatic.")
        precondition(policyOnly.activity == .unknown && policyOnly.policy == "Automatic" && policyOnly.detail != nil)

        precondition(AWDL.suppressionRequest(enabled: true, inGameModeOnly: true) { forced.activity }.suppress)
        for activity in [automatic.activity, policyOnly.activity, .unavailable] {
            precondition(!AWDL.suppressionRequest(enabled: true, inGameModeOnly: true) { activity }.suppress)
        }
        precondition(AWDL.suppressionRequest(enabled: true, inGameModeOnly: false) {
            preconditionFailure("system-wide suppression must not query Game Mode")
        }.suppress)
        precondition(!AWDL.suppressionRequest(enabled: false, inGameModeOnly: true) {
            preconditionFailure("disabled suppression must not query Game Mode")
        }.suppress)
    }

    private static func checkPadBattery() {
        func usbReport(_ batteryByte: UInt8) -> [UInt8] {
            var report = [UInt8](repeating: 0, count: 64)
            report[0] = 0x01
            report[53] = batteryByte
            return report
        }
        func btReport(_ batteryByte: UInt8) -> [UInt8] {
            var report = [UInt8](repeating: 0, count: 78)
            report[0] = 0x31
            report[54] = batteryByte
            return report
        }

        // USB DualSense reports (0x01, byte 53)
        precondition(PadBattery.parseDualSenseReport(reportID: 0x01, bytes: usbReport(0x29)) == .reading(level: 100, state: "charged"))
        precondition(PadBattery.parseDualSenseReport(reportID: 0x01, bytes: usbReport(0x28)) == .reading(level: 100, state: "charged"))
        precondition(PadBattery.parseDualSenseReport(reportID: 0x01, bytes: usbReport(0x14)) == .reading(level: 45, state: "charging"))
        precondition(PadBattery.parseDualSenseReport(reportID: 0x01, bytes: usbReport(0x19)) == .reading(level: 95, state: "charging"))
        precondition(PadBattery.parseDualSenseReport(reportID: 0x01, bytes: usbReport(0x1a)) == .reading(level: 100, state: "charging"))
        precondition(PadBattery.parseDualSenseReport(reportID: 0x01, bytes: usbReport(0x00)) == .reading(level: 5, state: ""))
        precondition(PadBattery.parseDualSenseReport(reportID: 0x01, bytes: usbReport(0x08)) == .reading(level: 85, state: ""))
        precondition(PadBattery.parseDualSenseReport(reportID: 0x01, bytes: usbReport(0x0a)) == .reading(level: 100, state: ""))
        for err: UInt8 in [0xa3, 0xb0, 0xf2, 0x37] {
            precondition(PadBattery.parseDualSenseReport(reportID: 0x01, bytes: usbReport(err)) == .unknown)
        }

        // Bluetooth full DualSense reports (0x31, byte 54)
        precondition(PadBattery.parseDualSenseReport(reportID: 0x31, bytes: btReport(0x29)) == .reading(level: 100, state: "charged"))
        precondition(PadBattery.parseDualSenseReport(reportID: 0x31, bytes: btReport(0x05)) == .reading(level: 55, state: ""))
        precondition(PadBattery.parseDualSenseReport(reportID: 0x31, bytes: btReport(0x12)) == .reading(level: 25, state: "charging"))

        // Short BT basic 0x01 report and unrelated report IDs must be ignored
        precondition(PadBattery.parseDualSenseReport(reportID: 0x01, bytes: [UInt8](repeating: 0, count: 10)) == .ignore)
        precondition(PadBattery.parseDualSenseReport(reportID: 0x31, bytes: [UInt8](repeating: 0, count: 54)) == .ignore)
        precondition(PadBattery.parseDualSenseReport(reportID: 0x05, bytes: [UInt8](repeating: 0, count: 64)) == .ignore)

        // Reading symbols and merge behavior
        let gcFullQuirk = PadBattery.Reading.make(name: "DualSense", level: 95, state: "charging")
        let hidFull = PadBattery.Reading.make(name: "DualSense", level: 100, state: "charged")
        let gcDischarging = PadBattery.Reading.make(name: "DualSense", level: 45, state: "")
        let gcXbox = PadBattery.Reading.make(name: "Xbox", level: 70, state: "")
        let hidEdge = PadBattery.Reading.make(name: "DualSense Edge", level: 100, state: "charged")
        precondition(gcFullQuirk.symbol == "battery.100percent.bolt" && hidFull.symbol == "battery.100percent")
        precondition(gcDischarging.symbol == "battery.50percent")

        precondition(PadBattery.merge(gcReadings: [gcFullQuirk, gcXbox], hidReadings: [hidFull]) == [hidFull, gcXbox])
        precondition(PadBattery.merge(gcReadings: [gcDischarging, gcFullQuirk], hidReadings: [hidFull]) == [gcDischarging, hidFull])
        precondition(PadBattery.merge(gcReadings: [gcFullQuirk], hidReadings: []) == [gcFullQuirk])
        precondition(PadBattery.merge(gcReadings: [], hidReadings: [hidFull]) == [hidFull])
        precondition(PadBattery.merge(gcReadings: [gcFullQuirk], hidReadings: [hidEdge]) == [hidEdge])
    }

    private static func checkBackgroundLimit() {
        let conf = BackgroundLimit.configText(enabled: true, fps: 10, ecores: true, exclusions: [])
        precondition(conf.contains("enabled=1\n") && conf.contains("fps=10\n") && conf.contains("ecores=1\n"))
        let clamped = BackgroundLimit.configText(enabled: false, fps: 999, ecores: false, exclusions: [])
        precondition(clamped.contains("enabled=0\n") && clamped.contains("fps=60\n") && clamped.contains("ecores=0\n"))

        let seed = "[Bottle]\n\"Name\" = \"Test\"\n\n[EnvironmentVariables]\n\"FOO\" = \"bar\"\n"
        let added = BackgroundLimit.bottleConfiguration(seed, dylibPath: "/tmp/libmgf-bglimit.dylib")
        precondition(added.changed && !added.skippedConflict)
        precondition(added.text.contains(BackgroundLimit.marker))
        precondition(added.text.contains("\"DYLD_INSERT_LIBRARIES\" = \"/tmp/libmgf-bglimit.dylib\""))
        precondition(added.text.contains("\"FOO\" = \"bar\""))

        let idempotent = BackgroundLimit.bottleConfiguration(added.text, dylibPath: "/tmp/libmgf-bglimit.dylib")
        precondition(!idempotent.changed && !idempotent.skippedConflict && idempotent.text == added.text)

        let removed = BackgroundLimit.bottleConfiguration(added.text, dylibPath: nil)
        precondition(removed.changed && removed.text == seed)

        let conflictSeed = "[EnvironmentVariables]\n\"DYLD_INSERT_LIBRARIES\" = \"/custom/other.dylib\"\n"
        let conflict = BackgroundLimit.bottleConfiguration(conflictSeed, dylibPath: "/tmp/libmgf-bglimit.dylib")
        precondition(!conflict.changed && conflict.skippedConflict && conflict.text == conflictSeed)

        precondition(Fans.reportSummary("2026-11-29 12:00:00 game in background: automatic on")
            .contains("in background"))

        // Synthetic 64-bit Mach-O with LC_SEGMENT_64 (__text at offset 256) + LC_RPATH
        // to verify LC_LOAD_WEAK_DYLIB injection and idempotency without touching real binaries.
        var macho = Data(count: 512)
        func putU32(_ off: Int, _ v: UInt32) {
            var le = v.littleEndian
            macho.replaceSubrange(off..<(off + 4), with: Data(bytes: &le, count: 4))
        }
        putU32(0, 0xfeed_facf) // MH_MAGIC_64
        putU32(16, 2)          // ncmds = 2
        putU32(20, 152 + 48)   // sizeofcmds = 200 (headerEnd = 232, free = 256 - 232 = 24? make __text 320 -> free = 88)
        // LC_SEGMENT_64 (72 + 1 section * 80 = 152) at offset 32
        putU32(32, 0x19)
        putU32(36, 152)
        putU32(32 + 64, 1)         // nsects = 1
        putU32(32 + 72 + 48, 320)  // section[0].offset = 320
        // LC_RPATH (48 bytes) at offset 184
        putU32(184, 0x8000_001c)
        putU32(188, 48)
        putU32(192, 12)
        let rpathBytes = Array("@loader_path/../lib".utf8) + [0]
        macho.replaceSubrange(196..<(196 + rpathBytes.count), with: rpathBytes)

        let tmpDir = Paths.temporary.appendingPathComponent("bglimit-macho-test-\(UUID().uuidString)")
        let binDir = tmpDir.appendingPathComponent("MacOS")
        let binURL = binDir.appendingPathComponent("wine")
        let dylibTarget = tmpDir.appendingPathComponent("libmgf-bglimit.dylib")
        try? FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try? macho.write(to: binURL)
        try? Data().write(to: dylibTarget)

        precondition(BackgroundLimit.injectWeakDylib(into: binURL, targetDylib: dylibTarget))
        let injected = try? Data(contentsOf: binURL)
        precondition(injected != nil && injected!.withUnsafeBytes { $0.load(fromByteOffset: 16, as: UInt32.self).littleEndian } == 3)
        let linkURL = tmpDir.appendingPathComponent("lib/b.dylib")
        precondition((try? FileManager.default.destinationOfSymbolicLink(atPath: linkURL.path)) == dylibTarget.path)
        // Second call must be idempotent (ncmds remains 3).
        precondition(BackgroundLimit.injectWeakDylib(into: binURL, targetDylib: dylibTarget))
        let again = try? Data(contentsOf: binURL)
        precondition(again != nil && again!.withUnsafeBytes { $0.load(fromByteOffset: 16, as: UInt32.self).littleEndian } == 3)

        // Gating and inherited Game Mode exclusion state
        precondition(!BackgroundLimit.available(gameMode: false, notProton: false))
        precondition(BackgroundLimit.available(gameMode: true, notProton: false))
        precondition(BackgroundLimit.available(gameMode: false, notProton: true))
        precondition(!BackgroundLimit.effectiveEnabled(requested: true, gameMode: false, notProton: false))
        precondition(BackgroundLimit.effectiveEnabled(requested: true, gameMode: true, notProton: false))
        precondition(BackgroundLimit.effectiveEnabled(requested: true, gameMode: false, notProton: true))
        precondition(!BackgroundLimit.effectiveEnabled(requested: false, gameMode: true, notProton: true))

        precondition(BackgroundLimit.gameModeExclusionState(
            gameID: "g1", executable: "/Bottle/Game.exe", crossOverOnly: true,
            gameModeExcludedIDs: ["g1"], gameModeBlockedNames: []
        ) == .lockedByGameMode)
        precondition(BackgroundLimit.gameModeExclusionState(
            gameID: "g2", executable: "/Other/GAME.EXE", crossOverOnly: true,
            gameModeExcludedIDs: [], gameModeBlockedNames: ["game.exe"]
        ) == .lockedByGameMode)
        precondition(BackgroundLimit.gameModeExclusionState(
            gameID: "g3", executable: "/Steam/Game.exe", crossOverOnly: false,
            gameModeExcludedIDs: ["g3"], gameModeBlockedNames: ["game.exe"]
        ) == .crossOverExcludedByGameMode)
        precondition(BackgroundLimit.gameModeExclusionState(
            gameID: "g4", executable: "/Bottle/Other.exe", crossOverOnly: true,
            gameModeExcludedIDs: ["g1"], gameModeBlockedNames: ["game.exe"]
        ) == .none)
    }

    private static func checkFSR4(root: URL) throws {
        let fm = FileManager.default
        let fsrTestDir = root.appendingPathComponent("fsr4-tests")
        try fm.createDirectory(at: fsrTestDir, withIntermediateDirectories: true)

        // panel.conf preserves unmanaged keys (pixelization_strength, new_look).
        let existingPanel = "sharpness=0.200\npixelization_strength=0.65\nnew_look=1\n"
        let panel = FSR4.panelConfigText(existing: existingPanel, profile: "int8-lite", sharpness: 0.4, rcas: true)
        precondition(panel.contains("sharpness=0.400\n") && panel.contains("rcas=1\n")
            && panel.contains("profile=int8-lite\n") && panel.contains("pixelization_strength=0.65\n")
            && panel.contains("new_look=1\n"))
        let panelClamped = FSR4.panelConfigText(profile: "invalid", sharpness: 2.5, rcas: false)
        precondition(panelClamped == "sharpness=1.000\nrcas=0\nprofile=int8-lite\n")
        precondition(FSR4.fgConfigText(mode: .anr) == "schema=fsr4.fg.settings.v1\nmode=anr\n")

        let vals = FSR4.BottleValues(
            frameworkPath: "/fsr4/D3DMetal",
            rootPath: "/fsr4",
            hookLogPath: "/fsr4/hook.log",
            profile: "int8-lite",
            sharpness: 0.4,
            rcas: true,
            frameGen: .metalfx,
            fgSettingsPath: "/mgf/fg/1.conf",
            anrRuntimePath: "/fsr4/build/anr_runtime_v20"
        )
        let seed = "[Bottle]\n\"Name\" = \"Lego Batman\"\n\n[EnvironmentVariables]\n\"D3DM_ENABLE_METALFX\" = \"1\"\n\"FOO\" = \"bar\"\n"
        let added = try FSR4.bottleConfiguration(seed, values: vals)
        precondition(added.changed && added.blockHash != nil)
        precondition(added.text.contains(FSR4.blockBegin) && added.text.contains(FSR4.blockEnd))
        precondition(added.text.contains("\"D3DMETAL_FRAMEWORK_PATH\" = \"/fsr4/D3DMetal\""))
        // ANR runtime is passed even in metalfx mode so live MetalFX -> ANR works without relaunch.
        precondition(added.text.contains("\"FSR4_ANR_RUNTIME\" = \"/fsr4/build/anr_runtime_v20\""))
        precondition(added.text.components(separatedBy: "\"D3DM_ENABLE_METALFX\"").count == 2)

        let idempotent = try FSR4.bottleConfiguration(added.text, values: vals, expectedBlockHash: added.blockHash)
        precondition(!idempotent.changed && idempotent.text == added.text && idempotent.blockHash == added.blockHash)

        let removed = try FSR4.bottleConfiguration(added.text, values: nil, expectedBlockHash: added.blockHash)
        precondition(removed.changed && removed.text == seed && removed.blockHash == nil)

        // Fail-closed checks:
        func expectThrows(_ block: () throws -> Void, _ msg: String) {
            do { try block(); preconditionFailure(msg) } catch {}
        }
        // 1. Unterminated managed block must NOT drop trailing sections.
        let unterminated = "[EnvironmentVariables]\n; MacGameFix FSR 4 begin\n\"FSR4_ROOT\" = \"/x\"\n[Other]\n\"KEEP\" = \"1\"\n"
        expectThrows({ _ = try FSR4.bottleConfiguration(unterminated, values: nil) }, "unterminated block must fail closed")
        // 2. Edited/tampered managed blocks (custom key, duplicate key, missing required key, never-generated key, value tamper).
        let editedBlock = "[EnvironmentVariables]\n; MacGameFix FSR 4 begin\n\"CUSTOM\" = \"1\"\n; MacGameFix FSR 4 end\n"
        expectThrows({ _ = try FSR4.bottleConfiguration(editedBlock, values: nil) }, "edited block must fail closed")
        let dupKeyBlock = added.text.replacingOccurrences(of: "\"FSR4_ROOT\" = \"/fsr4\"", with: "\"FSR4_ROOT\" = \"/fsr4\"\n\"FSR4_ROOT\" = \"/other\"")
        expectThrows({ _ = try FSR4.bottleConfiguration(dupKeyBlock, values: nil) }, "duplicate key inside block must fail closed")
        let extraFrameworkBlock = added.text.replacingOccurrences(of: FSR4.blockEnd, with: "\"FSR4_FRAMEWORK\" = \"/x\"\n" + FSR4.blockEnd)
        expectThrows({ _ = try FSR4.bottleConfiguration(extraFrameworkBlock, values: nil) }, "FSR4_FRAMEWORK inside block must fail closed")
        let tamperedValBlock = added.text.replacingOccurrences(of: "\"FSR4_ROOT\" = \"/fsr4\"", with: "\"FSR4_ROOT\" = \"/tampered\"")
        expectThrows({ _ = try FSR4.bottleConfiguration(tamperedValBlock, values: nil, expectedBlockHash: added.blockHash) }, "tampered block digest must fail closed")
        // 3. Duplicate [EnvironmentVariables] sections must fail closed.
        let dupEnv = "[EnvironmentVariables]\n\"A\" = \"1\"\n[EnvironmentVariables]\n\"B\" = \"2\"\n"
        expectThrows({ _ = try FSR4.bottleConfiguration(dupEnv, values: vals) }, "duplicate env section must fail closed")
        // 4. Manual unmarked D3DMETAL_FRAMEWORK_PATH conflict must fail closed.
        let manualConflict = "[EnvironmentVariables]\n\"D3DMETAL_FRAMEWORK_PATH\" = \"/custom/D3DMetal\"\n"
        expectThrows({ _ = try FSR4.bottleConfiguration(manualConflict, values: vals) }, "manual conflict must fail closed")
        // 5. Upstream in-place FSR4_FRAMEWORK and upstream ;; fsr4-mac marker must both fail closed (no destructive adoption).
        let inPlace = "[EnvironmentVariables]\n;; fsr4-mac\n\"FSR4_FRAMEWORK\" = \"/Applications/CrossOver.app/D3DMetal\"\n"
        expectThrows({ _ = try FSR4.bottleConfiguration(inPlace, values: vals) }, "upstream in-place must fail closed")
        let upstreamSeed = "[EnvironmentVariables]\n\"KEEP\" = \"yes\"\n;; fsr4-mac\n\"FSR4_ROOT\" = \"/old\"\n\"FSR4_REPLACE\" = \"1\"\n"
        expectThrows({ _ = try FSR4.bottleConfiguration(upstreamSeed, values: vals) }, "upstream fsr4-mac marker must fail closed")
        // 6. D3DM_ENABLE_METALFX=0, "false", or duplicate entries must fail closed.
        expectThrows({ _ = try FSR4.bottleConfiguration("[EnvironmentVariables]\n\"D3DM_ENABLE_METALFX\" = \"0\"\n", values: vals) }, "MetalFX=0 must fail closed")
        expectThrows({ _ = try FSR4.bottleConfiguration("[EnvironmentVariables]\n\"D3DM_ENABLE_METALFX\" = \"false\"\n", values: vals) }, "MetalFX=false must fail closed")
        expectThrows({ _ = try FSR4.bottleConfiguration("[EnvironmentVariables]\n\"D3DM_ENABLE_METALFX\" = \"1\"\n\"D3DM_ENABLE_METALFX\" = \"1\"\n", values: vals) }, "duplicate MetalFX must fail closed")
        // 7. CRLF and TAB control scalars in INI values must fail closed.
        let crlfVals = FSR4.BottleValues(
            frameworkPath: "/fsr4/bad\r\npath/D3DMetal",
            rootPath: "/fsr4", hookLogPath: "/fsr4/hook.log", profile: "int8-lite",
            sharpness: 0.4, rcas: true, frameGen: .metalfx, fgSettingsPath: "/mgf/fg/1.conf", anrRuntimePath: nil
        )
        expectThrows({ _ = try FSR4.bottleConfiguration(seed, values: crlfVals) }, "CRLF in INI value must fail closed")
        let tabVals = FSR4.BottleValues(
            frameworkPath: "/fsr4/bad\tpath/D3DMetal",
            rootPath: "/fsr4", hookLogPath: "/fsr4/hook.log", profile: "int8-lite",
            sharpness: 0.4, rcas: true, frameGen: .metalfx, fgSettingsPath: "/mgf/fg/1.conf", anrRuntimePath: nil
        )
        expectThrows({ _ = try FSR4.bottleConfiguration(seed, values: tabVals) }, "TAB in INI value must fail closed")

        // Lossy2 path check (must match upstream build/fsr411_lossy2/weights_lossy2.npz) & effectiveProfile.
        let fakeRoot = fsrTestDir.appendingPathComponent("fake-root")
        try fm.createDirectory(at: fakeRoot.appendingPathComponent("dist/crossover/D3DMetal.framework/Versions/A"), withIntermediateDirectories: true)
        try Data("fw".utf8).write(to: FSR4.redirectFramework(root: fakeRoot))
        try Data("hook".utf8).write(to: FSR4.hookDylib(root: fakeRoot))
        // Wrong legacy path must NOT unlock lossy2.
        try fm.createDirectory(at: fakeRoot.appendingPathComponent("build/fsr411"), withIntermediateDirectories: true)
        try Data("wrong".utf8).write(to: fakeRoot.appendingPathComponent("build/fsr411/weights_lossy2.npz"))
        precondition(!FSR4.availableProfiles(root: fakeRoot).contains(.lossy2))
        precondition(FSR4.effectiveProfile("lossy2", root: fakeRoot) == "int8-lite")
        // Correct upstream default path unlocks lossy2.
        try fm.createDirectory(at: fakeRoot.appendingPathComponent("build/fsr411_lossy2"), withIntermediateDirectories: true)
        try Data("npz".utf8).write(to: FSR4.lossy2WeightsFile(root: fakeRoot))
        precondition(FSR4.availableProfiles(root: fakeRoot).contains(.lossy2))
        precondition(FSR4.effectiveProfile("lossy2", root: fakeRoot) == "lossy2")

        // ANR validation must reject zero-byte helper + bogus {"invalid":true} manifest.
        let fakeANR = fakeRoot.appendingPathComponent("build/anr_runtime_v20")
        try fm.createDirectory(at: fakeANR, withIntermediateDirectories: true)
        try Data().write(to: fakeRoot.appendingPathComponent("build/anr_helpers_ui_v2.metallib"))
        try Data("{\"invalid\":true}".utf8).write(to: fakeANR.appendingPathComponent("manifest.json"))
        precondition(FSR4.anrRuntime(root: fakeRoot) == nil, "invalid ANR runtime must be rejected")

        // panel.conf symlink must fail closed rather than silently overwriting.
        let panelTarget = fsrTestDir.appendingPathComponent("panel-target.conf")
        try Data("keep=1\n".utf8).write(to: panelTarget)
        try fm.createSymbolicLink(at: FSR4.panelConfigFile(root: fakeRoot), withDestinationURL: panelTarget)
        expectThrows({ try FSR4.writePanelConfig(root: fakeRoot, profile: "int8-lite", sharpness: 0.4, rcas: true) }, "symlinked panel.conf must fail closed")
        try fm.removeItem(at: FSR4.panelConfigFile(root: fakeRoot))

        // Deselecting an external bottle via saveAndApplyBottleEntries must still clean up its redirect via state.json.
        let extBottle = fsrTestDir.appendingPathComponent("ExternalBottle")
        try fm.createDirectory(at: extBottle, withIntermediateDirectories: true)
        let extConf = extBottle.appendingPathComponent("cxbottle.conf")
        try seed.write(to: extConf, atomically: true, encoding: .utf8)
        let snap1 = try FSR4.bottleEntriesData()
        let entry1 = FSR4.BottleEntry(path: extBottle.canonicalPath, enabled: true, frameGen: FSR4.FrameGen.metalfx.rawValue)
        let applyOn = try FSR4.saveAndApplyBottleEntries(
            [entry1], replacing: snap1, enabled: true, configuredRoot: fakeRoot.path,
            profile: "int8-lite", sharpness: 0.4, rcas: true
        )
        precondition(applyOn.result.errors.isEmpty, "apply enable failed: \(applyOn.result.errorText)")
        let afterOn = try String(contentsOf: extConf, encoding: .utf8)
        precondition(afterOn.contains(FSR4.blockBegin))
        precondition(FSR4.hasManagedBottles())

        // Failed FG write during reconfiguration must NOT desynchronize cxbottle.conf and state.json blockHash.
        let fgPath = FSR4.fgConfigFile(forBottlePath: extBottle.canonicalPath)
        try fm.removeItem(at: fgPath)
        try fm.createDirectory(at: fgPath, withIntermediateDirectories: true)
        let reconf = FSR4.apply(enabled: true, configuredRoot: fakeRoot.path, profile: "int8-lite", sharpness: 0.7, rcas: true)
        precondition(!reconf.errors.isEmpty, "FG directory collision must report an error")
        try fm.removeItem(at: fgPath)

        // Deselecting after fixing the FG path must succeed cleanly (no false digest mismatch).
        let applyOff = try FSR4.saveAndApplyBottleEntries(
            [], replacing: applyOn.snapshot, enabled: true, configuredRoot: fakeRoot.path,
            profile: "int8-lite", sharpness: 0.7, rcas: true
        )
        precondition(applyOff.result.errors.isEmpty, "apply deselect after FG recovery failed: \(applyOff.result.errorText)")
        let afterOff = try String(contentsOf: extConf, encoding: .utf8)
        precondition(afterOff == seed, "deselected external bottle redirect must be removed")
        precondition(!FSR4.hasManagedBottles(), "state.json must clear after successful cleanup")

        // Stripping both markers while leaving FSR 4 keys must fail closed and retain state ownership.
        let applyOn2 = try FSR4.saveAndApplyBottleEntries(
            [entry1], replacing: applyOff.snapshot, enabled: true, configuredRoot: fakeRoot.path,
            profile: "int8-lite", sharpness: 0.4, rcas: true
        )
        precondition(applyOn2.result.errors.isEmpty)
        let strippedMarkers = try String(contentsOf: extConf, encoding: .utf8)
            .replacingOccurrences(of: FSR4.blockBegin + "\n", with: "")
            .replacingOccurrences(of: FSR4.blockEnd + "\n", with: "")
        try strippedMarkers.write(to: extConf, atomically: true, encoding: .utf8)
        let disableStripped = FSR4.apply(enabled: false, configuredRoot: fakeRoot.path, profile: "int8-lite", sharpness: 0.4, rcas: true)
        precondition(!disableStripped.errors.isEmpty, "missing markers with remaining FSR4 keys must fail closed")
        precondition(FSR4.hasManagedBottles(), "state must keep ownership when markers were stripped with remaining keys")
        // Clean up the bottle and state for subsequent tests.
        try seed.write(to: extConf, atomically: true, encoding: .utf8)
        let cleanupFinal = try FSR4.saveAndApplyBottleEntries(
            [], replacing: applyOn2.snapshot, enabled: false, configuredRoot: fakeRoot.path,
            profile: "int8-lite", sharpness: 0.4, rcas: true
        )
        precondition(cleanupFinal.result.errors.isEmpty && !FSR4.hasManagedBottles())

        // Malformed AND zero-byte state.json must both fail closed in runtimeReady and hasManagedBottles.
        try Data("{corrupt".utf8).write(to: FSR4.stateFile)
        precondition(!FSR4.runtimeReady(root: fakeRoot), "malformed state.json must fail closed in runtimeReady")
        precondition(FSR4.hasManagedBottles(), "malformed state.json must fail closed in hasManagedBottles")
        try Data().write(to: FSR4.stateFile)
        precondition(!FSR4.runtimeReady(root: fakeRoot), "zero-byte state.json must fail closed in runtimeReady")
        precondition(FSR4.hasManagedBottles(), "zero-byte state.json must fail closed in hasManagedBottles")
        precondition(!FSR4.apply(enabled: false, configuredRoot: fakeRoot.path, profile: "int8-lite", sharpness: 0.4, rcas: true).errors.isEmpty,
                     "zero-byte state.json must fail closed in apply")
        try fm.removeItem(at: FSR4.stateFile)
        precondition(FSR4.runtimeReady(root: fakeRoot))

        // Interrupted A->B followed by failed B->C must normalize baseline to B so subsequent cleanup succeeds.
        let crashBottle = fsrTestDir.appendingPathComponent("CrashWindowBottle")
        try fm.createDirectory(at: crashBottle, withIntermediateDirectories: true)
        let crashConf = crashBottle.appendingPathComponent("cxbottle.conf")
        try seed.write(to: crashConf, atomically: true, encoding: .utf8)
        let crashEntry = FSR4.BottleEntry(path: crashBottle.canonicalPath, enabled: true, frameGen: FSR4.FrameGen.metalfx.rawValue)
        let snapA = try FSR4.bottleEntriesData()
        let onB = try FSR4.saveAndApplyBottleEntries(
            [crashEntry], replacing: snapA, enabled: true, configuredRoot: fakeRoot.path,
            profile: "int8-lite", sharpness: 0.5, rcas: true
        )
        precondition(onB.result.errors.isEmpty)
        let stateB = try FSR4.loadState()
        let hashB = stateB.managedBottles[crashBottle.canonicalPath]?.blockHash
        precondition(hashB != nil)
        // Simulate interrupted A->B where committed=A, pending=B, disk already has B, and backupsDir is blocked.
        let interruptedState = FSR4.PersistedState(
            managedBottles: [crashBottle.canonicalPath: FSR4.ManagedBottleState(blockHash: "aaaa", pendingBlockHash: hashB, pendingFGReset: false)],
            failedBuildRoots: [:]
        )
        try FileLock.atomicWrite(try JSONEncoder().encode(interruptedState), to: FSR4.stateFile)
        if fm.fileExists(atPath: FSR4.backupsDir.path) { try fm.removeItem(at: FSR4.backupsDir) }
        try Data("blocker".utf8).write(to: FSR4.backupsDir)
        let failedC = FSR4.apply(enabled: true, configuredRoot: fakeRoot.path, profile: "int8-lite", sharpness: 0.8, rcas: true)
        precondition(!failedC.errors.isEmpty, "blocked backupsDir must fail B->C")
        try fm.removeItem(at: FSR4.backupsDir)
        let recoverOff = try FSR4.saveAndApplyBottleEntries(
            [], replacing: onB.snapshot, enabled: true, configuredRoot: fakeRoot.path,
            profile: "int8-lite", sharpness: 0.8, rcas: true
        )
        precondition(recoverOff.result.errors.isEmpty, "cleanup after interrupted A->B and failed B->C must succeed: \(recoverOff.result.errorText)")
        precondition((try? String(contentsOf: crashConf, encoding: .utf8)) == seed)
        precondition(!FSR4.hasManagedBottles())

        // Provider discovery order: non-redirect lib64/apple_gptk shadows redirect lib/apple_gptk,
        // and a regular file (non-directory) at an earlier framework path is skipped like upstream Path.is_dir().
        let fakeCO = fsrTestDir.appendingPathComponent("FakeCrossOver.app")
        let libGptk = fakeCO.appendingPathComponent("Contents/SharedSupport/CrossOver/lib/apple_gptk/external")
        try fm.createDirectory(at: libGptk.appendingPathComponent("D3DMetal.framework"), withIntermediateDirectories: true)
        try Data("...D3DMETAL_FRAMEWORK_PATH...".utf8).write(to: libGptk.appendingPathComponent("libd3dshared.dylib"))
        precondition(FSR4.supportsRedirect(crossOverApp: fakeCO))
        let lib64Gptk = fakeCO.appendingPathComponent("Contents/SharedSupport/CrossOver/lib64/apple_gptk/external")
        try fm.createDirectory(at: lib64Gptk.appendingPathComponent("D3DMetal.framework"), withIntermediateDirectories: true)
        try Data("no-redirect-here".utf8).write(to: lib64Gptk.appendingPathComponent("libd3dshared.dylib"))
        precondition(!FSR4.supportsRedirect(crossOverApp: fakeCO), "upstream-preferred lib64 provider without redirect must fail check")

        let fakeCO2 = fsrTestDir.appendingPathComponent("FakeCrossOverNonDir.app")
        let nonDirFirst = fakeCO2.appendingPathComponent("Contents/SharedSupport/CrossOver/lib64/apple_gptk/external")
        try fm.createDirectory(at: nonDirFirst, withIntermediateDirectories: true)
        try Data("not-a-dir".utf8).write(to: nonDirFirst.appendingPathComponent("D3DMetal.framework"))
        try Data("...D3DMETAL_FRAMEWORK_PATH...".utf8).write(to: nonDirFirst.appendingPathComponent("libd3dshared.dylib"))
        let dirSecond = fakeCO2.appendingPathComponent("Contents/SharedSupport/CrossOver/lib64/apple_gptk3/external")
        try fm.createDirectory(at: dirSecond.appendingPathComponent("D3DMetal.framework"), withIntermediateDirectories: true)
        try Data("no-redirect".utf8).write(to: dirSecond.appendingPathComponent("libd3dshared.dylib"))
        precondition(!FSR4.supportsRedirect(crossOverApp: fakeCO2), "non-directory framework path must be skipped like upstream Path.is_dir()")

        // Explicit invalid root must NOT fall back to auto-detection.
        precondition(FSR4.resolvedRoot(configured: "/nonexistent/fsr4-path-\(UUID().uuidString)") == nil)

        // Live & last-run status parsing, FG status parsing, hook.log tail summary, and fsr4.log append
        let now: TimeInterval = 1_700_000_000
        let statusText = "t=1699999998\npid=1234\nactive=1\nreason=\nmodel=simd\npreset=drs\nvariant=fsr412_x\nrw=1280\nrh=720\nuw=2560\nuh=1440\nframe_ms=11.250\nencodes=420\nreplaced=420\nstubs=0\nfsr_version=4.1.2\nprofile=int8-lite\n"
        let parsed = FSR4.parseStatus(statusText, now: now)
        precondition(parsed != nil && parsed!.active && parsed!.isLive && parsed!.rw == 1280 && parsed!.uw == 2560
            && parsed!.encodes == 420 && parsed!.replaced == 420 && parsed!.fsrVersion == "4.1.2")
        precondition(parsed!.summary.contains("4.1.2") && parsed!.summary.contains("int8-lite")
            && parsed!.summary.contains("1280×720→2560×1440") && parsed!.summary.contains("420/420 frames replaced"))
        precondition(FSR4.parseStatus(statusText, now: now + 20) == nil)
        let lastRun = FSR4.parseStatus(statusText, now: now + 20, requireRecent: false)
        precondition(lastRun != nil && !lastRun!.isLive && lastRun!.summary.hasPrefix("Last run (")
            && lastRun!.summary.contains("420/420 frames replaced"))

        let fgText = "t=1699999998\npid=1234\nactive=1\nselected_mode=anr\nmultiplier=2\ngenerated=210\nencodes=420\nreason=\n"
        let fgParsed = FSR4.parseFGStatus(fgText)
        precondition(fgParsed != nil && fgParsed!.active && fgParsed!.generated == 210 && fgParsed!.summary == "ANR 2×: 210 generated")

        // hook.log bounded tail summary
        let hookLog = FSR4.hookLogFile(root: fakeRoot)
        try Data("[fsr4] loaded pid=1234\n[fsr4] t=1699999998 pid=1234 4.1.2 encoded call=420 backend=int8-simd cpuMs=0.31\n".utf8)
            .write(to: hookLog)
        let hookSummary = FSR4.recentHookSummary(root: fakeRoot)
        precondition(hookSummary.contains("encoded call=420"), "recentHookSummary must extract latest milestone")

        // fsr4.log append writes timestamped line
        FSR4.appendLog("FSR 4 test event")
        let logText = try String(contentsOf: FSR4.activityLogFile, encoding: .utf8)
        precondition(logText.contains("FSR 4 test event"))

        // Single-lock atomic inline setters must never deadlock InstallLock.
        let testGameDir = fsrTestDir.appendingPathComponent("LockTestGame")
        let testExe = testGameDir.appendingPathComponent("game.exe")
        let testEntry = LibraryEntry(
            profile: InstalledGame(appid: "9000000000000000099", name: "Test Game", executable: testExe),
            folder: testGameDir
        )
        let gmItem = GameMode.ExcludedGame(testEntry)
        try GameMode.setExcluded(gmItem, excluded: true)
        let gmAfterOn = try GameMode.excludedGames(in: GameMode.exclusionData())
        precondition(gmAfterOn.contains(where: { $0.id == gmItem.id }))
        try GameMode.setExcluded(gmItem, excluded: false)
        let gmAfterOff = try GameMode.excludedGames(in: GameMode.exclusionData())
        precondition(!gmAfterOff.contains(where: { $0.id == gmItem.id }))

        let bgItem = BackgroundLimit.ExcludedGame(testEntry)
        try BackgroundLimit.setExcluded(bgItem, excluded: true)
        let bgAfterOn = try BackgroundLimit.excludedGames(in: BackgroundLimit.exclusionData())
        precondition(bgAfterOn.contains(where: { $0.id == bgItem.id }))
        try BackgroundLimit.setExcluded(bgItem, excluded: false)
        let bgAfterOff = try BackgroundLimit.excludedGames(in: BackgroundLimit.exclusionData())
        precondition(!bgAfterOff.contains(where: { $0.id == bgItem.id }))

        try Fans.setSelected(testExe.canonicalPath, selected: true)
        let fansAfterOn = Fans.executablePaths(in: try Fans.selectionText())
        precondition(fansAfterOn.contains(testExe.canonicalPath))
        try Fans.setSelected(testExe.canonicalPath, selected: false)
        let fansAfterOff = Fans.executablePaths(in: try Fans.selectionText())
        precondition(!fansAfterOff.contains(testExe.canonicalPath))

        // Managed build stamp (fsr4-build.json) & transaction journal (.mgf-fsr4-transaction.json) tests.
        let stampedRoot = fsrTestDir.appendingPathComponent("stamped-root")
        try fm.createDirectory(at: stampedRoot.appendingPathComponent("dist/crossover/D3DMetal.framework/Versions/A"), withIntermediateDirectories: true)
        try fm.createDirectory(at: stampedRoot.appendingPathComponent("build"), withIntermediateDirectories: true)
        let fwBytes = Data("d3dmetal-bin".utf8)
        let hookBytes = Data("hook-bin".utf8)
        let helperBytes = Data([0x4D, 0x54, 0x4C, 0x42, 0x01])
        try fwBytes.write(to: FSR4.redirectFramework(root: stampedRoot))
        try hookBytes.write(to: FSR4.hookDylib(root: stampedRoot))
        try hookBytes.write(to: stampedRoot.appendingPathComponent("dist/crossover/libfsr4hook.dylib"))
        try helperBytes.write(to: stampedRoot.appendingPathComponent("build/anr_helpers_ui_v2.metallib"))

        // Legacy/unmanaged root (no stamp, no journal) stays ready.
        let legacyAssess = FSR4.assessRuntime(root: stampedRoot)
        precondition(legacyAssess.ready && legacyAssess.buildStamp == nil && legacyAssess.error == nil)

        // Valid stamp supersedes a stale failedBuildRoots entry for THAT root only.
        func hexSHA(_ d: Data) -> String {
            SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
        }
        let validStamp = FSR4.BuildStamp(
            schemaVersion: 1,
            commit: "0513b3926805d154a9e887b12997713015008b98",
            tag: "crossover-v4.3",
            describe: "crossover-v4.3",
            builtAt: "2026-12-03T12:00:00Z",
            crossOverApp: "/Applications/CrossOver Preview.app",
            testsPassed: true,
            artifactSHA256: [
                "dist/crossover/D3DMetal.framework/Versions/A/D3DMetal": hexSHA(fwBytes),
                "dist/crossover/D3DMetal.framework/Versions/A/libfsr4hook.dylib": hexSHA(hookBytes),
                "dist/crossover/libfsr4hook.dylib": hexSHA(hookBytes),
                "build/anr_helpers_ui_v2.metallib": hexSHA(helperBytes),
            ]
        )
        try JSONEncoder().encode(validStamp).write(to: FSR4.buildStampFile(root: stampedRoot))
        let staleState = FSR4.PersistedState(
            managedBottles: [:],
            failedBuildRoots: [
                stampedRoot.canonicalPath: "old failure",
                "/other/root": "still failed",
            ]
        )
        let verifiedAssess = FSR4.assessRuntime(root: stampedRoot, state: staleState)
        precondition(verifiedAssess.ready && verifiedAssess.error == nil && verifiedAssess.buildStamp?.displayLabel == "crossover-v4.3 (0513b3926805)")
        let otherAssess = FSR4.assessRuntime(root: URL(fileURLWithPath: "/other/root"), state: staleState)
        precondition(!otherAssess.ready && otherAssess.error != nil)

        // Commit-only describe formats as shortCommit alone.
        let commitOnlyStamp = FSR4.BuildStamp(
            schemaVersion: 1, commit: "0513b3926805d154a9e887b12997713015008b98",
            tag: nil, describe: "0513b3926805", builtAt: "2026-12-03T12:00:00Z",
            crossOverApp: "/Applications/CrossOver Preview.app", testsPassed: false,
            artifactSHA256: validStamp.artifactSHA256
        )
        precondition(commitOnlyStamp.displayLabel == "0513b3926805")

        // buildHook refuses in-place rebuild on a stamped root and directs user to build-fsr4.py.
        let hookRefusal = FSR4.buildHook(root: stampedRoot)
        precondition(hookRefusal != nil && hookRefusal!.contains("build-fsr4.py"))

        // Artifact hash mismatch fails closed.
        try Data("tampered".utf8).write(to: stampedRoot.appendingPathComponent("dist/crossover/libfsr4hook.dylib"))
        let mismatchAssess = FSR4.assessRuntime(root: stampedRoot, state: staleState)
        precondition(!mismatchAssess.ready && mismatchAssess.error != nil)
        try hookBytes.write(to: stampedRoot.appendingPathComponent("dist/crossover/libfsr4hook.dylib"))

        // Malformed stamp fails closed and still refuses buildHook.
        try Data("{bad json".utf8).write(to: FSR4.buildStampFile(root: stampedRoot))
        let malformedAssess = FSR4.assessRuntime(root: stampedRoot, state: staleState)
        precondition(!malformedAssess.ready && malformedAssess.error != nil)
        precondition(FSR4.buildHook(root: stampedRoot)?.contains("build-fsr4.py") == true)

        // Extant transaction journal fails closed even with a valid stamp.
        try JSONEncoder().encode(validStamp).write(to: FSR4.buildStampFile(root: stampedRoot))
        try Data("{}".utf8).write(to: FSR4.transactionJournalFile(root: stampedRoot))
        let journalAssess = FSR4.assessRuntime(root: stampedRoot, state: staleState)
        precondition(!journalAssess.ready && journalAssess.error != nil)
        try fm.removeItem(at: FSR4.transactionJournalFile(root: stampedRoot))
        precondition(FSR4.assessRuntime(root: stampedRoot, state: staleState).ready)
    }

    static func run(root: URL) throws {
        checkGameModeAndAWDL()
        checkPadBattery()
        checkBackgroundLimit()
        try checkFSR4(root: root)
        let fm = FileManager.default
        let dir = root.appendingPathComponent("core-utils")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        // 1. KeyValueParser
        let acf = """
        "AppState"
        {
            "appid"        "12345"
            "installdir"   "My Game"
            "installdir"   "DuplicateShouldBeIgnored"
            "StateFlags"   "4"
        }
        """
        let dict = KeyValueParser.dictionary(in: acf, lowercaseKeys: true)
        precondition(dict["appid"] == "12345" && dict["installdir"] == "My Game" && dict["stateflags"] == "4",
                     "KeyValueParser.dictionary must preserve first key")
        precondition(KeyValueParser.firstValue(forKey: "StateFlags", in: acf) == "4")

        let vdf = """
        "libraryfolders"
        {
            "0"
            {
                "path"    "/tmp/SteamA"
            }
            "1"
            {
                "path"    "C:\\\\SteamB"
            }
        }
        """
        let vdfPaths = KeyValueParser.allValues(forKey: "path", in: vdf)
        precondition(vdfPaths == ["/tmp/SteamA", "C:\\\\SteamB"])

        // 2. FNV1a
        precondition(FNV1a.hash64("abc") == FNV1a.hash64("abc"))
        precondition(FNV1a.hash64("abc") != FNV1a.hash64("abd"))

        // 3. POSIXIO
        let reg = dir.appendingPathComponent("regular.txt")
        let link = dir.appendingPathComponent("symlink.txt")
        try Data("hello".utf8).write(to: reg)
        try fm.createSymbolicLink(at: link, withDestinationURL: reg)
        precondition(POSIXIO.readRegularFileNoFollow(reg) == Data("hello".utf8))
        precondition(POSIXIO.readRegularFileNoFollow(link) == nil, "O_NOFOLLOW must reject symlinks")
        precondition(POSIXIO.readRegularFileNoFollow(reg, maxBytes: 2) == nil, "maxBytes must reject oversized files")
        let missing = dir.appendingPathComponent("does-not-exist.txt")
        let missingData = try POSIXIO.readRegularFileNoFollowThrowing(missing)
        precondition(missingData == nil, "missing file must return nil")
        var symlinkThrew = false
        do { _ = try POSIXIO.readRegularFileNoFollowThrowing(link) } catch { symlinkThrew = true }
        precondition(symlinkThrew, "throwing read must reject symlinks")

        // 4. ProcessRunner sysctl and runningCommands
        precondition(!ProcessRunner.sysctlString("hw.model").isEmpty, "hw.model must be readable via sysctlbyname")
        precondition(!(ProcessRunner.runningCommands() ?? "").isEmpty, "runningCommands must return process list")

        // 5. Paths.temporary matches GameMode.temporary
        precondition(Paths.temporary.path == GameMode.temporary.path)

        // 6. Report.scrub strips home, user, and serial
        let scrubbed = Report.scrub("path \(Paths.home.path)/foo")
        precondition(!scrubbed.contains(Paths.home.path) && scrubbed.contains("~/foo"))

        // 7. Libraries.ScanContext consistency with uncached calls
        let ctx = Libraries.ScanContext()
        let folder = root.appendingPathComponent("Bottles/With spaces/drive_c/My Game")
        precondition(Libraries.prefixes(for: folder, context: ctx) == Libraries.prefixes(for: folder))
        let entry = LibraryEntry(profile: InstalledGame(appid: "9000000000000000001", name: "Test"), folder: folder)
        precondition(entry.id == "9000000000000000001|" + folder.canonicalPath)

        // 8. AWDL process-based suppression (ignores idle Steam & Wine daemons, respects exclusions)
        let idleSnapshot = """
        /Applications/Steam.app/Contents/MacOS/steam_osx
        /Users/me/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/Frameworks/steamwebhelper
        /Users/me/Library/Application Support/notproton/runners/crossover-27/CrossOver/bin/wineserver
        C:\\windows\\system32\\services.exe
        """
        precondition(AWDL.activeGameExecutable(excluded: [], processSnapshot: idleSnapshot) == nil,
                     "Idle Steam and Wine daemons must not trigger AWDL suppression")
        let activeSnapshot = idleSnapshot + "\n/Users/me/Library/Application Support/notproton/runners/crossover-27/CrossOver/bin/wine64-preloader C:\\Program Files\\Game\\CyberGame.exe\n"
        precondition(AWDL.activeGameExecutable(excluded: [], processSnapshot: activeSnapshot) == "CyberGame.exe")
        precondition(AWDL.activeGameExecutable(excluded: ["cybergame.exe"], processSnapshot: activeSnapshot) == nil)
        let reqOn = AWDL.suppressionRequest(enabled: true, inGameModeOnly: true, onGameProcess: true,
                                            excludedGames: [], processSnapshot: activeSnapshot) { .off }
        precondition(reqOn.suppress && reqOn.reason.contains("CyberGame.exe"))
        let reqOff = AWDL.suppressionRequest(enabled: true, inGameModeOnly: true, onGameProcess: true,
                                             excludedGames: [], processSnapshot: idleSnapshot) { .off }
        precondition(!reqOff.suppress)

        // 9. CrossOverPlugins cxbottle.conf block rendering & cleanup
        let baseConf = "[EnvironmentVariables]\n\"D3DM_ENABLE_METALFX\" = \"1\"\n"
        var cfg = CrossOverPlugins.BottleConfig()
        cfg.rayTracingOff = true
        cfg.frameRateCap = 60
        cfg.cpuCores = 8
        let rendered = CrossOverPlugins.renderBottleConfig(baseConf, config: cfg)
        precondition(rendered.changed)
        precondition(rendered.text.contains("\"D3DM_SUPPORT_DXR\" = \"0\""))
        precondition(rendered.text.contains("\"D3DM_MAX_FPS\" = \"60\""))
        precondition(rendered.text.contains("\"WINENCPU\" = \"8\""))
        precondition(rendered.text.contains("\"D3DM_ENABLE_METALFX\" = \"1\""))
        let cleared = CrossOverPlugins.renderBottleConfig(rendered.text, config: CrossOverPlugins.BottleConfig())
        precondition(cleared.changed && !cleared.text.contains("D3DM_SUPPORT_DXR") && cleared.text.contains("D3DM_ENABLE_METALFX"))

        print("CoreUtilitiesTests passed.")
    }
}
