import AppKit
import Foundation
import GriphookCore

/// `griphook ask`: parse, resolve against the index, approve, deliver.
@MainActor
enum Ask {
    static func run(_ args: [String]) -> Never {
        if args.contains("-h") || args.contains("--help") {
            print(Help.ask)
            exit(0)
        }
        let request: AskRequest
        do {
            request = try parseAskArguments(args)
        } catch {
            fail(error)
        }

        let paths = Paths.current()
        let config = Config.load(paths)
        let state = SetupState.check(paths: paths, config: config)

        let mappings: [Mapping]
        var blocker: GriphookError?
        if let problem = state.problem {
            blocker = problem
            mappings = []
        } else {
            do {
                mappings = try state.index!.mappings(for: request)
            } catch {
                fail(error)
            }
        }

        // Usernames and hosts are already readable in the index; no prompt needed.
        if blocker == nil, !Releaser.needsTouchID(mappings) {
            let releaser = makeReleaser(paths: paths, config: config, state: state)
            do {
                deliver(try releaser.release(mappings), config: config, paths: paths, log: logEntry(request, mappings), notes: notes(mappings))
            } catch {
                fail(error)
            }
        }

        let model = ApprovalModel(
            message: request.message,
            mappings: mappings,
            autoDeleteLabel: formatDuration(config.autoDeleteSeconds),
            blocker: blocker
        )
        var controller: ApprovalWindow?
        var outcome: AskOutcome = .cancelled
        AppShell.run(onLaunch: {
            let releaser = blocker == nil ? makeReleaser(paths: paths, config: config, state: state) : nil
            controller = ApprovalWindow(model: model, release: { stage in
                guard let releaser else { throw GriphookError.notSetUp(notSetUpMessage) }
                return try releaser.release(mappings, stage: stage)
            }, finish: { result in
                outcome = result
                NSApp.terminate(nil)
            })
            controller?.show()
        }, onQuit: {
            switch outcome {
            case .delivered(let values):
                deliver(values, config: config, paths: paths, log: logEntry(request, mappings), notes: notes(mappings))
            case .cancelled:
                fail(GriphookError.cancelled)
            case .failed(let error):
                fail(error)
            }
        })
    }

    nonisolated static let notSetUpMessage = "Griphook is not set up; ask the human to run griphook setup."

    static func makeReleaser(paths: Paths, config: Config, state: SetupState) -> Releaser {
        let bitwarden = Bitwarden(path: config.bwPath ?? "bw", appDataDir: paths.bwAppData)
        let userID = config.userID ?? ""
        return Releaser(paths: paths, bitwarden: bitwarden, userID: userID,
                        openMaster: { reason in try openSealedMaster(paths: paths, userID: userID, reason: reason) },
                        forgetMaster: { forgetSealedMaster(paths: paths) })
    }

    /// Reads the Keychain item and opens it with Touch ID.
    nonisolated static func openSealedMaster(paths: Paths, userID: String, reason: String) throws -> Data {
        guard let contents = try SecretStore(paths: paths).load() else {
            throw GriphookError.notSetUp(notSetUpMessage)
        }
        return try EnclaveKey.open(contents.sealedMaster, blob: contents.keyBlob, userID: userID, reason: reason)
    }

    /// Called when Bitwarden rejects the sealed password: setup must run again.
    nonisolated static func forgetSealedMaster(paths: Paths) {
        try? SecretStore(paths: paths).delete()
        var config = Config.load(paths)
        config.sealedAt = nil
        try? config.save(paths)
    }

    static func logEntry(_ request: AskRequest, _ mappings: [Mapping]) -> ReleaseLogEntry {
        ReleaseLogEntry(time: Date(), reason: request.message, requester: requesterName(), mappings: mappings)
    }

    static func notes(_ mappings: [Mapping]) -> [String] {
        mappings.contains(where: { $0.field == .totp }) ? ["TOTP codes expire within 30 seconds; use them now."] : []
    }

    /// Writes the files, schedules their deletion, logs the release (when `log` is set), and prints the path.
    static func deliver(_ values: [(name: String, value: String)], config: Config, paths: Paths, log: ReleaseLogEntry?,
                        notes: [String], heading: [String] = []) -> Never {
        let delivery = Delivery(root: paths.tempRoot)
        do {
            let (dir, deleteAt) = try delivery.write(values, autoDeleteSeconds: config.autoDeleteSeconds)
            do {
                try delivery.scheduleCleanup(dir: dir, deleteAt: deleteAt)
            } catch {
                try? delivery.remove(dir)
                throw error
            }
            var lines = heading
            if let log, !appendToLog(log, paths: paths) {
                lines.append("Warning: could not write Griphook's release log.")
            }
            for (name, value) in values {
                lines.append("Received \(name) (\(value.count) chars).")
            }
            lines += notes
            lines.append("Auto-delete in \(formatDuration(config.autoDeleteSeconds)).")
            FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
            print(dir.path)
            exit(ExitCode.delivered.rawValue)
        } catch {
            fail(error)
        }
    }

    static func appendToLog(_ entry: ReleaseLogEntry, paths: Paths) -> Bool {
        (try? ReleaseLog.append(entry, paths: paths)) != nil
    }

    static func fail(_ error: Error) -> Never {
        let griphookError = (error as? GriphookError) ?? .io(error.localizedDescription)
        let text: String
        if case .notSetUp = griphookError { text = notSetUpMessage } else { text = griphookError.description }
        FileHandle.standardError.write(Data((text + "\n").utf8))
        exit(griphookError.exitCode.rawValue)
    }
}

/// Whether setup has produced everything `ask` needs, without running `bw`.
struct SetupState {
    let index: VaultIndex?
    let problem: GriphookError?

    static func check(paths: Paths, config: Config) -> SetupState {
        let fm = FileManager.default
        guard let bwPath = config.bwPath, fm.isExecutableFile(atPath: bwPath) else {
            return SetupState(index: nil, problem: .notSetUp("Griphook is not set up, or the Bitwarden CLI moved. In a terminal, run: griphook setup"))
        }
        guard config.userID != nil, config.sealedAt != nil else {
            return SetupState(index: nil, problem: .notSetUp("Griphook is not set up. In a terminal, run: griphook setup"))
        }
        guard let index = VaultIndex.load(paths) else {
            return SetupState(index: nil, problem: .notSetUp("Griphook's vault index is missing. In a terminal, run: griphook sync"))
        }
        return SetupState(index: index, problem: nil)
    }
}
