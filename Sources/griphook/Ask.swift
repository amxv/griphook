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
                deliver(try releaser.release(mappings), config: config, paths: paths, mappings: mappings)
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
                deliver(values, config: config, paths: paths, mappings: mappings)
            case .cancelled:
                fail(GriphookError.cancelled)
            case .failed(let error):
                fail(error)
            }
        })
    }

    static let notSetUpMessage = "Griphook is not set up; ask the human to run griphook setup."

    static func makeReleaser(paths: Paths, config: Config, state: SetupState) -> Releaser {
        let bitwarden = Bitwarden(path: config.bwPath ?? "bw", appDataDir: paths.bwAppData)
        let userID = config.userID ?? ""
        return Releaser(paths: paths, bitwarden: bitwarden, userID: userID) { reason in
            guard let blob = try? Data(contentsOf: paths.keyBlob), let sealed = try? Data(contentsOf: paths.sealedMaster) else {
                throw GriphookError.notSetUp(notSetUpMessage)
            }
            return try EnclaveKey.open(sealed, blob: blob, userID: userID, reason: reason)
        }
    }

    static func deliver(_ values: [(name: String, value: String)], config: Config, paths: Paths, mappings: [Mapping]) -> Never {
        let delivery = Delivery(root: paths.tempRoot)
        do {
            let (dir, deleteAt) = try delivery.write(values, autoDeleteSeconds: config.autoDeleteSeconds)
            do {
                try delivery.scheduleCleanup(dir: dir, deleteAt: deleteAt)
            } catch {
                try? delivery.remove(dir)
                throw error
            }
            var lines: [String] = []
            for (name, value) in values {
                lines.append("Received \(name) (\(value.count) chars).")
            }
            if mappings.contains(where: { $0.field == .totp }) {
                lines.append("TOTP codes expire within 30 seconds; use them now.")
            }
            lines.append("Auto-delete in \(formatDuration(config.autoDeleteSeconds)).")
            FileHandle.standardError.write(Data((lines.joined(separator: "\n") + "\n").utf8))
            print(dir.path)
            exit(ExitCode.delivered.rawValue)
        } catch {
            fail(error)
        }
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
        guard config.userID != nil, fm.fileExists(atPath: paths.keyBlob.path), fm.fileExists(atPath: paths.sealedMaster.path) else {
            return SetupState(index: nil, problem: .notSetUp("Griphook is not set up. In a terminal, run: griphook setup"))
        }
        guard let index = VaultIndex.load(paths) else {
            return SetupState(index: nil, problem: .notSetUp("Griphook's vault index is missing. In a terminal, run: griphook sync"))
        }
        return SetupState(index: index, problem: nil)
    }
}
