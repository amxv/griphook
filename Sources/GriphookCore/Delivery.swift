import Foundation

public let internalCleanupCommand = "__cleanup"

/// Checks a requested name against the file-name rules in the agent contract.
public func validateName(_ name: String) throws {
    if name.isEmpty { throw GriphookError.usage("Names cannot be empty.") }
    if name == "." || name == ".." || name.contains("/") || name.contains("\0") {
        throw GriphookError.usage("Invalid name \"\(name)\": names become file names, so they cannot contain / or be . or ..")
    }
    if name.utf8.count > 200 { throw GriphookError.usage("Name \"\(name.prefix(40))…\" is too long.") }
}

public func validateNames(_ names: [String]) throws {
    if names.isEmpty { throw GriphookError.usage("Name at least one credential, for example GITHUB_PASSWORD.") }
    var seen = Set<String>()
    for name in names {
        try validateName(name)
        if !seen.insert(name).inserted { throw GriphookError.usage("Duplicate name \(name).") }
    }
}

/// Private temporary directories handed to agents, and their auto-delete.
public struct Delivery: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// Writes one 0600 file per value into a fresh 0700 directory named
    /// `<deleteAt>-XXXXXX` and returns its path and deadline.
    public func write(_ values: [(name: String, value: String)], autoDeleteSeconds: Int, now: Date = Date()) throws -> (dir: URL, deleteAt: Date) {
        try ensurePrivateDirectory(root)
        sweepExpired(now: now)
        let deleteAt = now.addingTimeInterval(TimeInterval(autoDeleteSeconds))
        var template = Array(root.appendingPathComponent("\(Int(deleteAt.timeIntervalSince1970))-XXXXXX").path.utf8CString)
        guard let created = template.withUnsafeMutableBufferPointer({ mkdtemp($0.baseAddress!) }) else {
            throw GriphookError.io("could not create a private temporary directory")
        }
        let dir = URL(fileURLWithPath: String(cString: created), isDirectory: true)
        do {
            guard chmod(dir.path, 0o700) == 0 else { throw GriphookError.io("could not secure the temporary directory") }
            for (name, value) in values {
                try validateName(name)
                let path = dir.appendingPathComponent(name).path
                let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { throw GriphookError.io("could not create \(name)") }
                let bytes = Array(value.utf8)
                var offset = 0
                var failed = false
                while offset < bytes.count {
                    let n = bytes.withUnsafeBufferPointer { Darwin.write(fd, $0.baseAddress! + offset, bytes.count - offset) }
                    if n <= 0 { failed = true; break }
                    offset += n
                }
                if fchmod(fd, 0o600) != 0 { failed = true }
                if close(fd) != 0 { failed = true }
                if failed { throw GriphookError.io("could not write \(name)") }
            }
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return (dir, deleteAt)
    }

    /// Removes every session directory whose deadline has passed.
    public func sweepExpired(now: Date = Date()) {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        let nowSeconds = Int(now.timeIntervalSince1970)
        for entry in entries {
            guard let dash = entry.firstIndex(of: "-"), let deadline = Int(entry[..<dash]), deadline <= nowSeconds else { continue }
            try? FileManager.default.removeItem(at: root.appendingPathComponent(entry))
        }
    }

    /// Only directories directly inside the root may be removed.
    public func isSessionDir(_ dir: URL) -> Bool {
        let parent = dir.standardizedFileURL.deletingLastPathComponent().path
        let name = dir.standardizedFileURL.lastPathComponent
        return parent == root.standardizedFileURL.path && name != "." && name != ".." && name.contains("-")
    }

    public func remove(_ dir: URL) throws {
        guard isSessionDir(dir) else { throw GriphookError.io("refusing to remove a path outside Griphook's temporary root") }
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    /// Starts a detached `griphook __cleanup DIR DEADLINE` that outlives this process.
    /// It gets no stdio, so `$(griphook ask ...)` returns at once.
    public func scheduleCleanup(dir: URL, deleteAt: Date, executable: String = currentExecutablePath()) throws {
        let args = [executable, internalCleanupCommand, dir.path, String(Int(deleteAt.timeIntervalSince1970))]
        try spawnDetached(args)
    }

    /// Body of `griphook __cleanup DIR DEADLINE`.
    public func runCleanup(arguments: [String]) -> Int32 {
        guard arguments.count == 2, let deadline = Int(arguments[1]) else { return 2 }
        let dir = URL(fileURLWithPath: arguments[0], isDirectory: true)
        guard isSessionDir(dir) else { return 2 }
        let wait = TimeInterval(deadline) - Date().timeIntervalSince1970
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        do {
            try remove(dir)
            return 0
        } catch {
            return 1
        }
    }
}

/// The resolved path of the running executable (symlinks followed).
public func currentExecutablePath() -> String {
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size) + 1)
    guard _NSGetExecutablePath(&buffer, &size) == 0 else { return CommandLine.arguments[0] }
    let raw = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    guard let resolved = realpath(raw, nil) else { return raw }
    defer { free(resolved) }
    return String(cString: resolved)
}

/// Spawns a process in its own session with stdio on /dev/null and no other inherited descriptors.
func spawnDetached(_ args: [String]) throws {
    var attr: posix_spawnattr_t? = nil
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
    var actions: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    var cArgs = args.map { strdup($0) } + [nil]
    defer { cArgs.forEach { free($0) } }
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, args[0], &actions, &attr, &cArgs, environ)
    guard rc == 0 else { throw GriphookError.io("could not start auto-delete (\(String(cString: strerror(rc))))") }
}
