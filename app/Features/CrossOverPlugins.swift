// Native CrossOver bottle plugin host & codec manager.
//
// Brings NotProton's macOS plugins (Engine fixes, DualSense controls, D3DMetal freeze/notifier,
// Red Dead Online TCP noopt, Shader cache lock, Rosetta pipeline cache), Opus/VP8/VP9 GStreamer
// codecs, and performance env vars (Ray tracing off, Frame rate cap, CPU cores) directly to
// standalone CrossOver bottles via `libmgf-plugin-host.dylib` + `cxbottle.conf` — no NotProton
// and no Steam required. Works automatically when games are launched from Arcane or CrossOver.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum CrossOverPlugins {
    static let blockBegin = "; MacGameFix CrossOver plugins begin"
    static let blockEnd = "; MacGameFix CrossOver plugins end"

    static var rootDir: URL { Paths.support.appendingPathComponent("crossover-plugins") }
    static var codecsDir: URL { rootDir.appendingPathComponent("codecs") }
    static var hostDylib: URL { rootDir.appendingPathComponent("libmgf-plugin-host.dylib") }
    static var logFile: URL { Paths.support.appendingPathComponent("crossover-plugins.log") }
    static var configFile: URL { Paths.support.appendingPathComponent("crossover-plugins.json") }
    static var bundledHost: URL? { Bundle.main.resourceURL?.appendingPathComponent("plugin-host/libmgf-plugin-host.dylib") }

    enum Plugin: String, CaseIterable, Identifiable, Codable, Sendable {
        case engineFixes = "mgf-engine.dylib"
        case dualSenseControls = "mgf-controls.dylib"
        case d3dmetalFreeze = "d3dmetal-freeze.dylib"
        case d3dmetalNotifier = "d3dmetal-notifier.dylib"
        case tcpNoOpt = "tcp-noopt.dylib"
        case shaderLock = "mgf-shaders.dylib"
        case rosettaPipelineCache = "notproton-rosetta-pipeline-cache.dylib"

        var id: String { rawValue }
        var filename: String { rawValue }

        var title: String {
            switch self {
            case .engineFixes: return "Engine fixes (in-memory)"
            case .dualSenseControls: return "DualSense controllers (in-memory)"
            case .d3dmetalFreeze: return "D3DMetal freeze fix"
            case .d3dmetalNotifier: return "D3DMetal video crash fix"
            case .tcpNoOpt: return "Red Dead Online TCP fix"
            case .shaderLock: return "Shader cache lock"
            case .rosettaPipelineCache: return "Rosetta pipeline cache"
            }
        }

        var summary: String {
            switch self {
            case .engineFixes:
                return "Rosetta CPU compatibility, timers, direct syscalls, dualstack IPv4, low allocations, and package family fixes without modifying CrossOver.app."
            case .dualSenseControls:
                return "Haptics, adaptive triggers, Bluetooth, and XInput rumble injected in memory without modifying CrossOver.app."
            case .d3dmetalFreeze:
                return "Prevents D3DMetal QueryVideoMemoryInfo freezes on multi-node queries."
            case .d3dmetalNotifier:
                return "Provides ID3DDestructionNotifier on D3DMetal versions that lack it to stop video crashes."
            case .tcpNoOpt:
                return "Disables TCP options on outbound connections for Red Dead Online compatibility."
            case .shaderLock:
                return "Serializes compiled shader cache writes so games do not recompile shaders on launch."
            case .rosettaPipelineCache:
                return "Persists Rosetta pipeline cache across launches (Phantom Blade Zero, Ori)."
            }
        }
    }

    struct BottleConfig: Codable, Equatable, Sendable {
        var enabledPlugins: [String] = []
        var gstCodecs: Bool = false
        var rayTracingOff: Bool = false
        /// 0 = uncapped
        var frameRateCap: Int = 0
        /// 0 = all cores
        var cpuCores: Int = 0

        var hasAnyPlugin: Bool { !enabledPlugins.isEmpty }
        var hasAnyOption: Bool { hasAnyPlugin || gstCodecs || rayTracingOff || frameRateCap > 0 || cpuCores > 0 }
    }

    struct Store: Codable, Equatable, Sendable {
        /// Keyed by canonical bottle path, or "*" for default applied to all bottles.
        var bottles: [String: BottleConfig] = [:]
    }

    static let fpsChoices = [0, 30, 40, 48, 60, 72, 90, 120, 144]

    static var cpuCoreChoices: [Int] {
        let total = max(1, ProcessInfo.processInfo.processorCount)
        var out = [0]
        for c in [4, 6, 8, 10, 12, 14, 16] where c < total { out.append(c) }
        return out
    }

    // MARK: - Persistence

    static func loadStore() -> Store {
        guard let data = POSIXIO.readRegularFileNoFollow(configFile, maxBytes: 1_048_576),
              let store = try? JSONDecoder().decode(Store.self, from: data) else {
            return Store()
        }
        return store
    }

    static func saveStore(_ store: Store) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileLock.atomicWrite(encoder.encode(store), to: configFile)
    }

    static func config(for bottle: URL, in store: Store? = nil) -> BottleConfig {
        let s = store ?? loadStore()
        return s.bottles[bottle.canonicalPath] ?? BottleConfig()
    }

    // MARK: - Staging binaries & codecs

    static func stageBinaries(catalog: URL = Catalog.active(.fixes).dir) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: rootDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: codecsDir, withIntermediateDirectories: true)

        if let srcHost = bundledHost, fm.fileExists(atPath: srcHost.path) {
            try copyIfChanged(from: srcHost, to: hostDylib)
        }

        for plugin in Plugin.allCases {
            let src = catalog.appendingPathComponent(plugin.filename)
            if fm.fileExists(atPath: src.path) {
                try copyIfChanged(from: src, to: rootDir.appendingPathComponent(plugin.filename))
            }
        }

        for codec in ["libgstopus.dylib", "libgstvpx.dylib", "libgstlibav.dylib"] {
            let src = catalog.appendingPathComponent(codec)
            if fm.fileExists(atPath: src.path) {
                try copyIfChanged(from: src, to: codecsDir.appendingPathComponent(codec))
            }
        }
    }

    private static func copyIfChanged(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        let srcData = try Data(contentsOf: src)
        if let dstData = try? Data(contentsOf: dst), dstData == srcData { return }
        try FileLock.atomicWrite(srcData, to: dst)
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dst.path)
    }

    /// Returns the plugin host dylib path if this bottle has any `.dylib` plugin enabled and staged.
    static func activeHostDylibPath(for bottle: URL, store: Store? = nil) -> String? {
        let cfg = config(for: bottle, in: store)
        guard cfg.hasAnyPlugin, FileManager.default.fileExists(atPath: hostDylib.path) else { return nil }
        return hostDylib.path
    }

    // MARK: - cxbottle.conf block management

    static func renderBottleConfig(_ original: String, config: BottleConfig) -> (text: String, changed: Bool) {
        let hadCRLF = original.contains("\r\n")
        let newline = (hadCRLF && !original.replacingOccurrences(of: "\r\n", with: "").contains("\n")) ? "\r\n" : "\n"
        var lines = original.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        // Strip any existing managed block.
        if let start = lines.firstIndex(of: blockBegin),
           let end = lines[start...].firstIndex(of: blockEnd) {
            lines.removeSubrange(start...end)
        }

        var entries: [String] = []
        let activeDylibs = Plugin.allCases
            .filter { config.enabledPlugins.contains($0.id) }
            .map { rootDir.appendingPathComponent($0.filename).path }
            .filter { FileManager.default.fileExists(atPath: $0) }

        if !activeDylibs.isEmpty, FileManager.default.fileExists(atPath: hostDylib.path) {
            entries.append("\"DYLD_INSERT_LIBRARIES\" = \"\(hostDylib.path)\"")
            entries.append("\"MGF_PLUGINS\" = \"\(activeDylibs.joined(separator: ":"))\"")
            entries.append("\"MGF_PLUGIN_LOG\" = \"\(logFile.path)\"")
        }
        if config.gstCodecs && FileManager.default.fileExists(atPath: codecsDir.path) {
            entries.append("\"GST_PLUGIN_PATH\" = \"\(codecsDir.path)\"")
        }
        if config.rayTracingOff {
            entries.append("\"D3DM_SUPPORT_DXR\" = \"0\"")
        }
        if config.frameRateCap > 0 {
            entries.append("\"D3DM_MAX_FPS\" = \"\(config.frameRateCap)\"")
        }
        if config.cpuCores > 0 {
            entries.append("\"WINENCPU\" = \"\(config.cpuCores)\"")
        }

        if !entries.isEmpty {
            let block = [blockBegin] + entries + [blockEnd]
            var envHeader: Int?
            for (i, line) in lines.enumerated() {
                let t = line.trimmingCharacters(in: .whitespaces).lowercased()
                if t == "[environmentvariables]" { envHeader = i; break }
            }
            if let header = envHeader {
                lines.insert(contentsOf: block, at: header + 1)
            } else {
                if lines.last == "" { lines.removeLast() }
                lines += ["", "[EnvironmentVariables]"] + block + [""]
            }
        }

        let updated = lines.joined(separator: newline)
        return (updated, updated != original)
    }

    @discardableResult
    static func apply(to bottle: URL, config: BottleConfig, catalog: URL = Catalog.active(.fixes).dir) -> String {
        do {
            try stageBinaries(catalog: catalog)
            var store = loadStore()
            if config.hasAnyOption {
                store.bottles[bottle.canonicalPath] = config
            } else {
                store.bottles.removeValue(forKey: bottle.canonicalPath)
            }
            try saveStore(store)

            let confURL = bottle.appendingPathComponent("cxbottle.conf")
            let original = (try? String(contentsOf: confURL, encoding: .utf8)) ?? ""
            let (updated, changed) = renderBottleConfig(original, config: config)
            if changed {
                try FileLock.atomicWrite(Data(updated.utf8), to: confURL)
            }
            let count = config.enabledPlugins.count + (config.gstCodecs ? 1 : 0) + (config.rayTracingOff ? 1 : 0)
                + (config.frameRateCap > 0 ? 1 : 0) + (config.cpuCores > 0 ? 1 : 0)
            return count > 0
                ? "Applied \(count) CrossOver plugin/option(s) to \(bottle.lastPathComponent)."
                : "Cleared CrossOver plugins for \(bottle.lastPathComponent)."
        } catch {
            return "Could not update \(bottle.lastPathComponent): \(error.localizedDescription)"
        }
    }

    static func applyToAllBottles(config: BottleConfig, catalog: URL = Catalog.active(.fixes).dir) -> String {
        let bottles = Libraries.bottles()
        guard !bottles.isEmpty else { return "No CrossOver bottles found." }
        for bottle in bottles {
            _ = apply(to: bottle, config: config, catalog: catalog)
        }
        return "Applied CrossOver plugin settings to \(bottles.count) bottle(s)."
    }

    static func lastLogLines(maxLines: Int = 8) -> [String] {
        guard let text = try? String(contentsOf: logFile, encoding: .utf8) else { return [] }
        return Array(text.split(separator: "\n").suffix(maxLines).map(String.init))
    }
}
