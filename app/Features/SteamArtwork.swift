// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum SteamArtwork {
    struct Shortcut: Sendable {
        let configDirectory: URL
        let appname: String
        let exe: String
        let startDir: String
        let icon: String
        let launchOptions: String
        let isHidden: Bool
        let tags: [String]
        let appid: UInt32?
        let legacyGridId: UInt32

        var gridId: UInt32 {
            // Current clients persist the authoritative ID, which can differ from the legacy CRC.
            guard let appid, appid & 0x8000_0000 != 0 else { return legacyGridId }
            return appid
        }

        var runGameId: UInt64 { SteamArtwork.runGameId(gridId: gridId) }
    }

    struct StoreMatch: Decodable, Sendable {
        let appID: Int
        let name: String
        let tinyImage: String?

        private enum CodingKeys: String, CodingKey {
            case appID = "id"
            case name
            case tinyImage = "tiny_image"
        }
    }

    struct GameMetadata: Codable, Sendable {
        let shortDescription: String?
        let developers: [String]
        let genres: [String]
        let releaseDate: String?
        let headerImage: String?
    }

    struct ArtworkResult: Sendable {
        enum Asset: String, CaseIterable, Sendable {
            case poster, header, hero, logo

            fileprivate var remoteNames: [String] {
                switch self {
                case .poster: ["library_600x900_2x.jpg", "library_600x900.jpg"]
                case .header: ["header.jpg"]
                case .hero: ["library_hero.jpg"]
                case .logo: ["logo.png"]
                }
            }

            fileprivate var localSuffix: String {
                switch self {
                case .poster: "p.jpg"
                case .header: ".jpg"
                case .hero: "_hero.jpg"
                case .logo: "_logo.png"
                }
            }
        }

        let written: [Asset: URL]
        let missing: [Asset]
    }

    enum Failure: LocalizedError {
        case malformedShortcuts
        case invalidAppID
        case detailsUnavailable(Int)
        case badResponse(URL)
        case httpError(URL, Int)
        case invalidArtwork(URL)

        var errorDescription: String? {
            switch self {
            case .malformedShortcuts: "Invalid Steam shortcuts.vdf."
            case .invalidAppID: "Invalid Steam store app ID."
            case .detailsUnavailable(let id): "Steam has no store details for app \(id)."
            case .badResponse(let url): "Invalid response from \(url.absoluteString)."
            case .httpError(let url, let status): "HTTP \(status) from \(url.absoluteString)."
            case .invalidArtwork(let url): "Invalid artwork from \(url.absoluteString)."
            }
        }
    }

    static var steamDirectory: URL { Paths.home.appendingPathComponent("Library/Application Support/Steam") }

    static func crc32(_ bytes: some Sequence<UInt8>) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return ~crc
    }

    static func gridId(exe: String, appname: String) -> UInt32 {
        crc32((exe + appname).utf8) | 0x8000_0000
    }

    static func runGameId(gridId: UInt32) -> UInt64 {
        (UInt64(gridId) << 32) | 0x0200_0000
    }

    static func launchURL(steamAppID: String) -> URL? {
        guard let id = UInt32(steamAppID), id > 0, steamAppID == String(id) else { return nil }
        return URL(string: "steam://rungameid/\(id)")
    }

    static func launchURL(shortcut: Shortcut) -> URL? {
        URL(string: "steam://rungameid/\(shortcut.runGameId)")
    }

    fileprivate static func shortcutFiles(in steamDirectory: URL) -> [URL] {
        let userdata = steamDirectory.appendingPathComponent("userdata", isDirectory: true)
        let fm = FileManager.default
        let accounts = (try? fm.contentsOfDirectory(at: userdata, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return accounts.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { account in
            let name = account.lastPathComponent
            guard let id = UInt64(name), id > 0, name.utf8.allSatisfy({ (48...57).contains($0) }),
                  (try? account.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            let config = account.appendingPathComponent("config", isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: config.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            return config.appendingPathComponent("shortcuts.vdf")
        }
    }

    static func shortcuts(in steamDirectory: URL = steamDirectory) -> [Shortcut] {
        shortcutFiles(in: steamDirectory).flatMap { file -> [Shortcut] in
            guard let data = try? Data(contentsOf: file) else { return [] }
            return (try? parseShortcuts(data, configDirectory: file.deletingLastPathComponent())) ?? []
        }
    }

    static func parseShortcuts(_ data: Data, configDirectory: URL) throws -> [Shortcut] {
        try shortcuts(from: entries(in: data), configDirectory: configDirectory)
    }

    private static func shortcuts(from entries: [String: VDFValue], configDirectory: URL) -> [Shortcut] {
        numberedValues(entries).compactMap { value in
            guard let fields = value.object, let name = fields["appname"]?.bytes, !name.isEmpty else { return nil }
            let exe = fields["exe"]?.bytes ?? []
            let appid = fields["appid"]?.number
            guard !exe.isEmpty || (appid ?? 0) & 0x8000_0000 != 0 else { return nil }
            return Shortcut(
                configDirectory: configDirectory,
                appname: String(decoding: name, as: UTF8.self),
                exe: String(decoding: exe, as: UTF8.self),
                startDir: fields["startdir"]?.text ?? "",
                icon: fields["icon"]?.text ?? "",
                launchOptions: fields["launchoptions"]?.text ?? "",
                isHidden: (fields["ishidden"]?.number ?? 0) != 0,
                tags: numberedValues(fields["tags"]?.object ?? [:]).compactMap(\.text),
                appid: appid,
                legacyGridId: crc32(exe + name) | 0x8000_0000
            )
        }
    }

    private static func numberedValues(_ object: [String: VDFValue]) -> [VDFValue] {
        object.compactMap { entry -> (UInt32, VDFValue)? in
            guard let index = UInt32(entry.key) else { return nil }
            return (index, entry.value)
        }.sorted { $0.0 < $1.0 }.map(\.1)
    }

    fileprivate enum VDFValue {
        case map([String: VDFValue])
        case string(ArraySlice<UInt8>)
        case uint32(UInt32)
        case ignored

        var object: [String: VDFValue]? { if case .map(let value) = self { value } else { nil } }
        var bytes: ArraySlice<UInt8>? { if case .string(let value) = self { value } else { nil } }
        var text: String? { bytes.map { String(decoding: $0, as: UTF8.self) } }
        var number: UInt32? { if case .uint32(let value) = self { value } else { nil } }
    }

    private struct VDFReader {
        let bytes: [UInt8]
        var offset = 0

        mutating func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard count <= bytes.count - offset else { throw Failure.malformedShortcuts }
            let start = offset
            offset += count
            return bytes[start..<offset]
        }

        mutating func cString() throws -> ArraySlice<UInt8> {
            guard let end = bytes[offset...].firstIndex(of: 0) else { throw Failure.malformedShortcuts }
            let value = bytes[offset..<end]
            offset = end + 1
            return value
        }

        mutating func object(depth: Int = 0) throws -> [String: VDFValue] {
            guard depth < 8 else { throw Failure.malformedShortcuts }
            var values: [String: VDFValue] = [:]
            while true {
                let type = try take(1).first!
                if type == 0x08 { return values }
                let key = String(decoding: try cString(), as: UTF8.self).lowercased()
                switch type {
                case 0x00: values[key] = .map(try object(depth: depth + 1))
                case 0x01: values[key] = .string(try cString())
                case 0x02:
                    let field = try take(4)
                    let value = field.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << ($1.offset * 8) }
                    values[key] = .uint32(value)
                case 0x03, 0x04, 0x06:
                    _ = try take(4)
                    values[key] = .ignored
                case 0x07:
                    _ = try take(8)
                    values[key] = .ignored
                default: throw Failure.malformedShortcuts
                }
            }
        }
    }

    fileprivate static func entries(in data: Data) throws -> [String: VDFValue] {
        var reader = VDFReader(bytes: [UInt8](data))
        guard try reader.take(1).first == 0x00,
              String(decoding: try reader.cString(), as: UTF8.self).lowercased() == "shortcuts" else {
            throw Failure.malformedShortcuts
        }
        let entries = try reader.object()
        guard try reader.take(1).first == 0x08, reader.offset == data.count,
              entries.values.allSatisfy({ $0.object != nil }) else { throw Failure.malformedShortcuts }
        return entries
    }

    private static func storeURL(path: String, query: [URLQueryItem]) -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "store.steampowered.com"
        components.path = path
        components.queryItems = query
        // Steam form-decodes its query, so a literal plus must be escaped.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    static func searchStore(query: String) async throws -> [StoreMatch] {
        struct Response: Decodable { let items: [StoreMatch] }
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let url = storeURL(path: "/api/storesearch/", query: [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "l", value: "english"),
            URLQueryItem(name: "cc", value: "US"),
        ])
        let (data, _) = try await request(url)
        return try JSONDecoder().decode(Response.self, from: data).items
    }

    static func fetchDetails(appID: Int) async throws -> GameMetadata {
        struct Response: Decodable {
            struct Details: Decodable {
                struct Genre: Decodable { let description: String }
                struct Release: Decodable { let date: String? }
                let shortDescription: String?
                let developers: [String]?
                let genres: [Genre]?
                let releaseDate: Release?
                let headerImage: String?
            }
            let success: Bool
            let data: Details?
        }

        guard appID > 0, UInt32(exactly: appID) != nil else { throw Failure.invalidAppID }
        let key = String(appID)
        if let cached = await metadataCache.value(for: key) { return cached }
        let url = storeURL(path: "/api/appdetails", query: [URLQueryItem(name: "appids", value: key)])
        let (data, _) = try await request(url)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode([String: Response].self, from: data)[key]
        guard response?.success == true, let details = response?.data else { throw Failure.detailsUnavailable(appID) }
        let metadata = GameMetadata(
            shortDescription: details.shortDescription,
            developers: details.developers ?? [],
            genres: details.genres?.map(\.description) ?? [],
            releaseDate: details.releaseDate?.date,
            headerImage: details.headerImage
        )
        await metadataCache.store(metadata, for: key)
        return metadata
    }

    private static let metadataCache = MetadataCache()

    private actor MetadataCache {
        private var file: URL { Paths.support.appendingPathComponent("steam-metadata.json") }

        private func read() -> [String: GameMetadata] {
            guard let data = try? Data(contentsOf: file) else { return [:] }
            return (try? JSONDecoder().decode([String: GameMetadata].self, from: data)) ?? [:]
        }

        func value(for key: String) -> GameMetadata? { read()[key] }

        func store(_ metadata: GameMetadata, for key: String) {
            var entries = read()
            entries[key] = metadata
            // The store response remains usable if the local cache cannot be written.
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(entries).write(to: file, options: .atomic)
            } catch {}
        }
    }

    private static func request(_ url: URL, allowMissing: Bool = false) async throws -> (Data, Bool) {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw Failure.badResponse(url) }
        if allowMissing && (http.statusCode == 404 || http.statusCode == 410) { return (Data(), false) }
        guard (200..<300).contains(http.statusCode) else { throw Failure.httpError(url, http.statusCode) }
        return (data, true)
    }

    static func populateArtwork(for shortcut: Shortcut, steamAppID: Int) async throws -> ArtworkResult {
        guard steamAppID > 0, UInt32(exactly: steamAppID) != nil else { throw Failure.invalidAppID }
        let base = URL(string: "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(steamAppID)/")!
        var downloads: [(ArtworkResult.Asset, Data)] = []
        var missing: [ArtworkResult.Asset] = []

        for asset in ArtworkResult.Asset.allCases {
            var image: Data?
            for name in asset.remoteNames {
                let url = base.appendingPathComponent(name)
                let (data, found) = try await request(url, allowMissing: true)
                guard found else { continue }
                let signature: [UInt8] = asset == .logo
                    ? [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] : [0xFF, 0xD8, 0xFF]
                guard data.starts(with: signature) else { throw Failure.invalidArtwork(url) }
                image = data
                break
            }
            if let image { downloads.append((asset, image)) }
            else { missing.append(asset) }
        }

        var written: [ArtworkResult.Asset: URL] = [:]
        let grid = shortcut.configDirectory.appendingPathComponent("grid", isDirectory: true)
        if !downloads.isEmpty { try FileManager.default.createDirectory(at: grid, withIntermediateDirectories: true) }
        for (asset, data) in downloads {
            try Task.checkCancellation()
            let destination = grid.appendingPathComponent("\(shortcut.gridId)\(asset.localSuffix)")
            try data.write(to: destination, options: .atomic)
            written[asset] = destination
        }
        return ArtworkResult(written: written, missing: missing)
    }
}

// Native ports add their built app in the same format Steam uses. Preserve the
// existing bytes and append the entry only after validating all account files.
extension SteamShortcuts {
    struct Failure: Error { let text: String }

    static func run(app: URL) -> URL? {
        SteamArtwork.shortcuts().first { unquotedPath($0.exe) == app.path }
            .flatMap { SteamArtwork.launchURL(shortcut: $0) }
    }

    static func has(app: URL) -> Bool {
        SteamArtwork.shortcuts().contains { unquotedPath($0.exe) == app.path }
    }

    private static func unquotedPath(_ path: String) -> String {
        guard path.count >= 2, path.first == "\"", path.last == "\"" else { return path }
        return String(path.dropFirst().dropLast())
    }

    static func add(name: String, app: URL, tag: String = "MacGameFix") -> Result<Int, Failure> {
        let fm = FileManager.default
        guard fm.fileExists(atPath: app.path) else { return .failure(.init(text: "\(app.lastPathComponent) is missing.")) }
        guard !name.isEmpty, !name.utf8.contains(0), !tag.utf8.contains(0) else {
            return .failure(.init(text: "The shortcut name or tag is invalid."))
        }
        let files = SteamArtwork.shortcutFiles(in: SteamArtwork.steamDirectory)
        guard !files.isEmpty else { return .failure(.init(text: "Open Steam and sign in once before adding a shortcut.")) }
        guard !NotProtonHost.open().contains("Steam") else {
            return .failure(.init(text: "Quit Steam before adding a shortcut. Steam rewrites its shortcuts when it quits."))
        }

        var writes: [(file: URL, original: Data?, updated: Data)] = []
        do {
            for file in files {
                let original: Data?
                do { original = try Data(contentsOf: file) }
                catch CocoaError.fileReadNoSuchFile { original = nil }
                let data = original ?? Data([0x00] + Array("shortcuts".utf8) + [0x00, 0x08, 0x08])
                let entries = try SteamArtwork.entries(in: data)
                if entries.values.contains(where: { entry in
                    (entry.object?["exe"]?.text).map(unquotedPath) == app.path
                }) { continue }
                var index = entries.count
                while entries[String(index)] != nil { index += 1 }
                var updated = Data(data.dropLast(2))
                updated.append(contentsOf: entry(index: index, name: name, app: app, tag: tag))
                updated.append(contentsOf: [0x08, 0x08])
                writes.append((file, original, updated))
            }

            for write in writes {
                let backup = write.file.appendingPathExtension("mgf-backup")
                if let original = write.original, !fm.fileExists(atPath: backup.path) {
                    try original.write(to: backup, options: .atomic)
                }
                try write.updated.write(to: write.file, options: .atomic)
            }
            return .success(writes.count)
        } catch {
            return .failure(.init(text: error.localizedDescription))
        }
    }

    private static func entry(index: Int, name: String, app: URL, tag: String) -> [UInt8] {
        var bytes: [UInt8] = []
        func text(_ value: String) {
            bytes.append(contentsOf: value.utf8)
            bytes.append(0x00)
        }
        func string(_ key: String, _ value: String) {
            bytes.append(0x01)
            text(key)
            text(value)
        }
        func number(_ key: String, _ value: UInt32) {
            bytes.append(0x02)
            text(key)
            for shift in stride(from: 0, through: 24, by: 8) {
                bytes.append(UInt8(truncatingIfNeeded: value >> shift))
            }
        }
        var icon = ""
        if let bundle = Bundle(url: app), let name = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
           !name.isEmpty {
            let resource = (name as NSString).pathExtension.isEmpty ? name + ".icns" : name
            icon = bundle.url(forResource: resource, withExtension: nil)?.path ?? ""
        }
        let exe = "\"\(app.path)\""
        bytes.append(0x00)
        text(String(index))
        number("appid", SteamArtwork.gridId(exe: exe, appname: name))
        string("AppName", name)
        string("Exe", exe)
        string("StartDir", "\"\(app.deletingLastPathComponent().path)\"")
        string("icon", icon)
        string("ShortcutPath", "")
        string("LaunchOptions", "")
        number("IsHidden", 0)
        number("AllowDesktopConfig", 1)
        number("AllowOverlay", 1)
        number("OpenVR", 0)
        number("Devkit", 0)
        string("DevkitGameID", "")
        number("DevkitOverrideAppID", 0)
        number("LastPlayTime", 0)
        string("FlatpakAppID", "")
        bytes.append(0x00)
        text("tags")
        string("0", tag)
        bytes.append(contentsOf: [0x08, 0x08])
        return bytes
    }
}
