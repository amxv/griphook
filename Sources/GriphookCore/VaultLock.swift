import Foundation

/// Serializes vault access between concurrent Griphook processes with `flock`,
/// and makes sure `bw lock` runs after a crash, a failure or a signal.
public final class VaultLock: @unchecked Sendable {
    let paths: Paths
    let bitwarden: Bitwarden
    private var fd: Int32 = -1
    private let state = NSLock()
    private var unlocked = false
    private var signalSources: [DispatchSourceSignal] = []

    public init(paths: Paths, bitwarden: Bitwarden) {
        self.paths = paths
        self.bitwarden = bitwarden
    }

    /// Takes the lock. Calls `waiting` once if another process holds it.
    public func acquire(waiting: () -> Void = {}) throws {
        try ensurePrivateDirectory(paths.stateDir)
        let descriptor = open(paths.vaultLock.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw GriphookError.io("could not open vault.lock") }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            waiting()
            while flock(descriptor, LOCK_EX) != 0 {
                if errno != EINTR {
                    close(descriptor)
                    throw GriphookError.io("could not lock vault.lock")
                }
            }
        }
        fd = descriptor
        // A marker left by a crashed run means bw may still be unlocked.
        if FileManager.default.fileExists(atPath: paths.unlockedMarker.path) {
            try? bitwarden.lock()
            try? FileManager.default.removeItem(at: paths.unlockedMarker)
        }
    }

    /// Records that the vault is about to be unlocked and installs SIGINT/SIGTERM cleanup.
    public func markUnlocking() throws {
        try writePrivateFile(Data("\(getpid())\n".utf8), to: paths.unlockedMarker)
        state.lock()
        unlocked = true
        state.unlock()
        installSignalHandlers()
    }

    /// Runs `bw lock`, removes the marker and releases the flock. Safe to call twice.
    public func relock() {
        state.lock()
        let wasUnlocked = unlocked
        unlocked = false
        state.unlock()
        if wasUnlocked {
            try? bitwarden.lock()
            try? FileManager.default.removeItem(at: paths.unlockedMarker)
        }
        removeSignalHandlers()
        if fd >= 0 {
            flock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }
    }

    private func installSignalHandlers() {
        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler { [weak self] in
                self?.relock()
                FileHandle.standardError.write(Data("Cancelled. No credentials were released.\n".utf8))
                exit(ExitCode.usageOrCancelled.rawValue)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func removeSignalHandlers() {
        state.lock()
        let sources = signalSources
        signalSources = []
        state.unlock()
        for source in sources { source.cancel() }
        if !sources.isEmpty {
            for sig in [SIGINT, SIGTERM, SIGHUP] { signal(sig, SIG_DFL) }
        }
    }
}
