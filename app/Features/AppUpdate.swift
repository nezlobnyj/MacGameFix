// MacGameFix updating itself.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import CryptoKit
import Foundation
import Security

enum AppUpdate {
    /// A newer MacGameFix in the releases.
    struct Offer: Equatable {
        let version: String
        let zip: URL
        var sha256: String? = nil
        var sha256File: URL? = nil
        let page: URL?
        var notes: String? = nil
    }

    /// A downloaded app that passed every check, waiting to take this one's place.
    struct Ready {
        final class Cleanup: @unchecked Sendable {
            let staging: URL
            init(_ staging: URL) { self.staging = staging }
            deinit { try? FileManager.default.removeItem(at: staging) }
        }
        let version: String
        let app: URL
        let staging: URL
        private let cleanup: Cleanup

        init(version: String, app: URL, staging: URL) {
            self.version = version
            self.app = app
            self.staging = staging
            self.cleanup = Cleanup(staging)
        }
    }

    enum Failure: LocalizedError {
        case place(String), damaged, contents, signature(String), version(String, String), system(String)
        var errorDescription: String? {
            switch self {
            case .place(let why): return why
            case .damaged: return "the download does not match the release's checksum"
            case .contents: return "the download does not hold one app"
            case .signature(let why): return "the download is not signed as MacGameFix is: \(why)"
            case .version(let got, let want): return "the download is MacGameFix \(got), not \(want)"
            case .system(let v): return "the new MacGameFix needs macOS \(v) or later"
            }
        }
    }

    static let latest = URL(string: "https://api.github.com/repos/MathiasKowoll/MacGameFix/releases/latest")!

    static var source: URL {
        ProcessInfo.processInfo.environment["MACGAMEFIX_APP_SOURCE"]
            .map { URL(fileURLWithPath: $0).appendingPathComponent("release.json") } ?? latest
    }

    // MARK: The service

    static var service: (base: URL, secret: String)? {
        let env = ProcessInfo.processInfo.environment
        let given = env["MACGAMEFIX_APP_SOURCE"] == nil
            ? Bundle.main.object(forInfoDictionaryKey: "MacGameFixUpdatesBase") as? String : nil
        let base = env["MACGAMEFIX_UPDATES_BASE"] ?? given
        let secret = env["MACGAMEFIX_UPDATES_SECRET"]
            ?? Bundle.main.object(forInfoDictionaryKey: "MacGameFixUpdatesSecret") as? String
        guard let base, let secret, !secret.isEmpty, let url = URL(string: base), url.scheme != nil else { return nil }
        return (url, secret)
    }
    static let client = "Itsomax_MacGameFix_Updates"
    static let scope = "Itsomax.MacGameFix.AppReleases"

    static var saved: URL? {
        ProcessInfo.processInfo.environment["MACGAMEFIX_APP_SITE"].map { URL(fileURLWithPath: $0) }
    }

    private struct Row: Decodable {
        let version: String
        let downloadUrl: URL
        let sha256: String?
        let releaseUrl: URL?
        let notes: String?
    }

    private static let held = NSLock()
    private static var token: (value: String, until: Date)?

    private static func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        var request = request
        request.setValue("MacGameFix/\(Catalog.appVersion)", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    private static func bearer(_ service: (base: URL, secret: String), fresh: Bool = false) async throws -> String {
        if !fresh, let kept = held.withLock({ token }), kept.until > Date() { return kept.value }
        var request = URLRequest(url: service.base.appendingPathComponent("connect/token"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "grant_type", value: "client_credentials"),
                           URLQueryItem(name: "client_id", value: client),
                           URLQueryItem(name: "client_secret", value: service.secret),
                           URLQueryItem(name: "scope", value: scope)]
        request.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        struct Answer: Decodable { let access_token: String; let expires_in: Double? }
        let (status, body) = try await send(request)
        guard status == 200, let answer = try? JSONDecoder().decode(Answer.self, from: body) else {
            throw Updater.Failure.missing("a token from the service (\(status))")
        }
        held.withLock { token = (answer.access_token, Date().addingTimeInterval(max(0, (answer.expires_in ?? 0) - 120))) }
        return answer.access_token
    }

    private static func latestRow() async throws -> Row {
        if let saved { return try JSONDecoder().decode(Row.self, from: try Data(contentsOf: saved)) }
        guard let service else { throw Updater.Failure.missing("the service's address") }
        let url = service.base.appendingPathComponent("api/macgamefix/app-releases/latest")
        for fresh in [false, true] {
            var request = URLRequest(url: url)
            request.setValue("Bearer " + (try await bearer(service, fresh: fresh)), forHTTPHeaderField: "Authorization")
            let (status, body) = try await send(request)
            if status == 401, !fresh { continue }
            guard status == 200 else { break }
            return try JSONDecoder().decode(Row.self, from: body)
        }
        throw Updater.Failure.missing("an answer from the service")
    }

    private static func allowedDownload(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        #if DEBUG
        return scheme == "https" || scheme == "file"
        #else
        return scheme == "https"
        #endif
    }

    static func allowedPage(_ url: URL?) -> URL? {
        guard let url, url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    static func check(current: String = Catalog.appVersion) async throws -> Offer? {
        if saved != nil || service != nil, let row = try? await latestRow(),
           allowedDownload(row.downloadUrl) {
            guard Catalog.versionLess(current, row.version) else { return nil }
            return Offer(version: row.version, zip: row.downloadUrl, sha256: row.sha256?.lowercased(),
                         page: allowedPage(row.releaseUrl), notes: row.notes)
        }
        return try await checkGitHub(current: current)
    }

    static func checkGitHub(current: String = Catalog.appVersion) async throws -> Offer? {
        let release = try await Updater.release(at: source)
        guard let tag = release.tag_name else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard Catalog.versionLess(current, version) else { return nil }
        let name = "MacGameFix-\(version).zip"
        guard let zip = release.assets.first(where: { $0.name == name }),
              allowedDownload(zip.browser_download_url) else { return nil }
        let sha256File = release.assets.first {
            $0.name == name + ".sha256" && allowedDownload($0.browser_download_url)
        }?.browser_download_url
        return Offer(version: version, zip: zip.browser_download_url,
                     sha256File: sha256File,
                     page: allowedPage(release.html_url), notes: release.body)
    }

    static func whyNot(_ app: URL = Bundle.main.bundleURL) -> String? {
        if app.path.contains("/AppTranslocation/") {
            return "macOS is running this copy from a read-only place. Move MacGameFix to the Applications "
                + "folder and open it from there."
        }
        guard app.pathExtension == "app" else { return "This MacGameFix is not running from an app." }
        guard team(of: app) != nil else {
            return "This copy is not signed with a Developer ID, so it cannot tell whether a download is MacGameFix's."
        }
        let folder = app.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: folder.path) else {
            return "This account cannot change \(folder.path), where MacGameFix is."
        }
        return nil
    }

    static func team(of app: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              !team.isEmpty, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return team
    }

    static func verify(_ app: URL, identifier: String, team: String) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw Failure.signature("macOS cannot read it as an app")
        }
        let text = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
            + " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw Failure.signature("its requirement could not be written")
        }
        var error: Unmanaged<CFError>?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &error) == errSecSuccess else {
            let why = error.map { CFErrorCopyDescription($0.takeRetainedValue()) as String } ?? "its signature does not verify"
            throw Failure.signature(why)
        }
    }

    static func prepare(_ offer: Offer, for app: URL = Bundle.main.bundleURL,
                        current: String = Catalog.appVersion) async throws -> Ready {
        if let why = whyNot(app) { throw Failure.place(why) }
        guard let team = team(of: app), let identifier = Bundle(url: app)?.bundleIdentifier else {
            throw Failure.place("This copy's own signature could not be read.")
        }
        let fm = FileManager.default
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            let zip = try await Updater.fetch(offer.zip)
            var want = offer.sha256
            if want == nil, let sums = offer.sha256File {
                want = String(decoding: try await Updater.fetch(sums), as: UTF8.self)
                    .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).first.map { $0.lowercased() }
            }
            if let want {
                guard Updater.hex(SHA256.hash(data: zip)) == want else { throw Failure.damaged }
            }
            let file = staging.appendingPathComponent("update.zip")
            try zip.write(to: file)
            let unpacked = staging.appendingPathComponent("new")
            guard ProcessRunner.runSilent("/usr/bin/ditto", ["-x", "-k", file.path, unpacked.path]) == 0 else {
                throw Failure.damaged
            }
            try? fm.removeItem(at: file)

            let apps = ((try? fm.contentsOfDirectory(atPath: unpacked.path)) ?? []).filter { !$0.hasPrefix(".") }
            guard apps.count == 1, apps[0].hasSuffix(".app") else { throw Failure.contents }
            let new = unpacked.appendingPathComponent(apps[0])
            try verify(new, identifier: identifier, team: team)

            let plist = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
            let version = plist["CFBundleShortVersionString"] as? String ?? ""
            guard version == offer.version, Catalog.versionLess(current, version) else {
                throw Failure.version(version.isEmpty ? "of no version" : version, offer.version)
            }
            if let minimum = plist["LSMinimumSystemVersion"] as? String {
                let n = minimum.split(separator: ".").map { Int($0) ?? 0 }
                let wanted = OperatingSystemVersion(majorVersion: n.first ?? 0, minorVersion: n.count > 1 ? n[1] : 0,
                                                    patchVersion: n.count > 2 ? n[2] : 0)
                guard ProcessInfo.processInfo.isOperatingSystemAtLeast(wanted) else { throw Failure.system(minimum) }
            }
            return Ready(version: version, app: new, staging: staging)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    static func install(_ ready: Ready, over app: URL = Bundle.main.bundleURL) throws {
        let fm = FileManager.default
        let aside = ready.staging.appendingPathComponent("replaced.app")
        do {
            try fm.moveItem(at: app, to: aside)
        } catch {
            throw Failure.place("macOS did not let MacGameFix replace itself in "
                + "\(app.deletingLastPathComponent().path): \(error.localizedDescription)")
        }
        do {
            try fm.moveItem(at: ready.app, to: app)
        } catch {
            try? fm.moveItem(at: aside, to: app)
            throw Failure.place("The new MacGameFix could not be put in place, and the one that was there is "
                + "back: \(error.localizedDescription)")
        }
        try? fm.removeItem(at: ready.staging)
    }

    @MainActor
    static func relaunch(_ app: URL = Bundle.main.bundleURL) {
        AppLifetime.relaunching = true
        if LaunchAgent.enabled {
            try? LaunchAgent.enable(executable: app.appendingPathComponent("Contents/MacOS/MacGameFix").path)
        }
        let kept = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("MACGAMEFIX_") }
            .flatMap { ["--env", "\($0.key)=\($0.value)"] }
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "pid=\"$1\"; shift; while /bin/kill -0 \"$pid\" 2>/dev/null; do /bin/sleep 0.2; done; "
                                + "exec /usr/bin/open \"$@\"",
                            "sh", String(ProcessInfo.processInfo.processIdentifier)] + kept + [app.path]
        waiter.standardInput = FileHandle.nullDevice
        waiter.standardOutput = FileHandle.nullDevice
        waiter.standardError = FileHandle.nullDevice
        try? waiter.run()
        NSApp.terminate(nil)
    }
}
