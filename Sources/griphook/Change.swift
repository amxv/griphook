import AppKit
import Foundation
import GriphookCore
import os

/// `griphook create`, `update` and `delete`: parse, check against the index,
/// show the change, apply it after Touch ID, and deliver the new password.
@MainActor
enum Change {
    static func run(_ command: WriteCommand, _ args: [String]) -> Never {
        if args.contains("-h") || args.contains("--help") {
            switch command {
            case .create: print(Help.create)
            case .update: print(Help.update)
            case .delete: print(Help.delete)
            }
            exit(0)
        }
        let request: WriteRequest
        do {
            request = try parseWriteArguments(command, args)
        } catch {
            Ask.fail(error)
        }

        let paths = Paths.current()
        let config = Config.load(paths)
        let state = SetupState.check(paths: paths, config: config)
        let change: VaultChange?
        if state.problem == nil {
            do {
                change = try state.index!.change(for: command, request)
            } catch {
                Ask.fail(error)
            }
        } else {
            change = nil
        }

        let model = ApprovalModel(message: request.message, mappings: [], change: change,
                                  autoDeleteLabel: formatDuration(config.autoDeleteSeconds), blocker: state.problem)
        // Carries the touched item's ID from the release thread to the log.
        let touchedID = OSAllocatedUnfairLock(initialState: "")
        var controller: ApprovalWindow?
        var outcome: AskOutcome = .cancelled
        AppShell.run(onLaunch: {
            let releaser = state.problem == nil ? Ask.makeReleaser(paths: paths, config: config, state: state) : nil
            controller = ApprovalWindow(model: model, release: { stage in
                guard let releaser, let change else { throw GriphookError.notSetUp(Ask.notSetUpMessage) }
                let result = try releaser.apply(change, stage: stage)
                touchedID.withLock { $0 = result.itemID }
                return result.values
            }, finish: { result in
                outcome = result
                NSApp.terminate(nil)
            })
            controller?.show()
        }, onQuit: {
            switch outcome {
            case .delivered(let values):
                guard let change else { Ask.fail(GriphookError.notSetUp(Ask.notSetUpMessage)) }
                // The vault already changed: log it before anything else can fail.
                var heading = [summary(change)]
                let entry = ReleaseLogEntry(time: Date(), reason: request.message, requester: requesterName(),
                                            change: change, itemID: touchedID.withLock { $0 })
                if !Ask.appendToLog(entry, paths: paths) {
                    heading.append("Warning: could not write Griphook's release log.")
                }
                if values.isEmpty {
                    // Nothing secret to hand over: no directory, empty stdout.
                    FileHandle.standardError.write(Data((heading.joined(separator: "\n") + "\n").utf8))
                    exit(ExitCode.delivered.rawValue)
                }
                Ask.deliver(values, config: config, paths: paths, log: nil, notes: [], heading: heading)
            case .cancelled:
                Ask.fail(GriphookError.cancelled)
            case .failed(let error):
                Ask.fail(error)
            }
        })
    }

    /// The first stderr line after a change.
    static func summary(_ change: VaultChange) -> String {
        switch change {
        case .create(let login):
            return "Saved a new login, \(login.label), to the vault."
        case .update(let update):
            var parts: [String] = []
            if update.password != nil { parts.append("new password") }
            if let username = update.username { parts.append("username \(username)") }
            if update.changesWebsites {
                parts.append("websites \(update.hostsAfter.isEmpty ? "none" : update.hostsAfter.joined(separator: ", "))")
            }
            var line = "Updated \(itemLabel(update.item)) in the vault: \(joinedWords(parts))."
            if update.password != nil { line += " The old password is in the item's password history." }
            return line
        case .delete(let item):
            return "Moved \(itemLabel(item)) to the vault's trash. The human can restore it from Bitwarden's trash for 30 days."
        }
    }
}

/// "a, b and c"
private func joinedWords(_ parts: [String]) -> String {
    parts.count <= 1 ? parts.joined() : parts.dropLast().joined(separator: ", ") + " and " + parts.last!
}
