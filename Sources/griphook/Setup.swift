import AppKit
import Foundation
import GriphookCore

/// Human commands: setup, status, sync, reset. Plus the agent-facing search and timeout.
@MainActor
enum HumanCommands {
    static func stderr(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    static func die(_ error: Error) -> Never {
        let griphookError = (error as? GriphookError) ?? .io(error.localizedDescription)
        stderr(griphookError.description)
        exit(griphookError.exitCode.rawValue)
    }

    // MARK: setup

    static func setup(_ args: [String]) -> Never {
        var server: String?
        var policy = TouchIDPolicy.biometryCurrentSet
        var index = 0
        while index < args.count {
            switch args[index] {
            case "--server":
                guard index + 1 < args.count else { die(GriphookError.usage("--server needs a URL.")) }
                index += 1
                server = args[index]
            case "--allow-password":
                policy = .userPresence
            case "-h", "--help":
                print(Help.setup)
                exit(0)
            default:
                die(GriphookError.usage("Unknown option \(args[index]). See `griphook setup --help`."))
            }
            index += 1
        }

        let paths = Paths.current()
        var config = Config.load(paths)
        do {
            guard EnclaveKey.isAvailable else { throw GriphookError.io("This Mac has no Secure Enclave, so Griphook cannot protect the master password.") }
            let bwPath = try locateBitwarden(config: config)
            try ensurePrivateDirectory(paths.stateDir)
            try ensurePrivateDirectory(paths.bwAppData)
            let bitwarden = Bitwarden(path: bwPath, appDataDir: paths.bwAppData)
            print("Bitwarden CLI: \(bwPath) (\(try bitwarden.version()))")

            if let server {
                if try bitwarden.status().status != "unauthenticated" { try bitwarden.logout() }
                try bitwarden.setServer(server)
                print("Server: \(server)")
            }
            if try bitwarden.status().status == "unauthenticated" {
                guard isatty(0) == 1 else {
                    throw GriphookError.usage("Run `griphook setup` yourself in a terminal: Bitwarden asks for your email, master password and 2FA.")
                }
                print("Log in to Bitwarden. This login belongs to Griphook and is separate from any other bw login.")
                try bitwarden.login()
                // bw login prints a session key; lock so it stops working.
                try? bitwarden.lock()
            }
            let status = try bitwarden.status()
            guard let userID = status.userId, let email = status.userEmail else {
                throw GriphookError.bitwarden("bw status did not report the logged-in account.")
            }
            config.bwPath = bwPath
            config.server = server ?? status.serverUrl ?? config.server
            config.touchIDPolicy = policy
            config.userID = userID
            config.email = email
            try config.save(paths)

            print("Opening the Griphook window to finish setup…")
            let finalConfig = config
            var outcome: SetupWindow.Outcome = .cancelled
            var window: SetupWindow?
            AppShell.run(onLaunch: {
                window = SetupWindow(email: email, submit: { password, progress in
                    try finishSetup(password: password, paths: paths, config: finalConfig, bitwarden: bitwarden, progress: progress)
                }, finish: { result in
                    outcome = result
                    NSApp.terminate(nil)
                })
                window?.show()
            }, onQuit: {
                switch outcome {
                case .done:
                    let count = VaultIndex.load(paths)?.items.count ?? 0
                    print("Griphook is set up for \(email). Indexed \(count) items.")
                    print("Touch ID policy: \(policy == .userPresence ? "fingerprint, Apple Watch or Mac password" : "fingerprint only")")
                    exit(0)
                case .cancelled:
                    stderr("Setup cancelled. Run griphook setup again to finish.")
                    exit(ExitCode.usageOrCancelled.rawValue)
                }
            })
        } catch {
            die(error)
        }
    }

    static func locateBitwarden(config: Config) throws -> String {
        if let path = config.bwPath, FileManager.default.isExecutableFile(atPath: path) { return path }
        guard let path = findBitwardenCLI() else {
            throw GriphookError.notSetUp("The Bitwarden CLI (bw) was not found. Install it from https://bitwarden.com/help/cli/ and run griphook setup again.")
        }
        let version = try Bitwarden(path: path, appDataDir: Paths.current().bwAppData).version()
        guard Bitwarden.versionIsSupported(version) else {
            throw GriphookError.notSetUp("bw \(version) is too old. Griphook needs bw 2026.11 or newer.")
        }
        return path
    }

    /// Checks the password, builds the index, locks, then seals and proves the Touch ID round trip.
    static func finishSetup(password: Data, paths: Paths, config: Config, bitwarden: Bitwarden, progress: @escaping @Sendable (String) -> Void) throws {
        guard let userID = config.userID else { throw GriphookError.notSetUp("No Bitwarden account.") }
        let lock = VaultLock(paths: paths, bitwarden: bitwarden)
        try lock.acquire(waiting: { progress("Waiting for another Griphook request to finish…") })
        do {
            try lock.markUnlocking()
            let session: String
            do {
                session = try bitwarden.unlock(masterPassword: password)
            } catch GriphookError.setupInvalid {
                throw GriphookError.usage("That master password did not unlock the vault. Try again.")
            }
            progress("Syncing and indexing the vault…")
            try bitwarden.sync(session: session)
            try VaultIndex.refresh(bitwarden: bitwarden, session: session, paths: paths)
            lock.relock()
        } catch {
            lock.relock()
            throw error
        }

        progress("Creating the Secure Enclave key…")
        let key = try EnclaveKey.create(policy: config.touchIDPolicy)
        let sealed = try Seal.seal(password, to: key.publicKey, userID: userID)
        let store = SecretStore(paths: paths)
        try store.save(SecretStore.Contents(keyBlob: key.blob, sealedMaster: sealed))

        progress("Touch ID to finish setup…")
        for attempt in 1...3 {
            do {
                // Read back through the Keychain, as every release will.
                let opened = try Ask.openSealedMaster(paths: paths, userID: userID, reason: "finish setup")
                guard opened == password else { throw GriphookError.io("The Touch ID round trip returned different bytes.") }
                var sealedConfig = config
                sealedConfig.sealedAt = Date()
                try sealedConfig.save(paths)
                return
            } catch GriphookError.touchIDCancelled where attempt < 3 {
                progress("Touch ID was cancelled. Touch ID to finish setup…")
                Thread.sleep(forTimeInterval: 0.6)
            }
        }
    }

    // MARK: status

    static func status() -> Never {
        let paths = Paths.current()
        let config = Config.load(paths)
        let fm = FileManager.default
        var lines: [String] = []
        if let path = config.bwPath {
            let version = (try? Bitwarden(path: path, appDataDir: paths.bwAppData).version()) ?? "not runnable"
            lines.append("Bitwarden CLI:   \(path) (\(version))")
        } else {
            lines.append("Bitwarden CLI:   not configured")
        }
        lines.append("Server:          \(config.server ?? "bitwarden.com")")
        lines.append("Account:         \(config.email ?? "not logged in")")
        lines.append("Master password: \(config.sealedAt != nil ? "sealed to the Secure Enclave, kept in your login Keychain" : "not sealed")")
        lines.append("Touch ID policy: \(config.touchIDPolicy == .userPresence ? "fingerprint, Apple Watch or Mac password" : "fingerprint only")")
        if let index = VaultIndex.load(paths) {
            let age = Int(Date().timeIntervalSince(index.builtAt))
            lines.append("Index:           \(index.items.count) items, built \(formatDuration(max(1, age))) ago")
        } else {
            lines.append("Index:           missing")
        }
        lines.append("Auto-delete:     \(formatDuration(config.autoDeleteSeconds))")
        let ready = SetupState.check(paths: paths, config: config).problem == nil
        lines.append("Ready:           \(ready ? "yes" : "no, run griphook setup")")
        print(lines.joined(separator: "\n"))
        exit(0)
    }

    // MARK: sync

    static func sync() -> Never {
        let paths = Paths.current()
        let config = Config.load(paths)
        guard let bwPath = config.bwPath, fm.isExecutableFile(atPath: bwPath), config.userID != nil else {
            die(GriphookError.notSetUp("Griphook is not set up. Run griphook setup."))
        }
        let bitwarden = Bitwarden(path: config.bwPath ?? "bw", appDataDir: paths.bwAppData)
        let userID = config.userID ?? ""
        do {
            var master = try Ask.openSealedMaster(paths: paths, userID: userID, reason: "refresh its vault index")
            defer { master.resetBytes(in: 0..<master.count) }
            let lock = VaultLock(paths: paths, bitwarden: bitwarden)
            try lock.acquire(waiting: { stderr("Waiting for another Griphook request to finish…") })
            defer { lock.relock() }
            try lock.markUnlocking()
            let session: String
            do {
                session = try bitwarden.unlock(masterPassword: master)
            } catch GriphookError.setupInvalid(let message) {
                Ask.forgetSealedMaster(paths: paths)
                throw GriphookError.setupInvalid(message)
            }
            try bitwarden.sync(session: session)
            try VaultIndex.refresh(bitwarden: bitwarden, session: session, paths: paths)
        } catch {
            die(error)
        }
        print("Synced. Indexed \(VaultIndex.load(paths)?.items.count ?? 0) items.")
        exit(0)
    }

    private static var fm: FileManager { .default }

    // MARK: reset

    static func reset(_ args: [String]) -> Never {
        let paths = Paths.current()
        if !args.contains("--yes") {
            guard isatty(0) == 1 else { die(GriphookError.usage("Run `griphook reset` yourself in a terminal, or pass --yes.")) }
            print("This deletes Griphook's Secure Enclave key, sealed master password and index, and logs Griphook's bw out. Type yes to continue: ", terminator: "")
            guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "yes" else {
                stderr("Nothing was changed.")
                exit(ExitCode.usageOrCancelled.rawValue)
            }
        }
        let config = Config.load(paths)
        if let path = config.bwPath, fm.isExecutableFile(atPath: path) {
            let bitwarden = Bitwarden(path: path, appDataDir: paths.bwAppData)
            try? bitwarden.lock()
            try? bitwarden.logout()
        }
        try? SecretStore(paths: paths).delete()
        for url in [paths.index, paths.unlockedMarker, paths.vaultLock, paths.bwAppData, paths.releaseLog] {
            try? fm.removeItem(at: url)
        }
        // Keep only the agent-visible timeout.
        try? Config(autoDeleteSeconds: config.autoDeleteSeconds).save(paths)
        print("Griphook was reset. Run griphook setup to use it again.")
        exit(0)
    }

    // MARK: log

    static func log(_ args: [String]) -> Never {
        var limit = 20
        if let first = args.first {
            guard args.count == 1, let n = Int(first), n > 0 else { die(GriphookError.usage("Usage: griphook log [COUNT]")) }
            limit = n
        }
        let entries = ReleaseLog.recent(limit, paths: Paths.current())
        if entries.isEmpty {
            print("No releases yet.")
        } else {
            print(entries.map { ReleaseLog.format($0) }.joined(separator: "\n"))
        }
        exit(0)
    }

    // MARK: agent-facing helpers

    static func search(_ args: [String]) -> Never {
        if args.contains("-h") || args.contains("--help") {
            print(Help.search)
            exit(0)
        }
        let paths = Paths.current()
        let state = SetupState.check(paths: paths, config: Config.load(paths))
        guard let index = state.index else {
            stderr(Ask.notSetUpMessage)
            exit(ExitCode.failure.rawValue)
        }
        let query = args.joined(separator: " ")
        let results = index.search(query).map(SearchResult.init)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(results) else { exit(1) }
        print(String(decoding: data, as: UTF8.self))
        exit(0)
    }

    static func timeout(_ args: [String]) -> Never {
        let paths = Paths.current()
        var config = Config.load(paths)
        if args.isEmpty {
            print("Auto-delete timeout: \(formatDuration(config.autoDeleteSeconds))")
            exit(0)
        }
        if args.contains("-h") || args.contains("--help") {
            print(Help.timeout)
            exit(0)
        }
        guard args.count == 1, let seconds = parseDuration(args[0]) else {
            die(GriphookError.usage("Use a duration such as 30s, 5m or 1h."))
        }
        guard autoDeleteRange.contains(seconds) else {
            die(GriphookError.usage("The timeout must be between 10s and 24h."))
        }
        config.autoDeleteSeconds = seconds
        do { try config.save(paths) } catch { die(error) }
        print("Auto-delete timeout: \(formatDuration(seconds))")
        exit(0)
    }
}
