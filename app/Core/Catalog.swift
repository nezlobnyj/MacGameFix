// Game fix models, signed catalogs, and the installer runner.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import CryptoKit
import Darwin
import Foundation

// MARK: - Model

/// One title, as build-app.sh wrote it into games.json.
struct Game: Decodable, Identifiable, Hashable {
    let name: String
    let exe: String
    /// Other executables the title runs as (Mortal Kombat 11's DirectX 11 one);
    /// absent from catalogs older than the field.
    let alsoRuns: [String]?
    /// The logs the fix's DLL writes beside itself while the game runs, by name
    /// (an installer's MGVF-LOG line); absent from catalogs older than the field.
    let logs: [String]?
    /// The improvements (EnginePart) the fix needs in the CrossOver that runs the game,
    /// from the installer's MGVF-NEEDS line; absent from catalogs older than the field.
    let improvements: [String]?
    /// "registry" for a fix in the prefix that writes registry values alone; empty, or
    /// absent from older catalogs, for one that puts DLLs there too.
    let inPrefixWhat: String?
    /// The ways the fix can go in ("folder", "plugin"); absent for single-way installers.
    let ways: [String]?
    /// Default way when neither is installed ("folder" or "plugin").
    let wayFirst: String?
    /// Non-nil ("notproton") for a fix restricted to NotProton.
    let only: String?
    /// True when the fix installs NotProton plugin rows or launch options.
    let rows: Bool?
    let carrierDir: String
    let script: String
    let needsPrefix: Bool
    /// "prefix" for a fix whose DLLs go into the game's prefix and not its
    /// folder; "app" for one that changes a macOS game's own app; "folder", or
    /// absent in catalogs older than the field, for the rest.
    let scope: String?
    let symptom: String
    let backend: String
    let gptk: String
    /// A second toolkit generation measured working, beside `gptk`.
    let gptkAlso: String
    /// The CrossOver that ships the codec this title's videos need, or empty
    /// when it needs none. Stable 26.3 ships none of them.
    let codecShippedBy: String
    /// A CrossOver on which a fix that needs an engine of ours on 26.3 was
    /// measured needing none; empty otherwise.
    let engineFreeOn: String
    /// A Game Porting Toolkit from which the title plays without this fix.
    let notNeededFrom: String
    let why: String
    /// For a fix still being tested, who is testing it (the installer's MGVF-TESTING
    /// line); absent for a validated fix and from catalogs older than the field.
    let testing: String?
    /// WIP can have played evidence without claiming complete support.
    var supportStatus: String? = nil
    /// The work it stands on, as "name | url" (the installer's MGVF-CREDIT lines);
    /// absent from catalogs older than the field.
    let credits: [String]?
    /// Special instructions the user needs, as Markdown (the installer's MGVF-INSTRUCTIONS
    /// file); absent for most fixes and from catalogs older than the field.
    let instructions: String?
    /// For a fix installed only from the window, never by the agent, why (the installer's
    /// MGVF-BY-HAND line): one that works for minutes. Only in games.json's "byHand" table,
    /// which apps older than the field never read.
    var byHand: String? = nil

    var id: String { name }

    var hasRowWay: Bool { ways?.contains("plugin") == true }
    var notProtonOnly: Bool { only == "notproton" }
    var hasRows: Bool { rows == true }

    func places(among found: [Prefix]) -> [Prefix] {
        let kept = found.filter { $0.kind == .steamPlay }
        if notProtonOnly { return kept }
        return hasRows && !kept.isEmpty ? kept : found
    }

    /// NINJA GAIDEN 3's: its DLLs and overrides go into the prefix, a CrossOver
    /// bottle or a Steam Play prefix, and nothing into the game folder.
    var inPrefix: Bool { scope == "prefix" }

    /// Cyberpunk 2077's: a macOS game, whose executable the fix changes and
    /// whose app it signs again ad hoc. No Wine runs it.
    var inApp: Bool { scope == "app" }

    /// The improvements it needs, those this app knows.
    var neededParts: [EnginePart] { (improvements ?? []).compactMap(EnginePart.init(rawValue:)) }

    /// A fix in the prefix that puts DLLs there (NINJA GAIDEN 3's), not registry values alone.
    var prefixDLLs: Bool { inPrefix && inPrefixWhat != "registry" }

    /// Where the fix's part outside the game folder goes, said before the place.
    var prefixWhat: String { prefixDLLs ? "Its DLLs and overrides go into" : "Registry keys go into" }

    /// Is this folder this game? Identity is the shipping executable, looked for
    /// where these titles keep it: the folder itself, the carrier's folder (The
    /// Witcher 3 keeps both in bin/x64_dx12), and Unreal's
    /// <Project>/Binaries/Win64.
    func mainExecutable(in folder: URL) -> URL? {
        mainExecutable(in: folder, subdirectories: nil)
    }

    func mainExecutable(in folder: URL, subdirectories: [String]?) -> URL? {
        let fm = FileManager.default
        let direct = folder.appendingPathComponent(exe)
        if fm.fileExists(atPath: direct.path) { return direct }
        if !carrierDir.isEmpty {
            let carried = folder.appendingPathComponent(carrierDir).appendingPathComponent(exe)
            if fm.fileExists(atPath: carried.path) { return carried }
        }
        let subNames = subdirectories ?? ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        for subName in subNames where subName != "Engine" {
            let unreal = folder.appendingPathComponent(subName)
                .appendingPathComponent("Binaries/Win64").appendingPathComponent(exe)
            if fm.fileExists(atPath: unreal.path) { return unreal }
        }
        return nil
    }

    func isRooted(at folder: URL) -> Bool {
        mainExecutable(in: folder) != nil
    }

    func isRooted(at folder: URL, subdirectories: [String]?) -> Bool {
        mainExecutable(in: folder, subdirectories: subdirectories) != nil
    }

    /// Derive roots only from declared executable/layout information. No bottle crawl.
    func root(for executable: URL) -> URL? {
        guard ([exe] + (alsoRuns ?? [])).contains(where: { $0.caseInsensitiveCompare(executable.lastPathComponent) == .orderedSame }) else { return nil }
        let parent = executable.deletingLastPathComponent()
        var candidates: [URL] = []
        let components = carrierDir.split(separator: "/").map(String.init)
        if !components.isEmpty {
            var root = parent
            var matches = true
            for component in components.reversed() {
                if root.lastPathComponent.caseInsensitiveCompare(component) != .orderedSame { matches = false; break }
                root.deleteLastPathComponent()
            }
            if matches { candidates.append(root) }
        }
        if parent.lastPathComponent.lowercased() == "win64",
           parent.deletingLastPathComponent().lastPathComponent.lowercased() == "binaries" {
            candidates.append(parent.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())
        }
        candidates.append(parent)
        return candidates.first { candidate in
            (carrierDir.isEmpty || FileManager.default.fileExists(atPath: candidate.appendingPathComponent(carrierDir).path))
                && isRooted(at: candidate)
        }?.canonicalURL
    }

    /// Whose work the fix is, and for one being tested, that nobody has validated it
    /// yet: added to the game's help in Games.
    var aboutTesting: String {
        var text = ""
        let names = (credits ?? []).compactMap { $0.split(separator: "|").first?.trimmingCharacters(in: .whitespaces) }
        if !names.isEmpty { text += "\n\nBy " + ListFormatter.localizedString(byJoining: names) + "." }
        if let who = testing {
            text += "\n\nBeing tested" + (who.isEmpty ? "" : " by \(who)")
                + ": not validated yet. Say how it went with It Works… or Report."
        }
        return text
    }

    /// What the backend and toolkit fields mean to someone choosing settings.
    var requirementNote: String? {
        var parts: [String] = []
        if inApp { parts.append("macOS app; changes its executable") }
        switch backend {
        case "dxmt": parts.append("runs on DXMT")
        case "d3dmetal": parts.append("runs on D3DMetal")
        case "dxvk": parts.append("runs on DXVK")
        default: break
        }
        if !gptk.isEmpty {
            parts.append(gptkAlso.isEmpty ? "needs D3DMetal \(gptk)"
                                          : "needs D3DMetal \(gptk) or \(gptkAlso)")
        }
        if !codecShippedBy.isEmpty {
            parts.append("its videos need \(codecShippedBy), which ships their codec")
        }
        if !notNeededFrom.isEmpty {
            parts.append("not needed on D3DMetal \(notNeededFrom) or later; kept for earlier ones")
        }
        if !engineFreeOn.isEmpty {
            parts.append("needs \(engineFreeOn); stable CrossOver 26.3 needed MacGameVideoFix's engine, now archived")
        }
        for part in neededParts { parts.append("needs \(part.title) (Improvements)") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// Where a title's registry keys can go: a Steam Play prefix or a CrossOver
/// bottle. Both are a directory holding drive_c, which is what the installer
/// takes as MGVF_BOTTLE.
struct Prefix: Hashable, Identifiable, Sendable {
    enum Kind: Hashable, Sendable { case steamPlay, bottle }
    let kind: Kind
    let path: URL
    var id: String { path.path }
    var label: String {
        switch kind {
        case .steamPlay: return "Steam Play prefix (\(path.deletingLastPathComponent().lastPathComponent))"
        case .bottle: return "CrossOver bottle “\(path.lastPathComponent)”"
        }
    }
}

enum FixState: Equatable {
    case unknown, installed, outdated, absent, half, broken, noCarrier, noRecipe, blocked
    /// Its installer says the fix is not needed where the game runs now, and nothing of it is
    /// in place (a codec-only fix where MacGameFix's Video codecs row plays the videos).
    case notNeeded

    var label: String {
        switch self {
        case .unknown: return "…"
        case .installed: return "Installed"
        case .outdated: return "Update available"
        case .absent: return "Not installed"
        case .half: return "Needs repair (incomplete)"
        case .broken: return "Needs repair"
        case .noCarrier: return "Cannot be fixed here"
        case .noRecipe: return "No recipe for this build yet"
        case .blocked: return "Cannot be installed here"
        case .notNeeded: return "Not needed here"
        }
    }
}

/// One game found on disk.
struct Hit: Identifiable {
    let game: Game
    let folder: URL
    var prefixes: [Prefix] = []
    /// Where a fix that writes registry keys puts them: one or more of
    /// `prefixes`, each a run of its installer.
    var chosen: [Prefix] = []
    var state: FixState = .unknown
    /// The game's build, when its installer names it: a fix made for each build
    /// of the game says which one it found.
    var build: String?
    /// Why, in the installer's words, when it says so on a "Why:" line: what a
    /// fix for a macOS game's app gives for a row it cannot install.
    var note: String?
    /// "plugin" or "folder" when the installer supports multiple install ways.
    var way: String?
    var rowCan = false
    var rowWhy: String?
    var tool: String?
    var offersRowWay: Bool {
        guard game.hasRowWay else { return false }
        if game.notNeededFrom.isEmpty { return true }
        return tool?.hasPrefix("notproton-26") == true || way == "plugin"
    }
    var selected = false
    /// What went wrong the last time this game's fix was installed or removed.
    var outcome: String?
    var key: String { gameKey(folder, game.name) }

    var id: String { folder.path + "|" + game.name }

    /// Why no button may touch this row, in the user's terms.
    var blocker: String? {
        if state == .noCarrier {
            return "The installer found nothing in this folder for the fix to ride on."
        }
        if state == .notNeeded {
            return note ?? "The installer says the fix is not needed where the game runs now."
        }
        if state == .noRecipe {
            return "MacGameFix waits for a recipe for " + (build.map { "the game's build \($0)" } ?? "the game's new build")
                + "; a catalog update brings it."
        }
        // A fix for a macOS game's app that its installer will not install
        // here: an executable changed outside MacGameFix, patched or not, or a
        // Mac the fix is not for. Its installer says which, and what to do.
        if state == .blocked {
            return note ?? "The installer cannot install the fix here."
        }
        if state == .half && game.inApp {
            return note ?? "The executable was patched outside MacGameFix; nothing can be installed or removed here."
        }
        if game.needsPrefix && prefixes.isEmpty {
            return "No prefix for this game was found. Run it once with NotProton or CrossOver, then Scan again."
        }
        if game.needsPrefix && chosen.isEmpty {
            return game.prefixDLLs ? "Choose at least one place for its DLLs." : "Choose at least one place for its registry keys."
        }
        return nil
    }

    /// Whether Keep can be turned on: not for a row that is blocked, but for
    /// one waiting for a recipe, which the agent installs once it comes, and one
    /// not needed where the game runs now, which it puts back if that changes. A
    /// kept row can always be turned off.
    /// A fix installed only from the window (Game.byHand) is never kept.
    var keepable: Bool { game.byHand == nil && (blocker == nil || state == .noRecipe || state == .notNeeded) }

    /// Whether the row can be selected: one that is not blocked, and one
    /// waiting for a recipe, which Remove Selected may still clear of the
    /// copies kept for the game's earlier builds. Install skips it.
    var selectable: Bool { blocker == nil || state == .noRecipe }
}

// MARK: - The catalog in use

/// What a catalog of fixes carries: the installers and every file they name,
/// with games.json. The bundle holds one; a newer, verified one downloaded from
/// the releases replaces it without a new app (Automation.swift).
struct CatalogManifest: Codable, Equatable {
    /// When the catalog was built, in seconds: the newer one wins.
    var version: Int
    /// The app version it needs, for a catalog that asks more of the app.
    var minimumApp: String
    /// Every file, by name, with its SHA-256.
    var files: [String: String]
    /// In a release's catalog.json only: the SHA-256 of catalog.zip.
    var zipSHA256: String?
    /// What this catalog brings, a line for each thing, for the notice and the
    /// notification: fixes/WHATS-NEW.txt or engine/WHATS-NEW.txt as the build found it.
    /// A catalog from before 1.6.4 has none.
    var notes: String?
}

/// The three catalogs a release carries, each signed and versioned on its own, so
/// that new Wine modules for a new CrossOver come without touching the game
/// fixes, and the other way round, and a NotProton plugin without either. The fixes
/// and the Wine modules each have a setting for updates; the plugins follow the fixes'.
/// The plugins' catalog is from 2026-12-08: a release from before has none, and an app
/// from before does not look for it.
enum CatalogKind: String, CaseIterable {
    case fixes, modules, plugins

    /// The manifest's name, in the bundle and among a release's assets; the
    /// zip and the signature share the stem (catalog.zip, modules.json.sig).
    var stem: String {
        switch self {
        case .fixes: return "catalog"
        case .modules: return "modules"
        case .plugins: return "plugins"
        }
    }
    /// Where downloaded catalogs of this kind go, each under its version.
    var store: URL {
        switch self {
        case .fixes: return Paths.catalogs
        case .modules: return Paths.modules
        case .plugins: return Paths.plugins
        }
    }
    /// For the lines the agent and the window write.
    var noun: String {
        switch self {
        case .fixes: return "fixes"
        case .modules: return "Wine modules"
        case .plugins: return "NotProton plugins"
        }
    }
    /// What a catalog taken is called: "New fixes installed", "New Wine modules are ready".
    var news: String { "New " + noun }
}

enum Catalog {
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    static func manifest(in dir: URL, _ kind: CatalogKind = .fixes) -> CatalogManifest? {
        guard let data = Updater.readRegularFileNoFollow(dir.appendingPathComponent("\(kind.stem).json")) else { return nil }
        return try? JSONDecoder().decode(CatalogManifest.self, from: data)
    }

    /// The catalog to use: a downloaded one when it is present and newer than the bundle's
    /// (or corrupted/tampered, so callers fail closed), else the bundle's own.
    static func active(_ kind: CatalogKind = .fixes) -> (dir: URL, manifest: CatalogManifest?) {
        let bundled = Bundle.main.resourceURL ?? URL(fileURLWithPath: ".")
        let mine = manifest(in: bundled, kind)
        let currentLink = kind.store.appendingPathComponent("current")
        var linkSt = stat()
        if lstat(currentLink.path, &linkSt) == 0 {
            let current = currentLink.canonicalURL
            let storePath = kind.store.canonicalPath
            if !current.path.hasPrefix(storePath + "/") {
                return (current, nil)
            }
            let theirs = manifest(in: current, kind)
            if theirs == nil {
                return (current, nil)
            }
            if let theirs,
               theirs.version > (mine?.version ?? 0),
               !versionLess(appVersion, theirs.minimumApp) {
                return (current, theirs)
            }
        }
        return (bundled, mine)
    }

    /// The catalog's games: the validated ones, and with `testing` those still being
    /// tested too. Those are a table of their own, "testing", which an app older than
    /// the field never reads, so a fix nobody has validated reaches only someone who
    /// turned them on in Settings.
    /// The fixes installed only from the window are a table of their own too, "byHand", so that
    /// an app that would let it be kept never lists them.
    static func games(in dir: URL, testing: Bool = AutoSettings.load().testingFixes) -> [Game] {
        struct Table: Decodable { let games: [Game]; let testing: [Game]?; let byHand: [Game]? }
        guard let verified = Updater.loadVerifiedCatalog(dir: dir, kind: .fixes, assetFilter: { $0 == "games.json" }),
              let data = verified.files["games.json"] else { return [] }
        guard let table = try? JSONDecoder().decode(Table.self, from: data) else { return [] }
        let byHand = (table.byHand ?? []).filter { testing || $0.testing == nil }
        let more = (testing ? table.testing ?? [] : []) + byHand
        guard !more.isEmpty else { return table.games }
        return (table.games + more).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Dotted versions compared number by number: "1.10" is newer than "1.9".
    static func versionLess(_ a: String, _ b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q }
        }
        return false
    }
}

// MARK: - Signed catalogs

enum Updater {
    /// The key catalogs are signed with (Ed25519). Its private half stays with
    /// whoever publishes the releases; build-app.sh signs with it.
    static let publicKey = "Sbhi1/RDnZXimFuFHqskaAkEABp+Uuigo/uIscg19SU="
    static var releases: URL {
        let tag = Bundle.main.object(forInfoDictionaryKey: "MacGameFixPrereleaseTag") as? String ?? ""
        let suffix = tag.isEmpty ? "latest" : "tags/" + tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
        return URL(string: "https://api.github.com/repos/MathiasKowoll/MacGameFix/releases/" + suffix)!
    }

    enum Failure: LocalizedError {
        case missing(String), signature, hash(String), unsafe(String), app(String)
        var errorDescription: String? {
            switch self {
            case .missing(let s): return "the release has no \(s)"
            case .signature: return "catalog.json is not signed with MacGameFix's key"
            case .hash(let s): return "\(s) does not match the signed catalog"
            case .unsafe(let s): return "the catalog names a file it may not: \(s)"
            case .app(let v): return "the new fixes need MacGameFix \(v) or later"
            }
        }
    }

    /// Where the agent looks, and the key it trusts: the latest release and
    /// Updater.publicKey, unless a debug build names a folder and a test key.
    static var source: URL? {
        #if DEBUG
        ProcessInfo.processInfo.environment["MACGAMEFIX_CATALOG_SOURCE"].map { URL(fileURLWithPath: $0) }
        #else
        nil
        #endif
    }
    static var key: String {
        #if DEBUG
        ProcessInfo.processInfo.environment["MACGAMEFIX_CATALOG_PUBKEY"] ?? publicKey
        #else
        publicKey
        #endif
    }

    private static func validSignature(_ signature: Data, for manifestData: Data, key: String) -> Bool {
        guard let raw = Data(base64Encoded: key),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
        else { return false }
        let decoded = Data(base64Encoded: String(decoding: signature, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? signature
        return publicKey.isValidSignature(decoded, for: manifestData)
    }

    /// Reads a regular file without following symlinks (`O_NOFOLLOW`), failing closed
    /// on symlinks, non-regular files, oversized payloads, or any I/O error.
    static func readRegularFileNoFollow(_ url: URL, maxBytes: Int = 128 * 1024 * 1024) -> Data? {
        POSIXIO.readRegularFileNoFollow(url, maxBytes: maxBytes)
    }

    /// Writes verified in-memory bytes directly into an ephemeral private directory without following symlinks.
    private static func writeVerifiedFile(_ data: Data, to url: URL, mode: mode_t) -> Bool {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard POSIXIO.writeAll(data, to: fd), fchmod(fd, mode) == 0 else { return false }
        return true
    }

    /// Loads and cryptographically verifies a catalog directory (`O_NOFOLLOW` + Ed25519 + SHA-256)
    /// into memory immediately before reading/executing its contents. Fails closed on any error.
    static func loadVerifiedCatalog(dir: URL, kind: CatalogKind,
                                    assetFilter: ((String) -> Bool)? = nil,
                                    retainAssets: Bool = true)
        -> (manifest: CatalogManifest, files: [String: Data])? {
        let fm = FileManager.default
        let resolvedDir: URL
        if dir.lastPathComponent == "current" {
            let store = kind.store
            let resolvedStore = store.canonicalPath
            let candidate = dir.canonicalURL
            if dir.standardizedFileURL.path.hasPrefix(store.standardizedFileURL.path + "/") {
                guard candidate.path.hasPrefix(resolvedStore + "/") else { return nil }
            }
            resolvedDir = candidate
        } else {
            var dirSt = stat()
            guard lstat(dir.path, &dirSt) == 0, (dirSt.st_mode & S_IFMT) == S_IFDIR else { return nil }
            resolvedDir = dir.standardizedFileURL
        }
        var resolvedSt = stat()
        guard lstat(resolvedDir.path, &resolvedSt) == 0,
              (resolvedSt.st_mode & S_IFMT) == S_IFDIR else { return nil }

        let manifestFile = "\(kind.stem).json"
        let sigFile = "\(kind.stem).json.sig"
        guard let manifestData = readRegularFileNoFollow(resolvedDir.appendingPathComponent(manifestFile)),
              let manifest = try? JSONDecoder().decode(CatalogManifest.self, from: manifestData) else {
            return nil
        }
        guard !Catalog.versionLess(Catalog.appVersion, manifest.minimumApp) else { return nil }

        let isBundled = Bundle.main.resourceURL
            .map { $0.canonicalPath == resolvedDir.path } ?? false

        if !isBundled {
            guard let sigData = readRegularFileNoFollow(resolvedDir.appendingPathComponent(sigFile), maxBytes: 4096) else {
                return nil
            }
            var verifyKey = publicKey
            #if DEBUG
            if let pinned = readRegularFileNoFollow(resolvedDir.appendingPathComponent(".debug-pubkey"), maxBytes: 256) {
                let text = String(decoding: pinned, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { verifyKey = text }
            } else if ProcessInfo.processInfo.environment["MACGAMEFIX_CATALOG_PUBKEY"] != nil {
                verifyKey = key
            }
            #endif
            guard validSignature(sigData, for: manifestData, key: verifyKey) else { return nil }

            var allowed = Set(manifest.files.keys).union([manifestFile, sigFile])
            #if DEBUG
            allowed.insert(".debug-pubkey")
            #endif
            guard let present = try? fm.contentsOfDirectory(atPath: resolvedDir.path),
                  Set(present).isSubset(of: allowed) else { return nil }
        }

        var loaded: [String: Data] = [:]
        for (name, sum) in manifest.files {
            if let assetFilter, !assetFilter(name) { continue }
            guard !name.contains("/"), !name.hasPrefix("."), name != manifestFile, name != sigFile else { return nil }
            guard let data = readRegularFileNoFollow(resolvedDir.appendingPathComponent(name)),
                  hex(SHA256.hash(data: data)) == sum else { return nil }
            if retainAssets { loaded[name] = data }
        }
        return (manifest, loaded)
    }

    /// Re-verifies an on-disk catalog before trusting any manifests or assets in it.
    static func verifyInstalled(dir: URL, kind: CatalogKind, manifest: CatalogManifest? = nil) -> Bool {
        guard let verified = loadVerifiedCatalog(dir: dir, kind: kind, retainAssets: false) else { return false }
        if let manifest { return verified.manifest == manifest }
        return true
    }

    /// Stages verified assets into a private `0700` directory and executes the verified
    /// script bytes directly over `/bin/bash -s` stdin without passing writable script paths.
    static func runVerifiedScript(named scriptName: String,
                                  in catalog: URL,
                                  kind: CatalogKind,
                                  assetFilter: ((String) -> Bool)? = nil,
                                  arguments: [String],
                                  environment: [String: String],
                                  onLine: @escaping @Sendable (String) -> Void) async -> Int32 {
        let filter: ((String) -> Bool)? = assetFilter.map { extraFilter in
            { $0 == scriptName || extraFilter($0) }
        }
        guard let verified = loadVerifiedCatalog(dir: catalog, kind: kind, assetFilter: filter),
              let rawScript = verified.files[scriptName] else {
            onLine("refused: could not verify \(scriptName) in \(kind.noun) catalog")
            return 1
        }
        guard let stageDir = stageVerifiedAssets(verified.files, excluding: scriptName, onError: onLine) else {
            return 1
        }
        defer { try? FileManager.default.removeItem(at: stageDir) }

        // Signed legacy installers use dirname "$0" to find their sibling assets.
        // Keep passing the verified script bytes directly to Bash.
        let shim = Data("""
        dirname() {
          if [ "${1:-}" = "$0" ] || { [ "${1:-}" = "--" ] && [ "${2:-}" = "$0" ]; }; then
            printf '%s\\n' "${MGVF_SCRIPT_DIR:-.}"
          else
            command dirname "$@"
          fi
        }

        """.utf8)
        var stdinData = Data(capacity: shim.count + rawScript.count)
        stdinData.append(shim)
        stdinData.append(rawScript)

        var env = environment
        env["MGVF_SCRIPT_DIR"] = stageDir.path
        return await runStreaming("/bin/bash", ["-s", "--"] + arguments, stdin: stdinData, environment: env, onLine: onLine)
    }

    /// Stages a verified catalog directory into a private `0700` folder for secondary consumers
    /// (such as `MGVF_MODULES`), returning `nil` if verification fails.
    static func stageVerifiedCatalog(dir: URL, kind: CatalogKind,
                                     assetFilter: ((String) -> Bool)? = nil) -> URL? {
        guard let verified = loadVerifiedCatalog(dir: dir, kind: kind, assetFilter: assetFilter) else { return nil }
        return stageVerifiedAssets(verified.files)
    }

    private static func stageVerifiedAssets(_ files: [String: Data], excluding scriptName: String? = nil,
                                            onError: (String) -> Void = { _ in }) -> URL? {
        let template = Paths.temporary.appendingPathComponent("mgf-stage-XXXXXX").path
        var path = template.utf8CString
        let directory = path.withUnsafeMutableBufferPointer { buffer -> String? in
            guard let base = buffer.baseAddress, let created = mkdtemp(base) else { return nil }
            return String(cString: created)
        }
        guard let directory else {
            onError("refused: could not prepare private staging folder")
            return nil
        }
        let stageDir = URL(fileURLWithPath: directory, isDirectory: true)
        for (name, data) in files where name != scriptName {
            let mode: mode_t = (name.hasSuffix(".sh") || !name.contains(".")) ? 0o700 : 0o644
            guard writeVerifiedFile(data, to: stageDir.appendingPathComponent(name), mode: mode) else {
                try? FileManager.default.removeItem(at: stageDir)
                onError("refused: could not stage verified asset \(name)")
                return nil
            }
        }
        return stageDir
    }

    /// The release's manifest of one kind, its signature checked, and where its zip is.
    private static func signedManifest(_ kind: CatalogKind, _ source: URL?, key: String) async throws
        -> (manifest: CatalogManifest, data: Data, signature: Data, zip: URL) {
        let (manifestURL, signatureURL, zipURL) = try await assets(kind, source)
        let manifestData = try await fetch(manifestURL)
        let signature = try await fetch(signatureURL)
        guard validSignature(signature, for: manifestData, key: key) else { throw Failure.signature }
        return (try JSONDecoder().decode(CatalogManifest.self, from: manifestData), manifestData, signature, zipURL)
    }

    private static func requireSupportedApp(for manifest: CatalogManifest) throws {
        guard !Catalog.versionLess(Catalog.appVersion, manifest.minimumApp) else {
            throw Failure.app(manifest.minimumApp)
        }
    }

    /// The version of a newer catalog this app can take and what it says it brings,
    /// its signature checked but nothing downloaded or installed; nil when the fixes
    /// are up to date.
    static func check(_ kind: CatalogKind = .fixes, from source: URL? = Updater.source,
                      publicKey key: String = Updater.key) async throws -> (version: Int, notes: String?)? {
        guard try await offers(kind, source) else { return nil }
        let (manifest, _, _, _) = try await signedManifest(kind, source, key: key)
        guard manifest.version > (Catalog.active(kind).manifest?.version ?? 0) else { return nil }
        try requireSupportedApp(for: manifest)
        return (manifest.version, manifest.notes)
    }

    /// Takes a newer catalog of one kind from the latest release, or from
    /// `source`: a folder holding catalog.json, catalog.json.sig and catalog.zip
    /// (modules.json and so on for the Wine modules), for the tests. Returns a
    /// line saying what happened.
    @discardableResult
    static func update(_ kind: CatalogKind = .fixes, from source: URL? = Updater.source,
                       publicKey key: String = Updater.key) async throws -> String {
        guard try await offers(kind, source) else {
            return "The \(kind.noun) are up to date (catalog \(Catalog.active(kind).manifest?.version ?? 0))."
        }
        let (manifest, manifestData, signatureData, zipURL) = try await signedManifest(kind, source, key: key)
        let active = Catalog.active(kind).manifest?.version ?? 0
        guard manifest.version > active else { return "The \(kind.noun) are up to date (catalog \(active))." }
        try requireSupportedApp(for: manifest)
        let zip = try await fetch(zipURL)
        guard hex(SHA256.hash(data: zip)) == manifest.zipSHA256 else { throw Failure.hash("\(kind.stem).zip") }

        let fm = FileManager.default
        let store = kind.store
        try fm.createDirectory(at: store, withIntermediateDirectories: true)
        let staging = store.appendingPathComponent(".staging-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        let zipFile = staging.appendingPathComponent("\(kind.stem).zip")
        try zip.write(to: zipFile)
        let files = staging.appendingPathComponent("files")
        guard ProcessRunner.runSilent("/usr/bin/ditto", ["-x", "-k", zipFile.path, files.path]) == 0 else {
            throw Failure.hash("\(kind.stem).zip")
        }

        // Exactly the files the signed catalog names, flat, each with its hash.
        let present = Set((try? fm.contentsOfDirectory(atPath: files.path)) ?? [])
        for name in present where manifest.files[name] == nil { throw Failure.unsafe(name) }
        for (name, sum) in manifest.files {
            guard !name.contains("/"), !name.hasPrefix("."), name != "\(kind.stem).json" else { throw Failure.unsafe(name) }
            guard let data = fm.contents(atPath: files.appendingPathComponent(name).path),
                  hex(SHA256.hash(data: data)) == sum else { throw Failure.hash(name) }
            if name.hasPrefix("install-") && name.hasSuffix(".sh") {
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: files.appendingPathComponent(name).path)
            }
        }
        try manifestData.write(to: files.appendingPathComponent("\(kind.stem).json"))
        try signatureData.write(to: files.appendingPathComponent("\(kind.stem).json.sig"))
        #if DEBUG
        if key != publicKey {
            let pinURL = files.appendingPathComponent(".debug-pubkey")
            try Data(key.utf8).write(to: pinURL)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pinURL.path)
        }
        #endif

        // Serialize catalog swaps across processes; never delete an existing verified version directory.
        let catalogLock = store.appendingPathComponent(".catalog.lock")
        try await FileLock.withExclusiveLockAsync(for: catalogLock, lockURL: catalogLock) {
            let fm = FileManager.default
            let target = store.appendingPathComponent(String(manifest.version))
            if loadVerifiedCatalog(dir: target, kind: kind, retainAssets: false) == nil {
                if fm.fileExists(atPath: target.path) {
                    let stale = staging.appendingPathComponent("stale-\(UUID().uuidString)")
                    try fm.moveItem(at: target, to: stale)
                }
                try fm.moveItem(at: files, to: target)
            }
            let link = store.appendingPathComponent(".current-\(UUID().uuidString)")
            guard symlink(String(manifest.version), link.path) == 0 else {
                throw Failure.missing("a place to put the catalog")
            }
            let currentLink = store.appendingPathComponent("current")
            guard rename(link.path, currentLink.path) == 0 else {
                _ = unlink(link.path)
                throw Failure.missing("a place to put the catalog")
            }
            // Keep the one before, for a look back; drop the rest.
            let versions = ((try? fm.contentsOfDirectory(atPath: store.path)) ?? [])
                .compactMap(Int.init).sorted(by: >)
            for old in versions.dropFirst(2) {
                try? fm.removeItem(at: store.appendingPathComponent(String(old)))
            }
        }
        return "\(kind.news) installed: catalog \(manifest.version)."
    }

    /// Whether the release has a catalog of this kind at all. One from before the plugins'
    /// catalog has none, which is nothing newer and no failure; a release without the fixes'
    /// or the modules' is still one.
    private static func offers(_ kind: CatalogKind, _ source: URL?) async throws -> Bool {
        guard kind == .plugins else { return true }
        let name = "\(kind.stem).json"
        if let source { return FileManager.default.fileExists(atPath: source.appendingPathComponent(name).path) }
        return try await release().assets.contains { $0.name == name }
    }

    private static func assets(_ kind: CatalogKind, _ source: URL?) async throws -> (URL, URL, URL) {
        let stem = kind.stem
        if let source {
            return (source.appendingPathComponent("\(stem).json"), source.appendingPathComponent("\(stem).json.sig"),
                    source.appendingPathComponent("\(stem).zip"))
        }
        let release = try await release()
        func named(_ n: String) throws -> URL {
            guard let a = release.assets.first(where: { $0.name == n }) else { throw Failure.missing(n) }
            return a.browser_download_url
        }
        return (try named("\(stem).json"), try named("\(stem).json.sig"), try named("\(stem).zip"))
    }

    /// A release as GitHub's API gives it: what the catalogs and the app (AppUpdate.swift)
    /// read of it.
    struct Release: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String?
        let html_url: URL?
        /// The release's notes, in Markdown.
        let body: String?
        let assets: [Asset]
    }

    private static let asked = NSLock()
    private static var answers: [URL: (at: Date, release: Release)] = [:]

    /// What GitHub says of a release, asked once for everything one pass wants of it:
    /// the answer is kept for a minute. An address without an account gets 60 answers
    /// an hour, and one GitHub answers with "not modified" counts as any other
    /// (measured 2026-11-17: x-ratelimit-used went from 2 to 3 on a 304).
    static func release(at url: URL = releases) async throws -> Release {
        if let kept = asked.withLock({ answers[url] }), Date().timeIntervalSince(kept.at) < 60 { return kept.release }
        let release = try JSONDecoder().decode(Release.self, from: try await fetch(url))
        asked.withLock { answers[url] = (Date(), release) }
        return release
    }

    static func fetch(_ url: URL) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf: url) }
        var request = URLRequest(url: url)
        request.setValue("MacGameFix/\(Catalog.appVersion)", forHTTPHeaderField: "User-Agent")
        // Nothing here is a session: a cookie a server sets is neither kept nor sent back.
        request.httpShouldHandleCookies = false
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.missing(url.lastPathComponent) }
        return data
    }

    static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    /// For the release: a catalog folder (the app's Resources) becomes
    /// catalog.zip, catalog.json naming every file and the zip's hash, and the
    /// signature of catalog.json with the private key at `keyFile`; modules.zip
    /// and the rest for the Wine modules.
    static func makeRelease(_ kind: CatalogKind = .fixes, from resources: URL, to out: URL, keyFile: URL,
                            version: Int, minimumApp: String, names: [String], notes: String? = nil) throws {
        let fm = FileManager.default
        let stem = kind.stem
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let flat = out.appendingPathComponent(stem)
        try? fm.removeItem(at: flat)
        try fm.createDirectory(at: flat, withIntermediateDirectories: true)
        var files: [String: String] = [:]
        for name in names {
            let data = try Data(contentsOf: resources.appendingPathComponent(name))
            try data.write(to: flat.appendingPathComponent(name))
            files[name] = hex(SHA256.hash(data: data))
        }
        let zip = out.appendingPathComponent("\(stem).zip")
        try? fm.removeItem(at: zip)
        _ = ProcessRunner.runSilent("/usr/bin/ditto", ["-c", "-k", flat.path, zip.path])
        try? fm.removeItem(at: flat)
        let manifest = CatalogManifest(version: version, minimumApp: minimumApp, files: files,
                                       zipSHA256: hex(SHA256.hash(data: try Data(contentsOf: zip))), notes: notes)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: out.appendingPathComponent("\(stem).json"))
        let keyText = try String(contentsOf: keyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw = Data(base64Encoded: keyText) else { throw Failure.signature }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
        try (try key.signature(for: manifestData)).base64EncodedString()
            .write(to: out.appendingPathComponent("\(stem).json.sig"), atomically: true, encoding: .utf8)
    }
}

// MARK: - One installer, from anywhere

enum Fixer {
    /// The installer's word for a folder: installed, outdated (an older build of
    /// the fix, which installing again replaces), absent, half, broken,
    /// noRecipe for a game build the fix has no recipe for yet, or blocked when
    /// it will not install here and says why; noCarrier when it found nothing
    /// there for the fix to ride on.
    static func status(_ game: Game, folder: URL, prefixes: [String], catalog: URL) async -> FixState {
        var states: [FixState] = []
        for prefix in installerPrefixes(game, prefixes) {
            states.append(await status(game, folder: folder, prefix: prefix, catalog: catalog))
        }
        return combined(states)
    }

    private static func installerPrefixes(_ game: Game, _ prefixes: [String]) -> [String?] {
        game.needsPrefix && !prefixes.isEmpty ? prefixes.map { $0 } : [nil]
    }

    /// One word for several prefixes: theirs when they agree; else a fix the
    /// installer could not place, one it will not install, one with no recipe
    /// for the game's build, a broken one, an older build, or a fix in some of
    /// them only.
    static func combined(_ states: [FixState]) -> FixState {
        guard let first = states.first else { return .unknown }
        if states.allSatisfy({ $0 == first }) { return first }
        if states.contains(.noCarrier) { return .noCarrier }
        if states.contains(.blocked) { return .blocked }
        if states.contains(.noRecipe) { return .noRecipe }
        if states.contains(.broken) { return .broken }
        if states.allSatisfy({ $0 == .installed || $0 == .outdated }) { return .outdated }
        return .half
    }

    static func status(_ game: Game, folder: URL, prefix: String?, catalog: URL) async -> FixState {
        await look(game, folder: folder, prefix: prefix, catalog: catalog).state
    }

    /// What an installer's --status says: the word, the game's build when it
    /// names it on a "Game build:" line, as one made for each build of the
    /// game does, and its reason when it gives one on a "Why:" line.
    struct Look {
        var state: FixState
        var build: String? = nil
        var note: String? = nil
        var way: String? = nil
        var rowCan = false
        var rowWhy: String? = nil
        var tool: String? = nil
    }

    static func look(_ game: Game, folder: URL, prefix: String?, catalog: URL) async -> Look {
        await statusRun(game, folder: folder, prefix: prefix, catalog: catalog).look
    }

    /// A prefix-based fix has an aggregate state; other fixes can report build details.
    static func look(_ game: Game, folder: URL, prefixes: [String], catalog: URL) async -> Look {
        if game.needsPrefix {
            return Look(state: await status(game, folder: folder, prefixes: prefixes, catalog: catalog))
        }
        return await look(game, folder: folder, prefix: nil, catalog: catalog)
    }

    /// --status as it ran, every line it wrote, and what look makes of them: for
    /// a fix's report, which carries the installer's whole answer.
    static func statusRun(_ game: Game, folder: URL, prefix: String?, catalog: URL) async -> (lines: [String], look: Look) {
        let out = Collected()
        let code = await run(game, folder: folder, prefix: prefix, catalog: catalog, ["--status"]) { out.add($0) }
        let lines = out.all
        return (lines, look(of: lines, code: code))
    }

    private static let installerStates: [String: FixState] = [
        "installed": .installed, "outdated": .outdated, "broken": .broken, "half": .half,
        "absent": .absent, "norecipe": .noRecipe, "blocked": .blocked, "notneeded": .notNeeded
    ]

    /// "norecipe" is the word of an installer made for each build of the game
    /// for a build it has no recipe for yet; "blocked", of one that will not
    /// install here, with its reason on the "Why:" line.
    private static func look(of output: [String], code: Int32) -> Look {
        let lines = output.map { $0.trimmingCharacters(in: .whitespaces) }
        func after(_ prefix: String) -> String? {
            lines.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        }
        let state = code == 0 ? lines.lazy.compactMap { installerStates[$0] }.first : nil
        var look = Look(state: state ?? .noCarrier, build: after("Game build: "), note: after("Why: "))
        look.way = after("way: ")
        look.tool = after("tool: ")
        if let row = after("plugin: ") {
            look.rowCan = row == "yes"
            if row.hasPrefix("no: ") { look.rowWhy = String(row.dropFirst(4)) }
        }
        return look
    }

    /// Runs the game's installer on its folder, holding the lock the app and the
    /// agent share, so the two never run an installer at once.
    /// The installer once for each prefix a fix that writes registry keys was
    /// given, stopping at the first that fails; once, for any other fix.
    /// An installer that takes minutes says how far it is, when asked to (MGVF_PROGRESS=1), with
    /// lines of "MGVF-PROGRESS <done> <total>". They go to `onProgress` as a fraction and never
    /// to `onLine`: whoever passes none simply does not see them.
    static func run(_ game: Game, folder: URL, prefixes: [String], catalog: URL, _ extra: [String],
                    onProgress: (@Sendable (Double) -> Void)? = nil,
                    onLine: @escaping @Sendable (String) -> Void) async -> Int32 {
        for prefix in installerPrefixes(game, prefixes) {
            let code = await run(game, folder: folder, prefix: prefix, catalog: catalog, extra,
                                 onProgress: onProgress, onLine: onLine)
            if code != 0 { return code }
        }
        return 0
    }

    /// "MGVF-PROGRESS <done> <total>" as a fraction from 0 to 1; nil for any other line.
    static func progress(_ line: String) -> Double? {
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "MGVF-PROGRESS", let done = Double(parts[1]),
              let total = Double(parts[2]), total > 0 else { return nil }
        return min(1, max(0, done / total))
    }

    static func run(_ game: Game, folder: URL, prefix: String?, catalog: URL, _ extra: [String],
                    onProgress: (@Sendable (Double) -> Void)? = nil,
                    onLine: @escaping @Sendable (String) -> Void) async -> Int32 {
        let lock: InstallLock
        do {
            lock = try await InstallLock.acquire()
        } catch {
            onLine("refused: \(error.localizedDescription)")
            return 1
        }
        defer { lock.release() }
        let modules = Catalog.active(.modules)
        var stagedModules: URL?
        defer { if let stagedModules { try? FileManager.default.removeItem(at: stagedModules) } }
        var modulesPath = modules.dir.path
        var linkSt = stat()
        if modules.manifest != nil || lstat(CatalogKind.modules.store.appendingPathComponent("current").path, &linkSt) == 0 {
            if game.script == "install-fh6-fix.sh" {
                guard let staged = Updater.stageVerifiedCatalog(dir: modules.dir, kind: .modules) else {
                    onLine("refused: could not verify Wine modules catalog")
                    return 1
                }
                stagedModules = staged
                modulesPath = staged.path
            } else {
                guard Updater.loadVerifiedCatalog(dir: modules.dir, kind: .modules, assetFilter: { _ in false }) != nil else {
                    onLine("refused: could not verify Wine modules catalog")
                    return 1
                }
            }
        }
        var env: [String: String] = ["MGVF_MODULES": modulesPath, "MGVF_PROGRESS": "1"]
        if game.needsPrefix, let prefix { env["MGVF_BOTTLE"] = prefix }
        // Where a fix that changes a game's app keeps its original.
        if game.inApp { env["MGVF_APP_BACKUP"] = Paths.appBackup.path }
        return await Updater.runVerifiedScript(named: game.script, in: catalog, kind: .fixes,
                                               arguments: [folder.path] + extra, environment: env) { line in
            if let fraction = progress(line) { onProgress?(fraction) } else { onLine(line) }
        }
    }
}

/// Is the game running? Under Wine its executable's name is in the command
/// line of the process that runs it, and a macOS game's is in its path.
func isRunning(_ game: Game, processSnapshot: String? = nil) -> Bool {
    guard let snapshot = processSnapshot ?? ProcessRunner.runningCommands() else { return false }
    let exes = ([game.exe] + (game.alsoRuns ?? [])).map { $0.lowercased() }
    return snapshot.lowercased()
        .split(separator: "\n").contains { line in exes.contains { line.contains($0) } }
}
