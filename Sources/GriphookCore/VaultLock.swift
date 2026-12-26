import Foundation
import os

/// Serializes vault access between concurrent Griphook processes with `flock`,
/// and makes sure `bw lock` runs after a crash, a failure or a signal.
public final class VaultLock: Sendable {
    private struct State {
        var fd: Int32 = -1
        var unlocked = false
        var signalSources: [any DispatchSourceSignal] = []
    }

    let paths: Paths
    let bitwarden: Bitwarden
    /// A signal handler can release the lock while the main thread does.
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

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
        state.withLock { $0.fd = descriptor }
        // A marker left by a crashed run means bw may still be unlocked.
        if FileManager.default.fileExists(atPath: paths.unlockedMarker.path) {
            try? bitwarden.lock()
            try? FileManager.default.removeItem(at: paths.unlockedMarker)
        }
    }

    /// Records that the vault is about to be unlocked and installs SIGINT/SIGTERM cleanup.
    public func markUnlocking() throws {
        try writePrivateFile(Data("\(getpid())\n".utf8), to: paths.unlockedMarker)
        state.withLock { $0.unlocked = true }
        installSignalHandlers()
    }

    /// Runs `bw lock`, removes the marker and releases the flock. Safe to call twice, also at
    /// the same time: the first caller takes the state and cleans up.
    public func relock() {
        let held = state.withLockUnchecked { state in
            defer { state = State() }
            return state
        }
        if held.unlocked {
            try? bitwarden.lock()
            try? FileManager.default.removeItem(at: paths.unlockedMarker)
        }
        for source in held.signalSources { source.cancel() }
        if !held.signalSources.isEmpty {
            for sig in Self.signals { signal(sig, SIG_DFL) }
        }
        if held.fd >= 0 {
            flock(held.fd, LOCK_UN)
            close(held.fd)
        }
    }

    private static let signals = [SIGINT, SIGTERM, SIGHUP]

    private func installSignalHandlers() {
        for sig in Self.signals {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            source.setEventHandler { [weak self] in
                self?.relock()
                FileHandle.standardError.write(Data("Cancelled. No credentials were released.\n".utf8))
                exit(ExitCode.usageOrCancelled.rawValue)
            }
            state.withLockUnchecked { $0.signalSources.append(source) }
            source.resume()
        }
    }
}
