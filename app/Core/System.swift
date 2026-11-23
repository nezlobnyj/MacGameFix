// Shared system utilities: POSIX I/O, process execution, key-value parsing, and hashing.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

struct TextError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

// MARK: - POSIX I/O

enum POSIXIO {
    /// Reads a regular file without following symlinks (`O_NOFOLLOW`), failing closed
    /// on symlinks, non-regular files, oversized payloads, or any I/O error.
    static func readRegularFileNoFollow(_ url: URL, maxBytes: Int = 128 * 1024 * 1024) -> Data? {
        try? readRegularFileNoFollowImpl(url, maxBytes: maxBytes, allowMissing: false)
    }

    /// Throwing variant for persistence layers: returns `nil` only on `ENOENT`, and
    /// throws `FileLock.Failure` on symlinks, non-regular files, oversized payloads, or I/O errors.
    static func readRegularFileNoFollowThrowing(_ url: URL, maxBytes: Int = 64 * 1024 * 1024) throws -> Data? {
        try readRegularFileNoFollowImpl(url, maxBytes: maxBytes, allowMissing: true)
    }

    private static func readRegularFileNoFollowImpl(_ url: URL, maxBytes: Int, allowMissing: Bool) throws -> Data? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if allowMissing && errno == ENOENT { return nil }
            throw FileLock.Failure.open(url.path, errno)
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= Int64(maxBytes) else {
            throw FileLock.Failure.io(url.path, errno != 0 ? errno : EFTYPE)
        }
        let total = Int(st.st_size)
        var data = Data(count: total)
        var offset = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return total == 0 }
            while offset < total {
                let n = read(fd, base.advanced(by: offset), total - offset)
                if n > 0 { offset += n }
                else if n == 0 { return false }
                else if errno == EINTR { continue }
                else { return false }
            }
            return true
        }
        guard ok else {
            throw FileLock.Failure.io(url.path, errno != 0 ? errno : EIO)
        }
        var extra: UInt8 = 0
        guard read(fd, &extra, 1) == 0 else {
            throw FileLock.Failure.io(url.path, errno != 0 ? errno : EIO)
        }
        return data
    }

    /// Writes all bytes in `data` to `fd`, retrying on `EINTR`.
    static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return data.isEmpty }
            var offset = 0
            while offset < data.count {
                let n = write(fd, base.advanced(by: offset), data.count - offset)
                if n > 0 { offset += n }
                else if n < 0 && errno == EINTR { continue }
                else { return false }
            }
            return true
        }
    }

    /// Reads a bounded regular file, returning empty `Data()` if absent.
    static func readBoundedFile(_ url: URL, maxBytes: Int, tooLargeMessage: String) throws -> Data {
        guard FileManager.default.fileExists(atPath: url.path) else { return Data() }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              ((attributes[.size] as? NSNumber)?.intValue ?? (maxBytes + 1)) <= maxBytes else {
            throw TextError(message: tooLargeMessage)
        }
        return try Data(contentsOf: url)
    }
}

// MARK: - Process Execution & System Queries

enum ProcessRunner {
    struct Result {
        let status: Int32
        let output: String
    }

    /// Runs an executable synchronously, draining its output pipe BEFORE waiting for exit
    /// to avoid pipe buffer deadlocks.
    static func run(_ executable: String, _ arguments: [String],
                    environment extra: [String: String] = [:],
                    mergeStderr: Bool = true,
                    inheritEnvironment: Bool = true) -> Result {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        if inheritEnvironment || !extra.isEmpty {
            var env = inheritEnvironment ? ProcessInfo.processInfo.environment : [:]
            for (k, v) in extra { env[k] = v }
            proc.environment = env
        }
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = mergeStderr ? pipe : FileHandle.nullDevice
        do { try proc.run() } catch { return Result(status: -1, output: error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return Result(status: proc.terminationStatus, output: text)
    }

    @discardableResult
    static func runSilent(_ executable: String, _ arguments: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return -1 }
        proc.waitUntilExit()
        return proc.terminationStatus
    }

    /// Runs an executable with a hard timeout; kills the child if it stalls.
    static func runWithTimeout(_ executable: String, _ arguments: [String],
                               timeout: TimeInterval,
                               environment extra: [String: String] = [:]) -> String? {
        let process = Process(), pipe = Pipe(), ended = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if !extra.isEmpty {
            var environment = ProcessInfo.processInfo.environment
            for (k, v) in extra { environment[k] = v }
            process.environment = environment
        }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in ended.signal() }
        do { try process.run() } catch { return nil }
        if ended.wait(timeout: .now() + timeout) == .timedOut {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data.prefix(16384), as: UTF8.self)
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func appleScriptEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Executes a shell command with administrator privileges via `/usr/bin/osascript`.
    /// Returns `nil` on success, `"Cancelled."` on user cancel (-128), or an error message.
    static func runElevated(command: String, prompt: String, failureMessage: String) -> String? {
        let literal = appleScriptEscape(command)
        let promptLiteral = appleScriptEscape(prompt)
        let result = run("/usr/bin/osascript", [
            "-e",
            "do shell script \"\(literal)\" with prompt \"\(promptLiteral)\" with administrator privileges"
        ])
        guard result.status != 0 else { return nil }
        if result.output.contains("-128") { return "Cancelled." }
        return result.output.isEmpty ? failureMessage : result.output
    }

    /// Returns the raw `ps -axo args=` command-line table, or `nil` if `ps` failed.
    static func runningCommands() -> String? {
        let result = run("/bin/ps", ["-axo", "args="], mergeStderr: false)
        return result.status == 0 ? result.output : nil
    }

    /// Reads a string sysctl directly via `sysctlbyname` without spawning a subprocess.
    static func sysctlString(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var value = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return "" }
        return String(cString: value)
    }
}

// MARK: - Streaming Subprocess Execution

/// Collects bytes into lines across reads. A read can end in the middle of a
/// line, and handing that half to the log splits one message into two.
final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func take(_ chunk: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        var lines: [String] = []
        while let nl = data.firstIndex(of: 0x0A) {
            let line = data[data.startIndex..<nl]
            lines.append(String(decoding: line, as: UTF8.self))
            data.removeSubrange(data.startIndex...nl)
        }
        return lines
    }

    func flush() -> String? {
        lock.lock(); defer { lock.unlock() }
        guard !data.isEmpty else { return nil }
        defer { data.removeAll() }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Runs a command, delivering each output line as it arrives, and returns the
/// exit status (-1 when it could not be started).
func runStreaming(_ executable: String, _ arguments: [String],
                  stdin: Data? = nil,
                  environment extra: [String: String],
                  onLine: @escaping @Sendable (String) -> Void) async -> Int32 {
    await withCheckedContinuation { (cont: CheckedContinuation<Int32, Never>) in
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        // The installers phrase their advice for a window rather than a
        // terminal when this is set -- and bottles.sh then insists on being told
        // which prefix, which is the behaviour wanted from any program.
        env["MGVF_FRONTEND"] = "app"
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        for (k, v) in extra { env[k] = v }
        proc.environment = env

        let inPipe = stdin != nil ? Pipe() : nil
        if let inPipe { proc.standardInput = inPipe }
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        let buffer = LineBuffer()
        // The process can end before its last lines are read from the pipe, and
        // ending the run there lost them: with a game running on the Mac, 11
        // runs in 200 of a two-line script, and 9 --status runs in 30 of an
        // installed fix, read as "Cannot be fixed here" (measured 2026-10-23).
        // The run ends once the process has exited and the pipe is read to its
        // end, or a second after the exit, for a program the installer started
        // that keeps the pipe open.
        let end = RunEnd()
        @Sendable func finish() {
            guard let code = end.finished() else { return }
            pipe.fileHandleForReading.readabilityHandler = nil
            if let tail = buffer.flush(), !tail.isEmpty { onLine(tail) }
            cont.resume(returning: code)
        }
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { handle.readabilityHandler = nil; end.read(); finish(); return }
            for line in buffer.take(chunk) { onLine(line) }
        }
        proc.terminationHandler = { finished in
            end.exited(finished.terminationStatus)
            finish()
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { end.read(); finish() }
        }
        do {
            try proc.run()
            if let stdin, let writeHandle = inPipe?.fileHandleForWriting {
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = fcntl(writeHandle.fileDescriptor, F_SETNOSIGPIPE, 1)
                    _ = POSIXIO.writeAll(stdin, to: writeHandle.fileDescriptor)
                    try? writeHandle.close()
                }
            }
        } catch {
            try? inPipe?.fileHandleForWriting.close()
            pipe.fileHandleForReading.readabilityHandler = nil
            proc.terminationHandler = nil
            onLine("could not start \(executable): \(error.localizedDescription)")
            cont.resume(returning: -1)
        }
    }
}

/// Whether a run is over: its process exited and its output read, in either
/// order, from the pipe's thread and the process's.
final class RunEnd: @unchecked Sendable {
    private let lock = NSLock()
    private var code: Int32?
    private var isRead = false
    private var done = false
    func exited(_ status: Int32) { lock.lock(); code = status; lock.unlock() }
    func read() { lock.lock(); isRead = true; lock.unlock() }
    /// The exit status, once, when both have come.
    func finished() -> Int32? {
        lock.lock(); defer { lock.unlock() }
        guard !done, isRead, let code else { return nil }
        done = true
        return code
    }
}

/// Lines collected from one run, safe to append from the pipe's thread.
final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ s: String) { lock.lock(); lines.append(s); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}

// MARK: - Key-Value Parsing & Hashing

enum KeyValueParser {
    /// Parses `"key" "value"` or `"key" = "value"` lines safely.
    static func quotedPairs(in text: String, lowercaseKeys: Bool = false) -> [(key: String, value: String)] {
        var pairs: [(key: String, value: String)] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            guard parts.count >= 4 else { continue }
            let rawKey = String(parts[1])
            let key = lowercaseKeys ? rawKey.lowercased() : rawKey
            pairs.append((key, String(parts[3])))
        }
        return pairs
    }

    static func firstValue(forKey key: String, in text: String, caseInsensitive: Bool = false) -> String? {
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            guard parts.count >= 4 else { continue }
            let k = String(parts[1])
            if caseInsensitive ? k.caseInsensitiveCompare(key) == .orderedSame : k == key {
                return String(parts[3])
            }
        }
        return nil
    }

    static func allValues(forKey key: String, in text: String) -> [String] {
        var out: [String] = []
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            if parts.count >= 4, parts[1] == key {
                out.append(String(parts[3]))
            }
        }
        return out
    }

    /// Keeps the first value seen per key (matching Steam ACF/VDF expectations).
    static func dictionary(in text: String, lowercaseKeys: Bool = false) -> [String: String] {
        var fields: [String: String] = [:]
        for (key, value) in quotedPairs(in: text, lowercaseKeys: lowercaseKeys) where fields[key] == nil {
            fields[key] = value
        }
        return fields
    }
}

enum FNV1a {
    static func hash64(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        return hash
    }
}
