// Inter-process file locking, atomic writes, and installer lock.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation

// MARK: - Inter-process file locking & atomic writes

enum FileLock {
    enum Failure: LocalizedError {
        case directory(String, Int32)
        case open(String, Int32)
        case lock(String, Int32)
        case io(String, Int32)

        var errorDescription: String? {
            switch self {
            case .directory(let path, let err):
                return "Could not prepare directory for \(path): \(String(cString: strerror(err)))"
            case .open(let path, let err):
                return "Could not open \(path): \(String(cString: strerror(err)))"
            case .lock(let path, let err):
                return "Could not acquire lock \(path): \(String(cString: strerror(err)))"
            case .io(let path, let err):
                return "I/O failure writing \(path): \(String(cString: strerror(err)))"
            }
        }
    }

    private static let ioQueue = DispatchQueue(label: "io.github.macgamefix.file-lock",
                                               qos: .userInitiated,
                                               attributes: .concurrent)
    private static let tableLock = NSLock()
    private static var locks: [String: NSLock] = [:]

    private static func mutex(for path: String) -> NSLock {
        tableLock.lock()
        defer { tableLock.unlock() }
        if let existing = locks[path] { return existing }
        let created = NSLock()
        locks[path] = created
        return created
    }

    static func lockFile(for target: URL) -> URL {
        target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).lock")
    }

    static func openAndLockExclusive(at lockPath: URL) throws -> Int32 {
        do {
            try FileManager.default.createDirectory(at: lockPath.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        } catch {
            throw Failure.directory(lockPath.path, errno != 0 ? errno : EIO)
        }
        let fd = open(lockPath.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw Failure.open(lockPath.path, errno)
        }
        while flock(fd, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            let err = errno
            close(fd)
            throw Failure.lock(lockPath.path, err)
        }
        return fd
    }

    /// Acquires both an in-process mutex and an inter-process `flock(LOCK_EX)` on a dedicated
    /// `.lock` sibling file. Throws immediately if directory creation, `open()`, or `flock()` fails;
    /// never silently proceeds unlocked.
    static func withExclusiveLock<T>(for target: URL, lockURL: URL? = nil, _ body: () throws -> T) throws -> T {
        let lockPath = (lockURL ?? lockFile(for: target)).standardizedFileURL
        let m = mutex(for: lockPath.path)
        m.lock()
        defer { m.unlock() }
        let fd = try openAndLockExclusive(at: lockPath)
        defer {
            _ = flock(fd, LOCK_UN)
            close(fd)
        }
        return try body()
    }

    /// Asynchronous variant that waits on `flock(LOCK_EX)` on a dedicated GCD queue so callers
    /// never block Swift's cooperative thread pool.
    static func withExclusiveLockAsync<T>(for target: URL, lockURL: URL? = nil,
                                          _ body: @Sendable @escaping () throws -> T) async throws -> T {
        try await performIO { try withExclusiveLock(for: target, lockURL: lockURL, body) }
    }

    static func readJSON<Value: Decodable>(_ target: URL, defaultValue: @autoclosure () -> Value) throws -> Value {
        let data: Data
        do {
            data = try Data(contentsOf: target)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return defaultValue()
        }
        return try JSONDecoder().decode(Value.self, from: data)
    }

    static func updateJSON<Value: Codable>(_ target: URL, defaultValue: Value,
                                           _ mutate: (inout Value) -> Void) throws -> Value {
        try withExclusiveLock(for: target) {
            var value = try readJSON(target, defaultValue: defaultValue)
            mutate(&value)
            try atomicWrite(JSONEncoder().encode(value), to: target)
            return value
        }
    }

    static func performIO<Value>(_ work: @Sendable @escaping () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async { continuation.resume(with: Result(catching: work)) }
        }
    }

    /// Atomically replaces `target` via a unique sibling temp file (`O_EXCL | O_NOFOLLOW`),
    /// `fchmod`, `fsync`, and POSIX `rename(2)`.
    static func atomicWrite(_ data: Data, to target: URL, mode: mode_t = 0o600) throws {
        let parent = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let temp = parent.appendingPathComponent(".\(target.lastPathComponent).tmp-\(UUID().uuidString)")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard fd >= 0 else {
            throw Failure.open(temp.path, errno)
        }
        var cleanup = true
        defer { if cleanup { _ = unlink(temp.path) } }

        let wrote = POSIXIO.writeAll(data, to: fd)
        let writeErr = errno
        guard wrote else {
            close(fd)
            throw Failure.io(temp.path, writeErr != 0 ? writeErr : EIO)
        }
        if fchmod(fd, mode) != 0 {
            let err = errno
            close(fd)
            throw Failure.io(temp.path, err)
        }
        if fsync(fd) != 0 {
            let err = errno
            close(fd)
            throw Failure.io(temp.path, err)
        }
        if close(fd) != 0 {
            throw Failure.io(temp.path, errno)
        }
        if rename(temp.path, target.path) != 0 {
            throw Failure.io(target.path, errno)
        }
        cleanup = false
    }
}

// MARK: - Installer Lock

/// An exclusive lock on a file in MacGameFix's support folder, held for one
/// installer run. Acquires off Swift's cooperative pool and fails closed if
/// the lock file cannot be opened or locked.
final class InstallLock: @unchecked Sendable {
    enum Failure: LocalizedError {
        case directory(String, Int32)
        case open(String, Int32)
        case lock(String, Int32)

        var errorDescription: String? {
            switch self {
            case .directory(let path, let err):
                return "Could not prepare lock directory for \(path): \(String(cString: strerror(err)))."
            case .open(let path, let err):
                return "Could not open installer lock \(path): \(String(cString: strerror(err)))."
            case .lock(let path, let err):
                return "Could not acquire installer lock \(path): \(String(cString: strerror(err)))."
            }
        }
    }

    private static let lockQueue = DispatchQueue(label: "io.github.macgamefix.install-lock",
                                                 qos: .userInitiated,
                                                 attributes: .concurrent)
    private static let stateLock = NSLock()
    private static var heldCount = 0
    private static var releaseWaiters: [@Sendable () -> Void] = []

    /// Whether any `InstallLock` instance is currently held by this process.
    static var isHeldInProcess: Bool {
        stateLock.withLock { heldCount > 0 }
    }

    /// Invokes `body` immediately if no in-process install lock is active, or once
    /// the last in-process install lock is released.
    static func notifyWhenReleasedInProcess(_ body: @escaping @Sendable () -> Void) {
        let immediate: Bool = stateLock.withLock {
            if heldCount == 0 { return true }
            releaseWaiters.append(body)
            return false
        }
        if immediate { body() }
    }

    private let fdLock = NSLock()
    private var fd: Int32

    private init(fd: Int32) {
        self.fd = fd
    }

    private static func openAndLock() throws -> InstallLock {
        let lockFile = Paths.installLock.standardizedFileURL
        do {
            let fd = try FileLock.openAndLockExclusive(at: lockFile)
            stateLock.withLock { heldCount += 1 }
            return InstallLock(fd: fd)
        } catch let failure as FileLock.Failure {
            switch failure {
            case .directory(let p, let e): throw Failure.directory(p, e)
            case .open(let p, let e): throw Failure.open(p, e)
            case .lock(let p, let e), .io(let p, let e): throw Failure.lock(p, e)
            }
        }
    }

    /// Acquires the installer lock on a dedicated GCD queue so callers never
    /// block Swift's cooperative thread pool while waiting on `flock(LOCK_EX)`.
    static func acquire() async throws -> InstallLock {
        try await withCheckedThrowingContinuation { cont in
            lockQueue.async {
                cont.resume(with: Result { try openAndLock() })
            }
        }
    }

    /// Synchronous acquisition on the dedicated GCD queue for synchronous callers.
    static func acquireSync() throws -> InstallLock {
        try lockQueue.sync { try openAndLock() }
    }

    func release() {
        let closedFD: Int32 = fdLock.withLock {
            let current = fd
            fd = -1
            return current
        }
        guard closedFD >= 0 else { return }
        _ = flock(closedFD, LOCK_UN)
        close(closedFD)
        let waiters: [@Sendable () -> Void] = Self.stateLock.withLock {
            Self.heldCount = max(0, Self.heldCount - 1)
            guard Self.heldCount == 0 else { return [] }
            let list = Self.releaseWaiters
            Self.releaseWaiters.removeAll()
            return list
        }
        for waiter in waiters { waiter() }
    }

    deinit { release() }
}
