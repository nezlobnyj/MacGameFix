// Local FSR 4 consolidation for CrossOver D3DMetal bottles.
//
// Points directly at a local `fsr4-native-macos` checkout/installation (no
// redistribution), stages redirected D3DMetal via `D3DMETAL_FRAMEWORK_PATH`,
// manages per-bottle SR + optional ANR frame generation in `cxbottle.conf`,
// and writes live `panel.conf` / `fg-settings.conf` files so sharpness,
// profile, and FG mode update in-game without running FSR4 Panel.app.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Darwin
import Foundation

enum FSR4 {
    static let blockBegin = "; MacGameFix FSR 4 begin"
    static let blockEnd = "; MacGameFix FSR 4 end"
    static let upstreamMarker = ";; fsr4-mac"

    /// Exact set of keys MacGameFix itself may emit inside its managed block.
    static let ownedBlockKeys: Set<String> = [
        "D3DMETAL_FRAMEWORK_PATH", "FSR4_ROOT", "FSR4_REPLACE", "FSR4_VERSION",
        "FSR4_PROFILE", "FSR4_SHARPNESS", "FSR4_RCAS", "FSR4_FG",
        "FSR4_FG_SETTINGS", "FSR4_HOOK_LOG", "FSR4_ANR_RUNTIME", "D3DM_ENABLE_METALFX",
    ]

    /// Keys MacGameFix always writes in every managed block (must appear exactly once).
    static let requiredOwnedKeys: Set<String> = [
        "D3DMETAL_FRAMEWORK_PATH", "FSR4_ROOT", "FSR4_REPLACE", "FSR4_VERSION",
        "FSR4_PROFILE", "FSR4_SHARPNESS", "FSR4_RCAS", "FSR4_FG",
        "FSR4_FG_SETTINGS", "FSR4_HOOK_LOG",
    ]

    /// Any external FSR 4 / D3DMetal redirect key outside MacGameFix's block causes fail-closed refusal.
    static let conflictKeys: Set<String> = [
        "D3DMETAL_FRAMEWORK_PATH", "FSR4_HOOK_LOG", "FSR4_ROOT", "FSR4_REPLACE",
        "FSR4_PANEL", "FSR4_VERSION", "FSR4_PROFILE", "FSR4_FRAMEWORK",
        "FSR4_NETAL_RUNTIME", "FSR4_FG", "FSR4_FG_SETTINGS", "FSR4_ANR_RUNTIME",
        "FSR4_SHARPNESS", "FSR4_RCAS", "FSR4_SETTINGS",
    ]

    enum Profile: String, CaseIterable, Identifiable, Sendable {
        case int8Lite = "int8-lite"
        case int8LitePixfix = "int8-lite-pixfix"
        case exactFast = "exact-fast"
        case lossy2 = "lossy2"

        var id: String { rawValue }
        var label: String {
            switch self {
            case .int8Lite: return "FSR 4.1.2 Lite"
            case .int8LitePixfix: return "FSR 4.1.2 Lite (PixFix)"
            case .exactFast: return "FSR 4.1.2 Exact"
            case .lossy2: return "FSR 4.1.2 Lossy"
            }
        }
    }

    enum FrameGen: String, CaseIterable, Identifiable, Sendable {
        case metalfx = "metalfx"
        case anr = "anr"
        case anr3x = "anr3x"

        var id: String { rawValue }
        var label: String {
            switch self {
            case .metalfx: return "Off (MetalFX)"
            case .anr: return "ANR 2×"
            case .anr3x: return "ANR 3×"
            }
        }
    }

    struct BottleEntry: Codable, Identifiable, Hashable, Sendable {
        var path: String
        var enabled: Bool
        var frameGen: String = FrameGen.metalfx.rawValue

        var id: String { path }
        var name: String { URL(fileURLWithPath: path).lastPathComponent }
        var fgMode: FrameGen { FrameGen(rawValue: frameGen) ?? .metalfx }
    }

    /// Persisted reconciliation & ownership state so deselected/external bottles
    /// are never orphaned, modified blocks are detected by digest, and failed
    /// live FG resets or hook builds stay tracked until resolved.
    struct ManagedBottleState: Codable, Equatable, Sendable {
        var blockHash: String?
        var pendingBlockHash: String?
        var pendingFGReset: Bool

        var allowedHashes: Set<String> {
            var set = Set<String>()
            if let blockHash { set.insert(blockHash) }
            if let pendingBlockHash { set.insert(pendingBlockHash) }
            return set
        }
    }

    struct PersistedState: Codable, Equatable, Sendable {
        var managedBottles: [String: ManagedBottleState] = [:]
        var failedBuildRoots: [String: String] = [:]
    }

    struct LiveStatus: Equatable, Sendable {
        let active: Bool
        let reason: String
        let profile: String
        let preset: String
        let fsrVersion: String
        let rw: Int
        let rh: Int
        let uw: Int
        let uh: Int
        let frameMs: Double
        let encodes: Int
        let replaced: Int
        let stubs: Int
        let pid: Int32
        let timestamp: TimeInterval
        let isLive: Bool
        let processAlive: Bool

        private static let timeFormatter: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "HH:mm:ss"
            return f
        }()

        var summary: String {
            let ver = fsrVersion.isEmpty ? "FSR 4" : "FSR \(fsrVersion)"
            let prof = profile.isEmpty ? "" : " \(profile)"
            let p = preset.isEmpty ? "" : " (\(preset))"
            let res = rw > 0 && uw > 0 ? " \(rw)×\(rh)→\(uw)×\(uh)" : ""
            let frames = encodes > 0 ? ", \(replaced)/\(encodes) frames replaced" : ""
            let ms = frameMs > 0 ? String(format: ", %.1f ms", frameMs) : ""
            if isLive {
                if active {
                    return "Live (root-wide, PID \(pid)): \(ver)\(prof)\(p)\(res)\(frames)\(ms)"
                }
                let why = reason.isEmpty ? "idle" : reason
                return "Hook loaded (PID \(pid)): \(why)"
            }
            if processAlive {
                let ts = Self.timeFormatter.string(from: Date(timeIntervalSince1970: timestamp))
                return "Hook loaded (PID \(pid), last update \(ts)): \(ver)\(prof)\(res)\(frames)"
            }
            let ts = Self.timeFormatter.string(from: Date(timeIntervalSince1970: timestamp))
            if active || replaced > 0 {
                return "Last run (\(ts), PID \(pid)): \(ver)\(prof)\(res)\(frames)\(ms)"
            }
            let why = reason.isEmpty ? "no frames replaced" : reason
            return "Last run (\(ts), PID \(pid)): hook loaded (\(why))"
        }
    }

    struct FGStatus: Equatable, Sendable {
        let active: Bool
        let selectedMode: String
        let multiplier: Int
        let generated: Int
        let encodes: Int
        let reason: String
        let pid: Int32
        let timestamp: TimeInterval

        var summary: String {
            guard !selectedMode.isEmpty, selectedMode != "metalfx" else { return "" }
            let label = multiplier >= 3 ? "ANR 3×" : "ANR 2×"
            if active || generated > 0 {
                return "\(label): \(generated) generated"
            }
            return reason.isEmpty ? "\(label): idle" : "\(label): \(reason)"
        }
    }

    struct BuildStamp: Codable, Equatable, Sendable {
        let schemaVersion: Int
        let commit: String
        let tag: String?
        let describe: String
        let builtAt: String
        let crossOverApp: String
        let testsPassed: Bool
        let artifactSHA256: [String: String]

        var shortCommit: String { String(commit.prefix(12)) }

        var displayLabel: String {
            if describe == commit || describe == shortCommit || commit.hasPrefix(describe) {
                return shortCommit
            }
            return "\(describe) (\(shortCommit))"
        }
    }

    enum ManagedBuildState: Equatable, Sendable {
        case unmanaged
        case verified(BuildStamp)
        case invalid(String)
    }

    struct RuntimeAssessment: Equatable, Sendable {
        let ready: Bool
        let buildStamp: BuildStamp?
        let error: String?
    }

    static let stampArtifactKeys: [String] = [
        "dist/crossover/D3DMetal.framework/Versions/A/D3DMetal",
        "dist/crossover/D3DMetal.framework/Versions/A/libfsr4hook.dylib",
        "dist/crossover/libfsr4hook.dylib",
        "build/anr_helpers_ui_v2.metallib",
    ]

    struct ApplyResult: Equatable, Sendable {
        let summary: String
        let errors: [String]
        var errorText: String { errors.joined(separator: "\n") }
    }

    struct Failure: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: - Upstream ANR Manifest Pins (tools/anr/manifest.py)

    private static let anrV1Checkpoint = "e09deb7012c96c172e49e72eb0b747b4611a8b6e3f14e5f5563189c580772ac1"
    private static let anrV1Weights = "af6c2f200ddb7baeaf4d82b5515af6f077f67896b2a9d26163ef6ea23975acb5"
    private static let anrV1KernelPack = "aeb6f568a241a63daf804a213de9c17dad2bdd7f7e79779f3002a9a3e1493767"
    private static let anrV1Sizes: [(Int, Int)] = [(1920, 1080), (2560, 1440), (3840, 2160)]

    private static let anrV2Checkpoints: [String: String] = [
        "packed": "b7481951e4f54e4f2d534ec41c8f3d8e721f4fd22839d2ba2bd236cbd28bea64",
        "dp4a": "bef1b3e76649887e6cb36f178a3011752d51b4e868f22e70f7c4a5a8d62408f4",
    ]
    private static let anrV2KernelsHash = "15b864a39495d8d9a0a92cb3799928055e6b9e5d1ad4136233f818570a2d2876"
    private static let anrV2KernelsPortableHash = "d41b9a87806d8529f18c898a83c4e4a83e720b3e1cafbece7daf06175fa622a2"
    private static let anrV2Weights: [String: [String: String]] = [
        "packed": ["pq10": "781148c820e87ac6", "srgb8": "15e6cbe88e0d5633", "scrgb16": "5627f40cadb51a34"],
        "dp4a": ["pq10": "10c219f7fc7fdf4a", "srgb8": "6c1d6d46d8db2f71", "scrgb16": "02921ad73599d27f"],
    ]
    private static let anrMaxAssetBytes = 32 * 1024 * 1024

    // MARK: - Paths & Discovery

    static var supportDir: URL { Paths.support.appendingPathComponent("fsr4") }
    static var bottlesFile: URL { supportDir.appendingPathComponent("bottles.json") }
    static var stateFile: URL { supportDir.appendingPathComponent("state.json") }
    static var activityLogFile: URL { supportDir.appendingPathComponent("fsr4.log") }
    static var fgDir: URL { supportDir.appendingPathComponent("fg") }
    static var backupsDir: URL { supportDir.appendingPathComponent("backups") }

    /// Resolves the FSR 4 root. When `configured` is non-empty, validates ONLY
    /// that explicit path (never silently falling back to auto-detection).
    static func resolvedRoot(configured: String) -> URL? {
        let fm = FileManager.default
        let trimmed = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates: [URL]
        if !trimmed.isEmpty {
            candidates = [URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath)]
        } else {
            candidates = [
                Paths.home.appendingPathComponent("Library/Application Support/fsr4-native-macos"),
                Paths.home.appendingPathComponent("Developer/fsr4-native-macos"),
            ]
        }
        for candidate in candidates {
            let script = candidate.appendingPathComponent("tools/crossover/crossover_fsr4.py")
            let fw = redirectFramework(root: candidate)
            if fm.fileExists(atPath: fw.path) || fm.fileExists(atPath: script.path) {
                return candidate.canonicalURL
            }
        }
        return nil
    }

    static func redirectFramework(root: URL) -> URL {
        root.appendingPathComponent("dist/crossover/D3DMetal.framework/Versions/A/D3DMetal")
    }

    static func hookDylib(root: URL) -> URL {
        root.appendingPathComponent("dist/crossover/D3DMetal.framework/Versions/A/libfsr4hook.dylib")
    }

    static func panelConfigFile(root: URL) -> URL {
        root.appendingPathComponent("dist/crossover/panel.conf")
    }

    static func statusFile(root: URL) -> URL {
        root.appendingPathComponent("dist/crossover/status.conf")
    }

    static func fgStatusFile(root: URL) -> URL {
        root.appendingPathComponent("dist/crossover/fg-status.conf")
    }

    static func hookLogFile(root: URL) -> URL {
        root.appendingPathComponent("dist/crossover/hook.log")
    }

    static func installerScript(root: URL) -> URL {
        root.appendingPathComponent("tools/crossover/crossover_fsr4.py")
    }

    static func lossy2WeightsFile(root: URL) -> URL {
        root.appendingPathComponent("build/fsr411_lossy2/weights_lossy2.npz")
    }

    static func buildStampFile(root: URL) -> URL {
        root.appendingPathComponent("fsr4-build.json")
    }

    static func transactionJournalFile(root: URL) -> URL {
        root.appendingPathComponent(".mgf-fsr4-transaction.json")
    }

    // MARK: - Low-Level Safe File Helpers

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isRegularNonSymlinkFile(_ url: URL, minBytes: Int = 1) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG && st.st_size >= Int64(minBytes)
    }

    private static func isDirectoryNonSymlink(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    /// Reads a regular non-symlink file up to `maxBytes`. Returns `nil` ONLY when
    /// `ENOENT` (missing); returns `Data()` for an existing zero-byte regular file,
    /// and throws `Failure` on symlink, non-regular file, permission failure, or
    /// oversized content.
    static func readRegularOrMissing(_ url: URL, maxBytes: Int, label: String) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            if errno == ENOENT { return nil }
            if errno == ELOOP {
                throw Failure(message: "\(label) must not be a symbolic link.")
            }
            throw Failure(message: "Could not read \(label): \(String(cString: strerror(errno))).")
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw Failure(message: "\(label) is not a regular file.")
        }
        guard st.st_size <= Int64(maxBytes) else {
            throw Failure(message: "\(label) exceeds the \(maxBytes) byte limit.")
        }
        var data = Data()
        data.reserveCapacity(Int(st.st_size))
        var buf = [UInt8](repeating: 0, count: 16_384)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                throw Failure(message: "Could not read \(label): \(String(cString: strerror(errno))).")
            }
            if n == 0 { break }
            data.append(buf, count: n)
            if data.count > maxBytes {
                throw Failure(message: "\(label) exceeds the \(maxBytes) byte limit.")
            }
        }
        return data
    }

    // MARK: - ANR Runtime Validation (matches tools/anr/manifest.py)

    /// Returns a validated local ANR runtime directory only when both the compiled
    /// `build/anr_helpers_ui_v2.metallib` (regular non-symlink MTLB binary) and an
    /// upstream-verified ANR runtime (v2 B20, v1 B14, or legacy per-resolution root)
    /// are present.
    static func anrRuntime(root: URL) -> URL? {
        let helper = root.appendingPathComponent("build/anr_helpers_ui_v2.metallib")
        guard isValidMetallib(helper) else { return nil }

        let preferred = root.appendingPathComponent("build/anr_runtime_v20")
        if validateANRRuntime(preferred) { return preferred.canonicalURL }

        let buildDir = root.appendingPathComponent("build")
        guard let entries = try? FileManager.default.contentsOfDirectory(at: buildDir, includingPropertiesForKeys: nil) else {
            return nil
        }
        return entries
            .filter { $0.lastPathComponent.hasPrefix("anr_runtime") && validateANRRuntime($0) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .first?.canonicalURL
    }

    private static func isValidMetallib(_ url: URL) -> Bool {
        guard isRegularNonSymlinkFile(url, minBytes: 4) else { return false }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var magic = [UInt8](repeating: 0, count: 4)
        let n = read(fd, &magic, 4)
        return n == 4 && magic == [0x4D, 0x54, 0x4C, 0x42] // "MTLB"
    }

    static func validateANRRuntime(_ directory: URL) -> Bool {
        guard isDirectoryNonSymlink(directory) else { return false }
        let directManifest = directory.appendingPathComponent("manifest.json")
        if FileManager.default.fileExists(atPath: directManifest.path) {
            return validateSingleANRRuntime(directory) != nil
        }
        // Legacy per-resolution layout: 1920x1080, 2560x1440, 3840x2160.
        var found = false
        for (w, h) in anrV1Sizes {
            let profileDir = directory.appendingPathComponent("\(w)x\(h)")
            if FileManager.default.fileExists(atPath: profileDir.path) {
                guard let dims = validateSingleANRRuntime(profileDir), dims == (w, h) else {
                    return false
                }
                found = true
            }
        }
        return found
    }

    /// Validates a single ANR runtime directory containing `manifest.json`.
    /// Returns `(width, height)` for v1 runtimes, `(0, 0)` for dynamic v2 runtimes, or `nil` if invalid.
    private static func validateSingleANRRuntime(_ root: URL) -> (Int, Int)? {
        guard isDirectoryNonSymlink(root) else { return nil }
        let manifestURL = root.appendingPathComponent("manifest.json")
        guard let manifestData = (try? readRegularOrMissing(manifestURL, maxBytes: anrMaxAssetBytes, label: "manifest.json")) ?? nil,
              !manifestData.isEmpty,
              let data = (try? JSONSerialization.jsonObject(with: manifestData)) as? [String: Any],
              let schema = data["schema"] as? String else { return nil }

        if schema == "fsr4_anr_runtime_v2" {
            return validateANRV2(root: root, data: data) ? (0, 0) : nil
        }
        guard schema == "fsr4_anr_runtime_v1",
              (data["checkpoint_id"] as? String) == anrV1Checkpoint,
              let width = data["width"] as? Int,
              let height = data["height"] as? Int,
              anrV1Sizes.contains(where: { $0 == (width, height) }) else { return nil }
        let backend = (data["backend"] as? String) ?? "native"
        guard backend == "native" || backend == "packed",
              (data["weights_sha256"] as? String) == anrV1Weights,
              (data["source_kernel_pack_sha256"] as? String) == anrV1KernelPack,
              let rows = validateANRInventory(root: root, data: data),
              rows["weights.bin"] == anrV1Weights else { return nil }
        return (width, height)
    }

    private static func validateANRV2(root: URL, data: [String: Any]) -> Bool {
        guard let backend = data["backend"] as? String,
              let expectedCheckpoint = anrV2Checkpoints[backend],
              (data["checkpoint_id"] as? String) == expectedCheckpoint,
              (data["source_kernels_sha256"] as? String) == anrV2KernelsHash,
              (data["source_kernels_portable_sha256"] as? String) == anrV2KernelsPortableHash,
              let rows = validateANRInventory(root: root, data: data),
              let metallib = data["metallib"] as? String, rows[metallib] != nil else { return false }
        if let mpp = data["metallib_mpp"] {
            if !(mpp is NSNull) {
                guard let mppName = mpp as? String, rows[mppName] != nil else { return false }
            }
        }
        guard let encodings = data["encodings"] as? [String: Any],
              let expectedWeights = anrV2Weights[backend] else { return false }
        for (encName, prefix) in expectedWeights {
            guard let entry = encodings[encName] as? [String: Any],
                  let wfile = entry["weights"] as? String,
                  let pfile = entry["program"] as? String,
                  let wHash = rows[wfile],
                  rows[pfile] != nil,
                  wHash.hasPrefix(prefix) else { return false }
        }
        return true
    }

    /// Validates `files` inventory (regular non-symlink assets, exact byte size and SHA-256,
    /// and no unlisted/non-regular/symlink files under `root`). Returns `[relPath: sha256]`.
    private static func validateANRInventory(root: URL, data: [String: Any]) -> [String: String]? {
        guard let files = data["files"] as? [String: Any], !files.isEmpty, files.count <= 1000 else {
            return nil
        }
        var verified: [String: String] = [:]
        for (name, rawRow) in files {
            guard !name.isEmpty, !name.contains("\\"), !name.contains("\0"), !name.contains(":"),
                  !name.hasPrefix("/") else { return nil }
            let parts = name.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }

            var current = root
            for part in parts {
                current = current.appendingPathComponent(String(part))
                var st = stat()
                guard lstat(current.path, &st) == 0, (st.st_mode & S_IFMT) != S_IFLNK else { return nil }
            }
            guard let row = rawRow as? [String: Any],
                  let byteNum = row["bytes"] as? NSNumber,
                  CFGetTypeID(byteNum) != CFBooleanGetTypeID(),
                  let expectedBytes = row["bytes"] as? Int,
                  expectedBytes >= 0, expectedBytes <= anrMaxAssetBytes,
                  let expectedSha = row["sha256"] as? String,
                  let assetData = (try? readRegularOrMissing(current, maxBytes: anrMaxAssetBytes, label: name)) ?? nil,
                  assetData.count == expectedBytes,
                  sha256Hex(assetData) == expectedSha else { return nil }
            verified[name] = expectedSha
        }

        // Verify no unlisted or non-regular/symlink files exist anywhere under root.
        let allowed = Set(verified.keys).union(["manifest.json"])
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { return nil }
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        for case let child as URL in enumerator {
            var st = stat()
            guard lstat(child.path, &st) == 0 else { return nil }
            let kind = st.st_mode & S_IFMT
            if kind == S_IFLNK || (kind != S_IFREG && kind != S_IFDIR) { return nil }
            if kind == S_IFREG {
                guard child.path.hasPrefix(rootPrefix) else { return nil }
                let rel = String(child.path.dropFirst(rootPrefix.count))
                guard allowed.contains(rel) else { return nil }
            }
        }
        return verified
    }

    // MARK: - Profiles & Runtime Readiness

    /// Profiles actually supported by the chosen root (hides `lossy2` unless
    /// `build/fsr411_lossy2/weights_lossy2.npz` exists as a non-empty regular file).
    static func availableProfiles(root: URL?) -> [Profile] {
        guard let root else { return [.int8Lite, .int8LitePixfix, .exactFast] }
        let hasLossy2 = isRegularNonSymlinkFile(lossy2WeightsFile(root: root), minBytes: 1)
        return hasLossy2 ? Profile.allCases : [.int8Lite, .int8LitePixfix, .exactFast]
    }

    /// Resolves `configured` profile against what `root` actually supports,
    /// falling back to `int8-lite` when unavailable (e.g. missing Lossy2 weights).
    static func effectiveProfile(_ configured: String, root: URL?) -> String {
        let allowed = availableProfiles(root: root)
        if let p = Profile(rawValue: configured), allowed.contains(p) {
            return p.rawValue
        }
        return Profile.int8Lite.rawValue
    }

    private static func pathExistsLstat(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0
    }

    private static func isLowercaseHex(_ value: String, length: Int) -> Bool {
        guard value.count == length else { return false }
        return value.unicodeScalars.allSatisfy {
            ($0.value >= 0x30 && $0.value <= 0x39) || ($0.value >= 0x61 && $0.value <= 0x66)
        }
    }

    /// Inspects `fsr4-build.json` and `.mgf-fsr4-transaction.json` in `root`.
    /// Returns `.unmanaged` when neither exists, `.verified(stamp)` only when the
    /// journal is absent, schema is valid, and all 4 artifact SHA-256 hashes match,
    /// or `.invalid(message)` for an interrupted transaction or corrupt/mismatched stamp.
    static func inspectManagedBuild(root: URL) -> ManagedBuildState {
        if pathExistsLstat(transactionJournalFile(root: root)) {
            return .invalid("FSR 4 runtime update was interrupted (.mgf-fsr4-transaction.json present). Re-run /usr/bin/python3 app/build-fsr4.py to recover.")
        }
        let stampURL = buildStampFile(root: root)
        let data: Data?
        do {
            data = try readRegularOrMissing(stampURL, maxBytes: 65_536, label: "fsr4-build.json")
        } catch {
            return .invalid("FSR 4 build stamp could not be read: \(error.localizedDescription) Re-run /usr/bin/python3 app/build-fsr4.py to repair.")
        }
        guard let data else { return .unmanaged }

        let stamp: BuildStamp
        do {
            stamp = try JSONDecoder().decode(BuildStamp.self, from: data)
        } catch {
            return .invalid("FSR 4 build stamp (fsr4-build.json) is malformed. Re-run /usr/bin/python3 app/build-fsr4.py to repair.")
        }

        guard stamp.schemaVersion == 1,
              isLowercaseHex(stamp.commit, length: 40),
              !stamp.describe.isEmpty,
              !stamp.builtAt.isEmpty,
              stamp.crossOverApp.hasPrefix("/"),
              Set(stamp.artifactSHA256.keys) == Set(stampArtifactKeys) else {
            return .invalid("FSR 4 build stamp (fsr4-build.json) failed schema validation. Re-run /usr/bin/python3 app/build-fsr4.py to repair.")
        }

        for rel in stampArtifactKeys {
            guard let expected = stamp.artifactSHA256[rel], isLowercaseHex(expected, length: 64) else {
                return .invalid("FSR 4 build stamp has invalid SHA-256 for \(rel). Re-run /usr/bin/python3 app/build-fsr4.py to repair.")
            }
            let fileURL = root.appendingPathComponent(rel)
            guard let fileData = (try? readRegularOrMissing(fileURL, maxBytes: 256 * 1024 * 1024, label: rel)) ?? nil,
                  !fileData.isEmpty else {
                return .invalid("FSR 4 staged artifact missing or unreadable: \(rel). Re-run /usr/bin/python3 app/build-fsr4.py to repair.")
            }
            if sha256Hex(fileData) != expected {
                return .invalid("FSR 4 staged artifact hash mismatch: \(rel). Re-run /usr/bin/python3 app/build-fsr4.py to repair.")
            }
        }
        return .verified(stamp)
    }

    /// Shared readiness & failure-resolution helper used by `runtimeReady`,
    /// `applyLocked`, and `AppModel.refreshFSR4Capabilities` so all three agree
    /// and a verified external stamp supersedes any stale `failedBuildRoots` entry
    /// for that root without mutating `state.json`.
    static func assessRuntime(root: URL?, state: PersistedState? = nil) -> RuntimeAssessment {
        guard let root else { return RuntimeAssessment(ready: false, buildStamp: nil, error: nil) }
        let loadedState: PersistedState
        if let state {
            loadedState = state
        } else {
            guard let s = try? loadState() else {
                return RuntimeAssessment(ready: false, buildStamp: nil, error: "Could not read FSR 4 state file.")
            }
            loadedState = s
        }

        switch inspectManagedBuild(root: root) {
        case .verified(let stamp):
            return RuntimeAssessment(ready: true, buildStamp: stamp, error: nil)
        case .invalid(let msg):
            return RuntimeAssessment(ready: false, buildStamp: nil, error: msg)
        case .unmanaged:
            if let buildErr = loadedState.failedBuildRoots[root.canonicalPath] {
                return RuntimeAssessment(ready: false, buildStamp: nil, error: "Last hook build failed: \(buildErr)")
            }
            let ok = isRegularNonSymlinkFile(redirectFramework(root: root), minBytes: 1)
                && isRegularNonSymlinkFile(hookDylib(root: root), minBytes: 1)
            return RuntimeAssessment(ready: ok, buildStamp: nil, error: nil)
        }
    }

    static func runtimeReady(root: URL?) -> Bool {
        assessRuntime(root: root).ready
    }

    static func fgConfigFile(forBottlePath bottlePath: String) -> URL {
        let hash = String(format: "%016llx", FNV1a.hash64(bottlePath))
        return fgDir.appendingPathComponent("\(hash).conf")
    }

    // MARK: - Persistence (bottles.json & state.json)

    static func bottleEntriesData() throws -> Data {
        guard let data = try readRegularOrMissing(bottlesFile, maxBytes: 1_048_576, label: "FSR 4 bottle selection file") else {
            return Data()
        }
        guard !data.isEmpty else {
            throw Failure(message: "FSR 4 bottle selection file is empty or corrupted.")
        }
        return data
    }

    static func bottleEntries(in data: Data) throws -> [BottleEntry] {
        if data.isEmpty { return [] }
        let list = try JSONDecoder().decode([BottleEntry].self, from: data)
        guard list.count <= 512, Set(list.map(\.path)).count == list.count,
              list.allSatisfy({ $0.path.hasPrefix("/") }) else {
            throw Failure(message: "Invalid FSR 4 bottle selection file.")
        }
        return list
    }

    static func loadState() throws -> PersistedState {
        guard let data = try readRegularOrMissing(stateFile, maxBytes: 1_048_576, label: "FSR 4 state file") else {
            return PersistedState()
        }
        return try JSONDecoder().decode(PersistedState.self, from: data)
    }

    private static func saveState(_ state: PersistedState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileLock.atomicWrite(try encoder.encode(state), to: stateFile)
    }

    static func hasManagedBottles() -> Bool {
        guard let state = try? loadState() else { return true }
        return !state.managedBottles.isEmpty
    }

    static func saveBottleEntries(_ entries: [BottleEntry], replacing original: Data) throws {
        guard let lock = try? InstallLock.acquireSync() else {
            throw Failure(message: "Could not acquire installer lock; bottle settings were not saved.")
        }
        defer { lock.release() }
        _ = try saveBottleEntriesLocked(entries, replacing: original)
    }

    private static func saveBottleEntriesLocked(_ entries: [BottleEntry], replacing original: Data) throws -> Data {
        guard try bottleEntriesData() == original else {
            throw Failure(message: "FSR 4 bottle settings changed outside this dialog. Reopen Configure Bottles to reload.")
        }
        let sorted = entries.sorted { ($0.name.lowercased(), $0.path) < ($1.name.lowercased(), $1.path) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encoded = try encoder.encode(sorted)
        try FileLock.atomicWrite(encoded, to: bottlesFile)
        return encoded
    }

    /// Atomically compares/writes `bottles.json` AND runs `apply` under one
    /// `InstallLock`, returning the apply result and the new committed `bottles.json`
    /// snapshot so callers can retry partial apply errors without stale snapshots.
    static func saveAndApplyBottleEntries(
        _ entries: [BottleEntry],
        replacing original: Data,
        enabled: Bool,
        configuredRoot: String,
        profile: String,
        sharpness: Double,
        rcas: Bool
    ) throws -> (result: ApplyResult, snapshot: Data) {
        guard let lock = try? InstallLock.acquireSync() else {
            throw Failure(message: "Could not acquire installer lock; bottle settings were not saved.")
        }
        defer { lock.release() }
        let newSnapshot = try saveBottleEntriesLocked(entries, replacing: original)
        let result = applyLocked(
            enabled: enabled,
            configuredRoot: configuredRoot,
            profile: profile,
            sharpness: sharpness,
            rcas: rcas,
            entries: entries
        )
        return (result, newSnapshot)
    }

    /// Atomically reads, patches ONLY the specified fields (`enabled` and/or `frameGen`)
    /// for a single bottle, persists `bottles.json`, and runs `applyLocked` under one `InstallLock`.
    static func updateSingleBottleAndApply(
        bottlePath: String,
        enabled newEnabled: Bool? = nil,
        frameGen newFrameGen: FrameGen? = nil,
        globalEnabled: Bool,
        configuredRoot: String,
        profile: String,
        sharpness: Double,
        rcas: Bool
    ) throws -> ApplyResult {
        guard let lock = try? InstallLock.acquireSync() else {
            throw Failure(message: "Could not acquire installer lock; bottle settings were not saved.")
        }
        defer { lock.release() }
        let canonical = URL(fileURLWithPath: bottlePath).canonicalPath
        let snapshot = try bottleEntriesData()
        var list = try bottleEntries(in: snapshot)
        let existing = list.first { URL(fileURLWithPath: $0.path).canonicalPath == canonical }
        let finalEnabled = newEnabled ?? existing?.enabled ?? false
        let finalFG = newFrameGen ?? existing?.fgMode ?? .metalfx
        list.removeAll { URL(fileURLWithPath: $0.path).canonicalPath == canonical }
        if finalEnabled || finalFG != .metalfx {
            list.append(BottleEntry(path: canonical, enabled: finalEnabled, frameGen: finalFG.rawValue))
        }
        _ = try saveBottleEntriesLocked(list, replacing: snapshot)
        if let newFrameGen {
            appendLog("Requested FSR 4 frame generation for \(URL(fileURLWithPath: canonical).lastPathComponent): \(newFrameGen.rawValue).")
        }
        return applyLocked(
            enabled: globalEnabled,
            configuredRoot: configuredRoot,
            profile: profile,
            sharpness: sharpness,
            rcas: rcas,
            entries: list
        )
    }

    // MARK: - Live Config Text (Preserving Unmanaged Keys)

    /// Updates `sharpness`, `rcas`, and `profile` in `panel.conf` while preserving
    /// any unmanaged local keys (e.g. `pixelization_strength`, `new_look`).
    static func panelConfigText(existing: String = "", profile: String, sharpness: Double, rcas: Bool) -> String {
        let clamped = min(max(sharpness, 0.0), 1.0)
        let validProfile = Profile(rawValue: profile)?.rawValue ?? Profile.int8Lite.rawValue
        let updates: [String: String] = [
            "sharpness": String(format: "%.3f", clamped),
            "rcas": rcas ? "1" : "0",
            "profile": validProfile,
        ]
        var seen = Set<String>()
        var out: [String] = []
        for raw in existing.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if let eq = raw.firstIndex(of: "=") {
                let key = String(raw[..<eq]).trimmingCharacters(in: .whitespaces)
                if let val = updates[key] {
                    if seen.insert(key).inserted {
                        out.append("\(key)=\(val)")
                    }
                    continue
                }
            }
            out.append(raw)
        }
        for key in ["sharpness", "rcas", "profile"] where !seen.contains(key) {
            out.append("\(key)=\(updates[key]!)")
        }
        return out.joined(separator: "\n") + "\n"
    }

    static func fgConfigText(mode: FrameGen) -> String {
        "schema=fsr4.fg.settings.v1\nmode=\(mode.rawValue)\n"
    }

    static func writePanelConfig(root: URL, profile: String, sharpness: Double, rcas: Bool) throws {
        let file = panelConfigFile(root: root)
        let existingData = try readRegularOrMissing(file, maxBytes: 65_536, label: "panel.conf") ?? Data()
        let existing = String(decoding: existingData, as: UTF8.self)
        let validProfile = effectiveProfile(profile, root: root)
        let text = panelConfigText(existing: existing, profile: validProfile, sharpness: sharpness, rcas: rcas)
        try FileLock.atomicWrite(Data(text.utf8), to: file)
    }

    static func writeFGConfig(forBottlePath bottlePath: String, mode: FrameGen) throws {
        let text = fgConfigText(mode: mode)
        try FileLock.atomicWrite(Data(text.utf8), to: fgConfigFile(forBottlePath: bottlePath))
    }

    // MARK: - Activity Logging & Runtime Status

    private static let logDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// Appends a timestamped line to `~/Library/Application Support/MacGameFix/fsr4/fsr4.log`.
    /// Serialized with an advisory `flock`, refuses symlinks (`O_NOFOLLOW`), and trims
    /// any file exceeding 256 KB to its trailing 128 KB (even if already > 512 KB).
    static func appendLog(_ message: String) {
        let clean = message.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
        let line = "[\(logDateFormatter.string(from: Date()))] \(clean)\n"
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let lockURL = supportDir.appendingPathComponent(".fsr4.log.lock")
        let lockFD = open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard lockFD >= 0 else { return }
        defer { close(lockFD) }
        guard flock(lockFD, LOCK_EX) == 0 else { return }
        defer { flock(lockFD, LOCK_UN) }

        let url = activityLogFile
        var st = stat()
        if lstat(url.path, &st) == 0 {
            if (st.st_mode & S_IFMT) != S_IFREG { return }
            if st.st_size > 262_144 {
                let rfd = open(url.path, O_RDONLY | O_NOFOLLOW)
                if rfd >= 0 {
                    defer { close(rfd) }
                    let keepBytes: Int64 = 131_072
                    if st.st_size > keepBytes { _ = lseek(rfd, st.st_size - keepBytes, SEEK_SET) }
                    var tail = Data()
                    var buf = [UInt8](repeating: 0, count: 16_384)
                    while tail.count < Int(keepBytes) {
                        let n = read(rfd, &buf, buf.count)
                        if n <= 0 { break }
                        tail.append(buf, count: n)
                    }
                    tail.append(Data(line.utf8))
                    try? FileLock.atomicWrite(tail, to: url)
                    return
                }
            }
        }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var fSt = stat()
        guard fstat(fd, &fSt) == 0, (fSt.st_mode & S_IFMT) == S_IFREG else { return }
        let bytes = Array(line.utf8)
        bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = write(fd, base.advanced(by: written), raw.count - written)
                if n <= 0 { break }
                written += n
            }
        }
    }

    private static func parseKeyValueLines(_ text: String) -> [String: String] {
        var map: [String: String] = [:]
        for raw in text.components(separatedBy: .newlines) {
            guard let eq = raw.firstIndex(of: "=") else { continue }
            let key = String(raw[..<eq]).trimmingCharacters(in: .whitespaces)
            let val = String(raw[raw.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            map[key] = val
        }
        return map
    }

    static func parseStatus(
        _ text: String,
        now: TimeInterval = Date().timeIntervalSince1970,
        requireRecent: Bool = true
    ) -> LiveStatus? {
        let map = parseKeyValueLines(text)
        guard let t = map["t"].flatMap(TimeInterval.init),
              let pid = map["pid"].flatMap(Int32.init),
              pid > 0 else { return nil }
        let recent = (now - t >= -2) && (now - t <= 8)
        if requireRecent && !recent { return nil }
        return LiveStatus(
            active: map["active"] == "1",
            reason: map["reason"] ?? "",
            profile: map["profile"] ?? "",
            preset: map["preset"] ?? "",
            fsrVersion: map["fsr_version"] ?? "",
            rw: Int(map["rw"] ?? "") ?? 0,
            rh: Int(map["rh"] ?? "") ?? 0,
            uw: Int(map["uw"] ?? "") ?? 0,
            uh: Int(map["uh"] ?? "") ?? 0,
            frameMs: Double(map["frame_ms"] ?? "") ?? 0,
            encodes: Int(map["encodes"] ?? "") ?? 0,
            replaced: Int(map["replaced"] ?? "") ?? 0,
            stubs: Int(map["stubs"] ?? "") ?? 0,
            pid: pid,
            timestamp: t,
            isLive: recent,
            processAlive: recent
        )
    }

    static func parseFGStatus(_ text: String) -> FGStatus? {
        let map = parseKeyValueLines(text)
        guard let t = map["t"].flatMap(TimeInterval.init),
              let pid = map["pid"].flatMap(Int32.init),
              pid > 0 else { return nil }
        return FGStatus(
            active: map["active"] == "1",
            selectedMode: map["selected_mode"] ?? "",
            multiplier: Int(map["multiplier"] ?? "") ?? 2,
            generated: Int(map["generated"] ?? "") ?? 0,
            encodes: Int(map["encodes"] ?? "") ?? 0,
            reason: map["reason"] ?? "",
            pid: pid,
            timestamp: t
        )
    }

    static func liveStatus(root: URL?) -> LiveStatus? {
        guard let root,
              let data = POSIXIO.readRegularFileNoFollow(statusFile(root: root), maxBytes: 8192),
              let status = parseStatus(String(decoding: data, as: UTF8.self), requireRecent: true) else { return nil }
        guard kill(status.pid, 0) == 0 || errno == EPERM else { return nil }
        return status
    }

    /// Reads both `status.conf` (live OR last completed run) and `fg-status.conf`
    /// so the user can verify FSR 4 initialized, ran, and replaced frames both
    /// while playing and after closing a game.
    static func runtimeStatus(root: URL?, now: TimeInterval = Date().timeIntervalSince1970) -> (sr: LiveStatus?, fg: FGStatus?) {
        guard let root else { return (nil, nil) }
        var sr: LiveStatus?
        if let data = POSIXIO.readRegularFileNoFollow(statusFile(root: root), maxBytes: 8192),
           let parsed = parseStatus(String(decoding: data, as: UTF8.self), now: now, requireRecent: false) {
            let pidAlive = (kill(parsed.pid, 0) == 0 || errno == EPERM)
            let isLive = parsed.isLive && pidAlive
            sr = LiveStatus(
                active: parsed.active,
                reason: parsed.reason,
                profile: parsed.profile,
                preset: parsed.preset,
                fsrVersion: parsed.fsrVersion,
                rw: parsed.rw,
                rh: parsed.rh,
                uw: parsed.uw,
                uh: parsed.uh,
                frameMs: parsed.frameMs,
                encodes: parsed.encodes,
                replaced: parsed.replaced,
                stubs: parsed.stubs,
                pid: parsed.pid,
                timestamp: parsed.timestamp,
                isLive: isLive,
                processAlive: pidAlive
            )
        }
        var fg: FGStatus?
        if let data = POSIXIO.readRegularFileNoFollow(fgStatusFile(root: root), maxBytes: 8192) {
            fg = parseFGStatus(String(decoding: data, as: UTF8.self))
        }
        return (sr, fg)
    }

    /// Reads the bounded tail (last 32 KB, `O_NOFOLLOW`) of `dist/crossover/hook.log`
    /// and returns a concise milestone line showing hook initialization or recent encoding.
    static func recentHookSummary(root: URL?) -> String {
        guard let root else { return "" }
        let url = hookLogFile(root: root)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return "" }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0 else { return "" }
        let tailBytes: Int64 = 32_768
        if st.st_size > tailBytes {
            _ = lseek(fd, st.st_size - tailBytes, SEEK_SET)
        }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 8192)
        while data.count < Int(tailBytes) {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        let text = String(decoding: data, as: UTF8.self)
        let lines = text.components(separatedBy: .newlines).reversed()
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("[fsr4]") else { continue }
            if line.contains("encoded ") || line.contains("loaded pid=") || line.contains("prepare complete")
                || line.contains("error") || line.contains("fail") {
                return line.count > 140 ? String(line.prefix(140)) + "…" : line
            }
        }
        return ""
    }

    // MARK: - CrossOver cxbottle.conf management (fail-closed)

    struct BottleValues: Equatable {
        let frameworkPath: String
        let rootPath: String
        let hookLogPath: String
        let profile: String
        let sharpness: Double
        let rcas: Bool
        let frameGen: FrameGen
        let fgSettingsPath: String
        let anrRuntimePath: String?
    }

    struct BottleConfigResult: Equatable {
        let text: String
        let changed: Bool
        let blockHash: String?
        let existingBlockHash: String?
    }

    private static func parseINIKeyValue(_ line: String) -> (key: String, value: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(";"), !trimmed.hasPrefix("#"),
              let eq = trimmed.firstIndex(of: "=") else { return nil }
        let rawKey = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
        let rawVal = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
        let key = rawKey.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        let val = rawVal.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return (key, val)
    }

    /// Validates Unicode scalars (not Swift Characters, which collapse CRLF into
    /// one grapheme cluster) to reject all control characters (including CR, LF,
    /// TAB, NUL, DEL) and double quotes.
    private static func validateINIValue(_ value: String, name: String) throws {
        for scalar in value.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F || scalar == "\"" {
                throw Failure(message: "Invalid character in \(name); bottle configuration was left unchanged.")
            }
        }
    }

    /// Inserts, updates, or removes MacGameFix's marked FSR 4 block inside a
    /// unique `[EnvironmentVariables]` section. Fails closed on:
    /// - unterminated, duplicate, stray, or structurally edited managed blocks
    /// - digest mismatch when `expectedBlockHash` is provided
    /// - duplicate `[EnvironmentVariables]` sections
    /// - any upstream `;; fsr4-mac` marker, `FSR4_FRAMEWORK`, or external `D3DMETAL_FRAMEWORK_PATH`/`FSR4_*` keys
    /// - multiple `D3DM_ENABLE_METALFX` entries or any value other than `"1"`
    /// - control characters (including CRLF) or double quotes in any interpolated value
    static func bottleConfiguration(
        _ original: String,
        values: BottleValues?,
        expectedBlockHash: String? = nil,
        expectedBlockHashes: Set<String>? = nil
    ) throws -> BottleConfigResult {
        var allowedHashes = expectedBlockHashes ?? Set<String>()
        if let expectedBlockHash { allowedHashes.insert(expectedBlockHash) }
        if let values {
            try validateINIValue(values.frameworkPath, name: "D3DMETAL_FRAMEWORK_PATH")
            try validateINIValue(values.rootPath, name: "FSR4_ROOT")
            try validateINIValue(values.hookLogPath, name: "FSR4_HOOK_LOG")
            try validateINIValue(values.profile, name: "FSR4_PROFILE")
            try validateINIValue(values.frameGen.rawValue, name: "FSR4_FG")
            try validateINIValue(values.fgSettingsPath, name: "FSR4_FG_SETTINGS")
            if let anr = values.anrRuntimePath { try validateINIValue(anr, name: "FSR4_ANR_RUNTIME") }
        }

        let hadCRLF = original.contains("\r\n")
        let newline = (hadCRLF && !original.replacingOccurrences(of: "\r\n", with: "").contains("\n")) ? "\r\n" : "\n"
        var lines = original.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        // 1. Validate sections and locate a single intact managed block inside [EnvironmentVariables].
        var section = ""
        var envHeader: Int?
        var blockRange: ClosedRange<Int>?
        var existingBlockHash: String?
        var openBegin: Int?
        var seenInBlock = Set<String>()

        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                guard openBegin == nil else {
                    throw Failure(message: "Unterminated MacGameFix FSR 4 block; bottle configuration was left unchanged.")
                }
                section = trimmed.lowercased()
                if section == "[environmentvariables]" {
                    guard envHeader == nil else {
                        throw Failure(message: "Duplicate [EnvironmentVariables] sections; bottle configuration was left unchanged.")
                    }
                    envHeader = i
                }
                continue
            }
            if trimmed == blockBegin {
                guard section == "[environmentvariables]", openBegin == nil, blockRange == nil else {
                    throw Failure(message: "Malformed or duplicate MacGameFix FSR 4 block; bottle configuration was left unchanged.")
                }
                openBegin = i
                seenInBlock.removeAll()
            } else if trimmed == blockEnd {
                guard let start = openBegin else {
                    throw Failure(message: "Stray MacGameFix FSR 4 end marker; bottle configuration was left unchanged.")
                }
                guard requiredOwnedKeys.isSubset(of: seenInBlock) else {
                    throw Failure(message: "The MacGameFix FSR 4 block is missing required keys; bottle configuration was left unchanged.")
                }
                let existingBlockText = lines[start...i].joined(separator: "\n")
                let existingHash = sha256Hex(Data(existingBlockText.utf8))
                if !allowedHashes.isEmpty && !allowedHashes.contains(existingHash) {
                    throw Failure(message: "The MacGameFix FSR 4 block was modified outside MacGameFix; bottle configuration was left unchanged.")
                }
                existingBlockHash = existingHash
                blockRange = start...i
                openBegin = nil
            } else if openBegin != nil {
                guard let kv = parseINIKeyValue(line),
                      ownedBlockKeys.contains(kv.key),
                      seenInBlock.insert(kv.key).inserted else {
                    throw Failure(message: "The MacGameFix FSR 4 block was edited outside MacGameFix; bottle configuration was left unchanged.")
                }
            }
        }
        guard openBegin == nil else {
            throw Failure(message: "Unterminated MacGameFix FSR 4 block; bottle configuration was left unchanged.")
        }

        if let range = blockRange {
            lines.removeSubrange(range)
        }

        guard let values else {
            // If we expected a managed block (from state.json) and markers were stripped
            // while FSR 4 / D3DMETAL_FRAMEWORK_PATH keys remain, fail closed rather than
            // forgetting the still-active redirect.
            if blockRange == nil && !allowedHashes.isEmpty {
                var scanSection = ""
                var leftoverKeys: [String] = []
                for line in lines {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                        scanSection = trimmed.lowercased()
                        continue
                    }
                    guard scanSection == "[environmentvariables]" else { continue }
                    if let kv = parseINIKeyValue(line), conflictKeys.contains(kv.key) {
                        leftoverKeys.append(kv.key)
                    }
                }
                if !leftoverKeys.isEmpty {
                    let unique = Array(Set(leftoverKeys)).sorted().joined(separator: ", ")
                    throw Failure(message: "MacGameFix FSR 4 markers were removed while \(unique) remain in cxbottle.conf; remove them manually in CrossOver.")
                }
            }
            let updated = lines.joined(separator: newline)
            return BottleConfigResult(text: updated, changed: updated != original, blockHash: nil, existingBlockHash: existingBlockHash)
        }

        // 2. Scan remaining lines in [EnvironmentVariables] for upstream markers, conflicts, and MetalFX flag.
        section = ""
        envHeader = nil
        var hasUpstreamMarker = false
        var hasUpstreamInPlace = false
        var metalFXValues: [String] = []
        var conflictingKeys: [String] = []

        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                section = trimmed.lowercased()
                if section == "[environmentvariables]" { envHeader = i }
                continue
            }
            guard section == "[environmentvariables]" else { continue }
            if trimmed == upstreamMarker {
                hasUpstreamMarker = true
                continue
            }
            guard let kv = parseINIKeyValue(line) else { continue }
            if kv.key == "FSR4_FRAMEWORK" { hasUpstreamInPlace = true }
            if kv.key == "D3DM_ENABLE_METALFX" {
                metalFXValues.append(kv.value)
            } else if conflictKeys.contains(kv.key) {
                conflictingKeys.append(kv.key)
            }
        }

        if hasUpstreamInPlace {
            throw Failure(message: "Bottle uses upstream in-place FSR 4 (FSR4_FRAMEWORK). Run upstream restore first so CrossOver.app is restored cleanly.")
        }
        if hasUpstreamMarker {
            throw Failure(message: "Bottle is currently managed by upstream fsr4-mac. Run upstream restore first before enabling FSR 4 in MacGameFix.")
        }
        if !conflictingKeys.isEmpty {
            let unique = Array(Set(conflictingKeys)).sorted().joined(separator: ", ")
            throw Failure(message: "Bottle already sets \(unique) outside MacGameFix. Remove those keys in CrossOver before enabling FSR 4.")
        }
        if metalFXValues.count > 1 {
            throw Failure(message: "Bottle has multiple D3DM_ENABLE_METALFX entries. Clean them up in CrossOver before enabling FSR 4.")
        }
        if let existingMetalFX = metalFXValues.first, existingMetalFX != "1" {
            throw Failure(message: "Bottle sets D3DM_ENABLE_METALFX=\(existingMetalFX). Remove it or set it to 1 in CrossOver before enabling FSR 4.")
        }

        var block = [
            blockBegin,
            "\"D3DMETAL_FRAMEWORK_PATH\" = \"\(values.frameworkPath)\"",
            "\"FSR4_ROOT\" = \"\(values.rootPath)\"",
            "\"FSR4_REPLACE\" = \"1\"",
            "\"FSR4_VERSION\" = \"4.1.2\"",
            "\"FSR4_PROFILE\" = \"\(values.profile)\"",
            String(format: "\"FSR4_SHARPNESS\" = \"%.3f\"", min(max(values.sharpness, 0.0), 1.0)),
            "\"FSR4_RCAS\" = \"\(values.rcas ? "1" : "0")\"",
            "\"FSR4_FG\" = \"\(values.frameGen.rawValue)\"",
            "\"FSR4_FG_SETTINGS\" = \"\(values.fgSettingsPath)\"",
            "\"FSR4_HOOK_LOG\" = \"\(values.hookLogPath)\"",
        ]
        // Always pass validated FSR4_ANR_RUNTIME when available so switching a
        // running game from MetalFX to ANR 2x/3x works live without relaunch.
        if let anr = values.anrRuntimePath {
            block.append("\"FSR4_ANR_RUNTIME\" = \"\(anr)\"")
        }
        if metalFXValues.isEmpty {
            block.append("\"D3DM_ENABLE_METALFX\" = \"1\"")
        }
        block.append(blockEnd)

        let blockHash = sha256Hex(Data(block.joined(separator: "\n").utf8))

        if let header = envHeader {
            lines.insert(contentsOf: block, at: header + 1)
        } else {
            if lines.last == "" { lines.removeLast() }
            lines += ["", "[EnvironmentVariables]"] + block + [""]
        }
        let updated = lines.joined(separator: newline)
        return BottleConfigResult(text: updated, changed: updated != original, blockHash: blockHash, existingBlockHash: existingBlockHash)
    }

    // MARK: - Apply & Runtime Build

    /// Applies FSR 4 state to all discovered, saved, and previously managed
    /// CrossOver bottles and updates live `panel.conf` / `fg-settings.conf`
    /// files under `InstallLock`. Fails closed and reports per-bottle errors.
    static func apply(
        enabled: Bool,
        configuredRoot: String,
        profile: String,
        sharpness: Double,
        rcas: Bool,
        entries: [BottleEntry]? = nil
    ) -> ApplyResult {
        guard let lock = try? InstallLock.acquireSync() else {
            return ApplyResult(summary: "", errors: ["Could not acquire installer lock; bottle configs unchanged."])
        }
        defer { lock.release() }
        return applyLocked(
            enabled: enabled,
            configuredRoot: configuredRoot,
            profile: profile,
            sharpness: sharpness,
            rcas: rcas,
            entries: entries
        )
    }

    private static func applyLocked(
        enabled: Bool,
        configuredRoot: String,
        profile: String,
        sharpness: Double,
        rcas: Bool,
        entries: [BottleEntry]?
    ) -> ApplyResult {
        let saved: [BottleEntry]
        if let entries {
            saved = entries
        } else {
            do {
                saved = try bottleEntries(in: bottleEntriesData())
            } catch {
                return ApplyResult(summary: "", errors: [error.localizedDescription])
            }
        }
        var state: PersistedState
        do {
            state = try loadState()
        } catch {
            return ApplyResult(summary: "", errors: [error.localizedDescription])
        }

        let byPath = Dictionary(saved.map { (URL(fileURLWithPath: $0.path).canonicalPath, $0) },
                                uniquingKeysWith: { a, _ in a })

        // Reconcile discovered bottles, saved entries, AND all previously managed bottles
        // so deselected/external bottles can never be orphaned.
        var allPaths = Set<String>()
        var allBottles: [URL] = []
        let candidateURLs = Libraries.bottles()
            + saved.map { URL(fileURLWithPath: $0.path) }
            + state.managedBottles.keys.map { URL(fileURLWithPath: $0) }
        for url in candidateURLs {
            let canonical = url.canonicalPath
            if allPaths.insert(canonical).inserted {
                allBottles.append(URL(fileURLWithPath: canonical))
            }
        }

        var errors: [String] = []

        func persistState(_ context: String) -> Bool {
            do {
                try saveState(state)
                return true
            } catch {
                errors.append("\(context) (state save): \(error.localizedDescription)")
                return false
            }
        }

        func disableBottle(_ bottle: URL) -> Bool {
            let canonical = bottle.path
            let conf = bottle.appendingPathComponent("cxbottle.conf")
            let tracked = state.managedBottles[canonical]
            let wasExpected = tracked != nil || byPath[canonical]?.enabled == true
            var cleanedConf = false
            var confClean = true

            if FileManager.default.fileExists(atPath: conf.path) {
                do {
                    let original = try String(contentsOf: conf, encoding: .utf8)
                    let result = try bottleConfiguration(original, values: nil, expectedBlockHashes: tracked?.allowedHashes)
                    if result.changed {
                        try result.text.write(to: conf, atomically: true, encoding: .utf8)
                        cleanedConf = true
                        appendLog("Disabled FSR 4 on bottle \(bottle.lastPathComponent) (removed managed redirect block).")
                    }
                } catch {
                    errors.append("\(bottle.lastPathComponent): \(error.localizedDescription)")
                    appendLog("Disable error on bottle \(bottle.lastPathComponent): \(error.localizedDescription)")
                    confClean = false
                }
            } else if wasExpected {
                errors.append("\(bottle.lastPathComponent): bottle folder not currently mounted/accessible.")
                confClean = false
            }

            // Reset live FG config so any already-running game exits ANR.
            var fgClean = true
            let fgFile = fgConfigFile(forBottlePath: canonical)
            if FileManager.default.fileExists(atPath: fgFile.path) || tracked?.pendingFGReset == true {
                do {
                    try writeFGConfig(forBottlePath: canonical, mode: .metalfx)
                } catch {
                    errors.append("\(bottle.lastPathComponent) (FG reset): \(error.localizedDescription)")
                    fgClean = false
                }
            }

            var changedState = false
            if confClean && fgClean {
                if state.managedBottles.removeValue(forKey: canonical) != nil {
                    changedState = true
                }
            } else if !confClean {
                if state.managedBottles[canonical] == nil {
                    state.managedBottles[canonical] = ManagedBottleState(blockHash: nil, pendingBlockHash: nil, pendingFGReset: !fgClean)
                    changedState = true
                } else if !fgClean && state.managedBottles[canonical]?.pendingFGReset != true {
                    state.managedBottles[canonical]?.pendingFGReset = true
                    changedState = true
                }
            } else {
                // conf is clean, but FG reset failed: keep tracking pendingFGReset.
                state.managedBottles[canonical] = ManagedBottleState(blockHash: nil, pendingBlockHash: nil, pendingFGReset: true)
                changedState = true
            }
            if changedState {
                _ = persistState(bottle.lastPathComponent)
            }
            return cleanedConf
        }

        guard enabled else {
            var cleaned = 0
            for bottle in allBottles {
                if disableBottle(bottle) { cleaned += 1 }
            }
            let summary = cleaned > 0 ? "Removed from \(cleaned) bottle\(cleaned == 1 ? "" : "s")." : ""
            return ApplyResult(summary: summary, errors: errors)
        }

        let trimmedRoot = configuredRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let root = resolvedRoot(configured: configuredRoot) else {
            var msg = trimmedRoot.isEmpty
                ? "fsr4-native-macos folder not found. Choose its folder below."
                : "Configured FSR 4 folder is invalid: \(trimmedRoot)"
            if !state.managedBottles.isEmpty {
                msg += " Existing managed bottles still use the previous runtime; disable FSR 4 or restore the folder."
            }
            return ApplyResult(summary: "", errors: [msg])
        }
        let assessment = assessRuntime(root: root, state: state)
        if let runtimeErr = assessment.error {
            return ApplyResult(summary: "", errors: [runtimeErr])
        }
        guard assessment.ready else {
            if !state.managedBottles.isEmpty {
                return ApplyResult(
                    summary: "",
                    errors: ["Hook not built in \(root.path), while \(state.managedBottles.count) bottle(s) still point to a previous runtime. Build the hook or disable FSR 4."]
                )
            }
            return ApplyResult(summary: "Hook not built yet in \(root.path). Click Build Hook… to compile it.", errors: [])
        }

        let validProfile = effectiveProfile(profile, root: root)
        do {
            try writePanelConfig(root: root, profile: validProfile, sharpness: sharpness, rcas: rcas)
        } catch {
            errors.append("panel.conf: \(error.localizedDescription)")
        }

        let anr = anrRuntime(root: root)
        let fwPath = redirectFramework(root: root).path
        let logPath = hookLogFile(root: root).path

        var enabledCount = 0
        var anrCount = 0
        for bottle in allBottles {
            let canonical = bottle.path
            if let entry = byPath[canonical], entry.enabled {
                let conf = bottle.appendingPathComponent("cxbottle.conf")
                guard FileManager.default.fileExists(atPath: conf.path) else {
                    errors.append("\(bottle.lastPathComponent): bottle folder not currently accessible.")
                    continue
                }
                do {
                    let original = try String(contentsOf: conf, encoding: .utf8)
                    let mode: FrameGen = (entry.fgMode != .metalfx && anr != nil) ? entry.fgMode : .metalfx
                    let values = BottleValues(
                        frameworkPath: fwPath,
                        rootPath: root.path,
                        hookLogPath: logPath,
                        profile: validProfile,
                        sharpness: sharpness,
                        rcas: rcas,
                        frameGen: mode,
                        fgSettingsPath: fgConfigFile(forBottlePath: canonical).path,
                        anrRuntimePath: anr?.path
                    )
                    // 1. Validate ownership/conflicts BEFORE touching durable state, cxbottle.conf, backups, or fg-settings.conf.
                    let tracked = state.managedBottles[canonical]
                    let result = try bottleConfiguration(original, values: values, expectedBlockHashes: tracked?.allowedHashes)

                    if result.changed {
                        // 2. Normalize baseline to the actual on-disk block digest (result.existingBlockHash)
                        // and journal pendingBlockHash BEFORE writing cxbottle.conf so interrupted/retried
                        // transitions never lose recognition of the block currently on disk.
                        state.managedBottles[canonical] = ManagedBottleState(
                            blockHash: result.existingBlockHash,
                            pendingBlockHash: result.blockHash,
                            pendingFGReset: false
                        )
                        try saveState(state)

                        // 3. Commit backup + cxbottle.conf, then immediately record committed blockHash BEFORE writing fg-settings.conf.
                        try backupOnce(conf: conf, bottlePath: canonical)
                        try result.text.write(to: conf, atomically: true, encoding: .utf8)
                        state.managedBottles[canonical] = ManagedBottleState(
                            blockHash: result.blockHash,
                            pendingBlockHash: nil,
                            pendingFGReset: false
                        )
                        try saveState(state)
                    } else if tracked?.blockHash != result.blockHash || tracked?.pendingBlockHash != nil || tracked?.pendingFGReset == true {
                        state.managedBottles[canonical] = ManagedBottleState(
                            blockHash: result.blockHash,
                            pendingBlockHash: nil,
                            pendingFGReset: false
                        )
                        try saveState(state)
                    }

                    // 4. Write live fg-settings.conf; even if this fails, cxbottle.conf and state.json blockHash are already consistent.
                    try writeFGConfig(forBottlePath: canonical, mode: mode)
                    if entry.fgMode != .metalfx && mode == .metalfx {
                        appendLog("Bottle \(bottle.lastPathComponent): requested \(entry.fgMode.rawValue), fell back to metalfx (no valid ANR runtime).")
                    }
                    if result.changed {
                        let anrTag = anr != nil ? "anr=\(anr!.lastPathComponent)" : "anr=none"
                        appendLog("Enabled FSR 4 on bottle \(bottle.lastPathComponent) (profile=\(validProfile), fg=\(mode.rawValue), \(anrTag), redirect=\(fwPath)).")
                    }
                    enabledCount += 1
                    if mode != .metalfx { anrCount += 1 }
                } catch {
                    errors.append("\(bottle.lastPathComponent): \(error.localizedDescription)")
                    appendLog("Apply error on bottle \(bottle.lastPathComponent): \(error.localizedDescription)")
                }
            } else {
                _ = disableBottle(bottle)
            }
        }

        if enabledCount == 0 {
            return ApplyResult(summary: "Ready (\(root.lastPathComponent)). Select bottles in Configure Bottles… to activate.",
                               errors: errors)
        }
        let anrNote = anrCount > 0 ? ", ANR on \(anrCount)" : ""
        return ApplyResult(summary: "Active on \(enabledCount) bottle\(enabledCount == 1 ? "" : "s")\(anrNote) (redirect mode).",
                           errors: errors)
    }

    private static func backupOnce(conf: URL, bottlePath: String) throws {
        let fm = FileManager.default
        let hash = String(format: "%016llx", FNV1a.hash64(bottlePath))
        let backup = backupsDir.appendingPathComponent("\(hash).cxbottle.conf")
        guard !fm.fileExists(atPath: backup.path) else { return }
        try fm.createDirectory(at: backupsDir, withIntermediateDirectories: true)
        try fm.copyItem(at: conf, to: backup)
    }

    /// Mirrors upstream `tools/crossover/crossover_fsr4.py` provider discovery order.
    private static let crossOverFrameworkRelPaths = [
        "Contents/SharedSupport/CrossOver/lib64/apple_gptk/external/D3DMetal.framework",
        "Contents/SharedSupport/CrossOver/lib64/apple_gptk3/external/D3DMetal.framework",
        "Contents/SharedSupport/CrossOver/lib/apple_gptk/external/D3DMetal.framework",
        "Contents/SharedSupport/CrossOver/lib/apple_gptk3/external/D3DMetal.framework",
    ]

    /// Verifies that the FIRST D3DMetal framework directory upstream would pick
    /// inside `app` (matching Python `Path.is_dir()`, including symlink-to-directory)
    /// actually honors `D3DMETAL_FRAMEWORK_PATH` in its sibling `libd3dshared.dylib`.
    static func supportsRedirect(crossOverApp app: URL) -> Bool {
        let fm = FileManager.default
        let marker = Data("D3DMETAL_FRAMEWORK_PATH".utf8)
        for rel in crossOverFrameworkRelPaths {
            let fw = app.appendingPathComponent(rel)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: fw.path, isDirectory: &isDir), isDir.boolValue {
                let shared = fw.deletingLastPathComponent().appendingPathComponent("libd3dshared.dylib")
                guard let data = try? Data(contentsOf: shared, options: .mappedIfSafe) else { return false }
                return data.range(of: marker) != nil
            }
        }
        return false
    }

    /// Finds an installed CrossOver app whose upstream-selected D3DMetal provider
    /// supports `D3DMETAL_FRAMEWORK_PATH` redirect mode.
    private static func verifiedCrossOverApp() -> URL? {
        for target in Engine.targets() {
            guard let app = target.app else { continue }
            if supportsRedirect(crossOverApp: app) {
                return app
            }
        }
        return nil
    }

    /// Runs `crossover_fsr4.py install --no-bottle --crossover <verified app>` under `InstallLock`.
    /// Fails closed on unreadable/unwritable `state.json`, durably marks build-in-progress before
    /// invoking upstream, and clears the marker only after exit 0 and artifact verification.
    static func buildHook(root: URL) -> String? {
        if pathExistsLstat(buildStampFile(root: root)) || pathExistsLstat(transactionJournalFile(root: root)) {
            return "This FSR 4 runtime is staged by MacGameFix’s build pipeline. Run /usr/bin/python3 app/build-fsr4.py (or bash app/build-app.sh) to rebuild or repair it."
        }
        guard let lock = try? InstallLock.acquireSync() else {
            return "Could not acquire installer lock; build skipped."
        }
        defer { lock.release() }
        let canonicalRoot = root.canonicalPath
        let script = installerScript(root: root)
        guard FileManager.default.fileExists(atPath: script.path) else {
            return "Installer script not found at \(script.path)."
        }
        guard let crossOverApp = verifiedCrossOverApp() else {
            return "No CrossOver installation whose active D3DMetal provider supports D3DMETAL_FRAMEWORK_PATH redirect mode was found."
        }
        var state: PersistedState
        do {
            state = try loadState()
        } catch {
            return "Could not read FSR 4 state before build: \(error.localizedDescription)"
        }
        state.failedBuildRoots[canonicalRoot] = "Hook build in progress or interrupted."
        do {
            try saveState(state)
        } catch {
            return "Could not persist build state before build: \(error.localizedDescription)"
        }

        appendLog("Building FSR 4 hook in \(canonicalRoot) using \(crossOverApp.path).")
        let result = ProcessRunner.run("/usr/bin/python3", [
            script.path, "install", "--no-bottle", "--crossover", crossOverApp.path,
        ])
        let artifactsOK = isRegularNonSymlinkFile(redirectFramework(root: root), minBytes: 1)
            && isRegularNonSymlinkFile(hookDylib(root: root), minBytes: 1)
        if result.status == 0 && artifactsOK {
            state.failedBuildRoots.removeValue(forKey: canonicalRoot)
            do {
                try saveState(state)
            } catch {
                appendLog("Hook built in \(canonicalRoot), but failed to save state: \(error.localizedDescription)")
                return "Hook built, but could not persist FSR 4 state: \(error.localizedDescription)"
            }
            appendLog("FSR 4 hook built and verified in \(canonicalRoot).")
            return nil
        }
        let tail = result.output.split(separator: "\n").suffix(4).joined(separator: " ")
        let msg = tail.isEmpty ? "Building libfsr4hook.dylib failed (exit \(result.status))." : tail
        appendLog("FSR 4 hook build failed in \(canonicalRoot): \(msg)")
        state.failedBuildRoots[canonicalRoot] = msg
        do {
            try saveState(state)
        } catch {
            return "\(msg) (and could not persist failure state: \(error.localizedDescription))"
        }
        return msg
    }

    // MARK: - NotProton Plugin Bridge & Upstream Source Sync

    static var notProtonRow: URL { Engine.notproton.appendingPathComponent("plugins/mgf-fsr4.conf") }

    /// Stages or removes a NotProton plugin row (`mgf-fsr4.conf`) pointing at the shared
    /// `~/Library/Application Support/fsr4-native-macos` runtime so NotProton games use
    /// the exact same FSR 4 + ANR build and live `panel.conf`/`fg-settings.conf` controls.
    @discardableResult
    static func stageNotProtonRow(_ on: Bool, root: URL?, profile: String, sharpness: Double, rcas: Bool) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: Engine.notproton.path) else { return false }
        guard on, let root, runtimeReady(root: root) else {
            try? fm.removeItem(at: notProtonRow)
            return false
        }
        let canonical = root.canonicalPath
        let fwPath = redirectFramework(root: root).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path
        let fgSettings = root.appendingPathComponent("dist/crossover/fg-settings.conf").path
        let hookLog = hookLogFile(root: root).path
        let sharp = String(format: "%.2f", min(1.0, max(0.0, sharpness)))
        var envLines = [
            "env = D3DMETAL_FRAMEWORK_PATH=\(fwPath)",
            "env = FSR4_ROOT=\(canonical)",
            "env = FSR4_REPLACE=1",
            "env = FSR4_VERSION=4.1.2",
            "env = FSR4_PROFILE=\(profile)",
            "env = FSR4_SHARPNESS=\(sharp)",
            "env = FSR4_RCAS=\(rcas ? "1" : "0")",
            "env = FSR4_FG_SETTINGS=\(fgSettings)",
            "env = FSR4_HOOK_LOG=\(hookLog)",
            "env = D3DM_ENABLE_METALFX=1",
        ]
        if let anr = anrRuntime(root: root) {
            envLines.append("env = FSR4_ANR_RUNTIME=\(anr.path)")
        }
        let row = ([
            "[NOTPROTON_MGF_FSR4]",
            "label = FSR 4 Super Resolution (MacGameFix)",
            "group = MacGameFix / Graphics",
            "description = Replaces MetalFX temporal upscaling with FSR 4 using MacGameFix's shared runtime (live panel.conf controls)",
            "section = graphics",
            "on = 1",
            "requires = \(hookDylib(root: root).path)",
        ] + envLines).joined(separator: "\n") + "\n"
        try? fm.createDirectory(at: notProtonRow.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? String(contentsOf: notProtonRow, encoding: .utf8)) != row else { return false }
        return (try? row.write(to: notProtonRow, atomically: true, encoding: .utf8)) != nil
    }

    struct UpstreamStatus: Equatable, Sendable {
        let repoPath: String
        let localRevision: String
        let behindCount: Int
        let latestTag: String?
        let error: String?
    }

    static var defaultSourceRepo: URL {
        if let env = ProcessInfo.processInfo.environment["MGF_FSR4_SRC"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath).canonicalURL
        }
        return Paths.home.appendingPathComponent("Developer/fsr4-native-macos").canonicalURL
    }

    /// Checks whether the local `fsr4-native-macos` checkout is behind `origin/main`.
    static func checkUpstreamStatus(repo: URL = defaultSourceRepo) -> UpstreamStatus {
        guard FileManager.default.fileExists(atPath: repo.appendingPathComponent(".git").path) else {
            return UpstreamStatus(repoPath: repo.path, localRevision: "", behindCount: 0, latestTag: nil,
                                  error: "Local fsr4-native-macos git checkout not found at \(repo.path).")
        }
        _ = ProcessRunner.run("/usr/bin/git", ["-C", repo.path, "fetch", "--tags", "--quiet"])
        let localDesc = ProcessRunner.run("/usr/bin/git", ["-C", repo.path, "describe", "--tags", "--always"]).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let behindRes = ProcessRunner.run("/usr/bin/git", ["-C", repo.path, "rev-list", "--count", "HEAD..origin/main"])
        let behind = Int(behindRes.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        let latestTag = ProcessRunner.run("/usr/bin/git", ["-C", repo.path, "describe", "--tags", "--abbrev=0", "origin/main"]).output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return UpstreamStatus(
            repoPath: repo.path,
            localRevision: localDesc,
            behindCount: behind,
            latestTag: latestTag.isEmpty ? nil : latestTag,
            error: behindRes.status == 0 ? nil : "Could not compare against origin/main."
        )
    }

    /// Runs `app/build-fsr4.py` (when available) to pull upstream `fsr4-native-macos`,
    /// rebuild from source, and restage `~/Library/Application Support/fsr4-native-macos`.
    static func rebuildFromSource(repo: URL = defaultSourceRepo) -> (ok: Bool, message: String) {
        let candidates = [
            Paths.home.appendingPathComponent("Developer/MacGameFix/app/build-fsr4.py"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("app/build-fsr4.py"),
        ]
        guard let script = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            return (false, "Could not locate app/build-fsr4.py to rebuild FSR 4 from source.")
        }
        let res = ProcessRunner.run("/usr/bin/python3", [script.path], environment: [
            "MGF_FSR4_SRC": repo.path,
            "MGF_FSR4_SKIP_TESTS": "1",
        ])
        let lines = res.output.split(separator: "\n").map(String.init)
        if res.status == 0 {
            let summary = lines.last(where: { $0.contains("Staged FSR 4") }) ?? "FSR 4 rebuilt and staged from source."
            appendLog(summary)
            return (true, summary.trimmingCharacters(in: .whitespaces))
        }
        let detail = lines.suffix(4).joined(separator: " ")
        appendLog("FSR 4 source rebuild failed: \(detail)")
        return (false, detail.isEmpty ? "FSR 4 rebuild failed (exit \(res.status))." : detail)
    }
}
