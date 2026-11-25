// Narrow AWDL suppression client. No rules, policy overrides or extra menu item.
// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import Darwin

enum AWDL {
    static let label = "io.github.macgamefix.awdl"
    static let socketPath = "/var/run/io.github.macgamefix.awdl.socket"
    static var bundled: URL? { Bundle.main.resourceURL?.appendingPathComponent("awdl/" + label) }
    static var helperInstalled: Bool { FileManager.default.fileExists(atPath: "/Library/PrivilegedHelperTools/" + label) }
    private static let queue = DispatchQueue(label: "io.github.macgamefix.awdl.client", qos: .utility)
    private static let lock = NSLock()
    private static var timer: DispatchSourceTimer?
    private static var line = "Checking helper…"
    static var status: String { lock.withLock { line } }
    private static func report(_ text: String) { lock.withLock { line = text } }

    /// Runs in the existing agent, also in the window when that agent is disabled.
    /// Both use current settings; neither keeps a stale copy of a suppression choice.
    static func start() {
        queue.async {
            guard timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now(), repeating: .seconds(3))
            source.setEventHandler { reconcile() }
            timer = source
            source.resume()
        }
    }
    static func refresh() { queue.async { reconcile() } }

    static func suppressionRequest(enabled: Bool, inGameModeOnly: Bool,
                                   activity: () -> GameMode.Activity) -> (suppress: Bool, reason: String) {
        guard enabled else { return (false, "Suppression is off; normal macOS AWDL behavior is allowed.") }
        guard inGameModeOnly else { return (true, "AWDL suppressed system-wide.") }
        switch activity() {
        case .on: return (true, "AWDL suppressed while macOS Game Mode is active.")
        case .off: return (false, "Waiting for Game Mode; normal macOS AWDL behavior is allowed.")
        case .checking, .unknown, .unavailable:
            return (false, "Game Mode status unavailable; AWDL suppression released for safety.")
        }
    }

    private static func reconcile() {
        let settings = AutoSettings.load()
        let (suppress, reason) = suppressionRequest(enabled: settings.suppressAWDL, inGameModeOnly: settings.gameMode) {
            GameMode.readPolicyStatus().activity
        }
        guard let result = exchange(suppress: suppress) else {
            report(helperInstalled
                   ? "Helper unavailable or client authorization needs repair. Install or repair the helper."
                   : "Helper not installed. " + (settings.suppressAWDL ? "Suppression is requested but is not active." : "Suppression is OFF."))
            return
        }
        if let error = result["error"] as? String, !error.isEmpty {
            report("Helper responded, but AWDL control failed: " + error)
        } else if result["version"] as? Int != 1 {
            report("Helper version is incompatible. Repair the helper.")
        } else if suppress && result["suppressed"] as? Bool != true {
            report("Helper responded, but suppression was not confirmed.")
        } else {
            let observed = !suppress && result["interfaceUp"] as? Bool == false
                ? " The interface is currently down; MacGameFix is not suppressing it." : ""
            report("Helper working. " + reason + observed)
        }
    }

    /// One byte command, bounded response. The daemon authenticates the kernel's
    /// peer audit token against a root-owned exact designated client requirement.
    private static func exchange(suppress: Bool) -> [String: Any]? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout.size(ofValue: noSignal)))
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        withUnsafeMutablePointer(to: &address.sun_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: capacity) { _ = strlcpy($0, socketPath, capacity) }
        }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else { return nil }
        var byte: UInt8 = suppress ? 0x31 : 0x30 // ASCII 1 enables suppression; 0 releases it.
        guard send(fd, &byte, 1, 0) == 1 else { return nil }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        while data.count < 4096 {
            let count = recv(fd, &buffer, min(buffer.count, 4096 - data.count), 0)
            if count == 0 { break }
            guard count > 0 else { return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
        guard !data.isEmpty, data.count < 4096 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Administrator authorization is requested only for installing/repairing.
    /// No privileged commands are accepted over the running service connection.
    static func repair() -> String? {
        guard let bundled, let executable = Bundle.main.executablePath else { return "This build has no AWDL helper." }
        let command = ProcessRunner.shellQuote(bundled.path) + " --install " + ProcessRunner.shellQuote(executable)
        return ProcessRunner.runElevated(
            command: command,
            prompt: "MacGameFix installs or repairs its AWDL suppression helper.",
            failureMessage: "AWDL helper installation failed."
        )
    }

    static func explanation(enabled: Bool, gameMode: Bool) -> String {
        if !enabled { return "OFF allows normal macOS AWDL behavior. AirDrop, AirPlay and related peer-to-peer services remain available." }
        return (gameMode
            ? "ON suppresses AWDL only while macOS reports Game Mode active. Outside Game Mode, normal AWDL behavior is restored. If Game Mode status is unavailable, suppression is released."
            : "ON suppresses AWDL system-wide, including outside games, because Game Mode integration is OFF.")
            + " AirDrop, AirPlay and related peer-to-peer features may be unavailable during suppression. The existing background agent keeps this working after the window closes; if MacGameFix stops, suppression expires within 12 seconds."
    }
}
