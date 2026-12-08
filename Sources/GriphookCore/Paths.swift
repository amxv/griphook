import Foundation

/// Locations of Griphook's private state. Tests point these elsewhere through
/// `GRIPHOOK_HOME` and `GRIPHOOK_TEMP_ROOT`.
public struct Paths: Sendable {
    public let stateDir: URL
    public let tempRoot: URL

    public init(stateDir: URL, tempRoot: URL) {
        self.stateDir = stateDir
        self.tempRoot = tempRoot
    }

    public static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> Paths {
        let state: URL
        if let override = environment["GRIPHOOK_HOME"], !override.isEmpty {
            state = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            state = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/griphook", isDirectory: true)
        }
        let temp: URL
        if let override = environment["GRIPHOOK_TEMP_ROOT"], !override.isEmpty {
            temp = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            let base = environment["TMPDIR"].flatMap { $0.isEmpty ? nil : $0 } ?? "/tmp"
            temp = URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent("griphook-\(getuid())", isDirectory: true)
        }
        return Paths(stateDir: state.standardizedFileURL, tempRoot: temp.standardizedFileURL)
    }

    public var bwAppData: URL { stateDir.appendingPathComponent("bw", isDirectory: true) }
    public var keyBlob: URL { stateDir.appendingPathComponent("se-key") }
    public var sealedMaster: URL { stateDir.appendingPathComponent("master.sealed") }
    public var index: URL { stateDir.appendingPathComponent("index.json") }
    public var config: URL { stateDir.appendingPathComponent("config.json") }
    public var vaultLock: URL { stateDir.appendingPathComponent("vault.lock") }
    public var unlockedMarker: URL { stateDir.appendingPathComponent("unlocked") }
}

/// Creates `dir` as a real (non-symlink) directory with mode 0700.
public func ensurePrivateDirectory(_ dir: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var info = stat()
    guard lstat(dir.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
        throw GriphookError.io("\(dir.path) is not a private directory")
    }
    guard info.st_uid == getuid() else {
        throw GriphookError.io("\(dir.path) is owned by another user")
    }
    if chmod(dir.path, 0o700) != 0 {
        throw GriphookError.io("could not secure \(dir.path)")
    }
}

/// Atomically writes `data` to `url` with mode 0600.
public func writePrivateFile(_ data: Data, to url: URL) throws {
    let temp = url.deletingLastPathComponent()
        .appendingPathComponent(".\(url.lastPathComponent).\(getpid()).\(UInt32.random(in: 0...UInt32.max))")
    let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw GriphookError.io("could not write \(url.lastPathComponent)") }
    var ok = true
    data.withUnsafeBytes { buffer in
        var offset = 0
        while offset < buffer.count {
            let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
            if written <= 0 { ok = false; break }
            offset += written
        }
    }
    if close(fd) != 0 { ok = false }
    guard ok, rename(temp.path, url.path) == 0 else {
        unlink(temp.path)
        throw GriphookError.io("could not write \(url.lastPathComponent)")
    }
}
