import Foundation
import GriphookCore

let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? "--help"
let rest = Array(arguments.dropFirst())

MainActor.assumeIsolated {
    switch command {
    case internalCleanupCommand:
        exit(Delivery(root: Paths.current().tempRoot).runCleanup(arguments: rest))
    case "ask":
        Ask.run(rest)
    case "create":
        Change.run(.create, rest)
    case "update":
        Change.run(.update, rest)
    case "delete":
        Change.run(.delete, rest)
    case "search":
        HumanCommands.search(rest)
    case "timeout":
        HumanCommands.timeout(rest)
    case "setup":
        HumanCommands.setup(rest)
    case "status":
        HumanCommands.status()
    case "sync":
        HumanCommands.sync()
    case "log":
        HumanCommands.log(rest)
    case "reset":
        HumanCommands.reset(rest)
    case "-h", "--help", "help":
        print(Help.main)
    case "-v", "--version", "version":
        print("griphook \(griphookVersion())")
    default:
        FileHandle.standardError.write(Data("Unknown command \(command). Run griphook --help.\n".utf8))
        exit(ExitCode.usageOrCancelled.rawValue)
    }
}

/// Reads the version from the bundle around the resolved executable, so it
/// also works through the ~/.local/bin/griphook symlink.
func griphookVersion() -> String {
    let contents = URL(fileURLWithPath: currentExecutablePath()).deletingLastPathComponent().deletingLastPathComponent()
    guard let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
          let version = info["CFBundleShortVersionString"] as? String else { return "dev" }
    return version
}
