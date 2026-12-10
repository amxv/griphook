import Foundation

/// Runs the official `bw` CLI against Griphook's own login in `bw/`.
/// `BW_SESSION` only ever goes into a child's environment, never its arguments,
/// and every call passes `--nointeraction` so a locked vault fails instead of prompting.
public struct Bitwarden: Sendable {
    public let path: String
    public let appDataDir: URL
    public let baseEnvironment: [String: String]

    public static let minimumVersion = [2026, 11]

    public init(path: String, appDataDir: URL, baseEnvironment: [String: String] = ProcessInfo.processInfo.environment) {
        self.path = path
        self.appDataDir = appDataDir
        self.baseEnvironment = baseEnvironment
    }

    func environment(session: String?) -> [String: String] {
        var env = baseEnvironment
        for key in ["BW_SESSION", "BW_PASSWORD", "BW_CLIENTID", "BW_CLIENTSECRET", "BITWARDENCLI_APPDATA_DIR"] {
            env.removeValue(forKey: key)
        }
        env["BITWARDENCLI_APPDATA_DIR"] = appDataDir.path
        env["BITWARDENCLI_DEBUG"] = nil
        if let session { env["BW_SESSION"] = session }
        return env
    }

    @discardableResult
    func run(_ args: [String], session: String? = nil, fd3: Data? = nil, stdin: Data? = nil) throws -> ProcessResult {
        try runProcess(path, args + ["--nointeraction"], environment: environment(session: session), fd3: fd3, stdin: stdin)
    }

    func failure(_ result: ProcessResult, _ what: String) -> GriphookError {
        let message = (result.stderrText.isEmpty ? result.stdoutText : result.stderrText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return .bitwarden("\(what) failed\(message.isEmpty ? "" : ": \(message.prefix(300))")")
    }

    // MARK: Version and status

    public func version() throws -> String {
        let result = try runProcess(path, ["--version"], environment: environment(session: nil))
        guard result.status == 0 else { throw failure(result, "bw --version") }
        return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func versionIsSupported(_ version: String) -> Bool {
        let parts = version.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 2 else { return false }
        if parts[0] != minimumVersion[0] { return parts[0] > minimumVersion[0] }
        return parts[1] >= minimumVersion[1]
    }

    public struct Status: Decodable, Sendable {
        public let serverUrl: String?
        public let userEmail: String?
        public let userId: String?
        public let status: String
    }

    public func status() throws -> Status {
        let result = try run(["status"])
        guard result.status == 0, let status = try? JSONDecoder().decode(Status.self, from: result.stdout) else {
            throw failure(result, "bw status")
        }
        return status
    }

    public func setServer(_ url: String) throws {
        let result = try run(["config", "server", url])
        guard result.status == 0 else { throw failure(result, "bw config server") }
    }

    public func login() throws {
        let code = try runAttached(path, ["login"], environment: environment(session: nil))
        guard code == 0 else { throw GriphookError.bitwarden("bw login failed (exit \(code))") }
    }

    public func logout() throws {
        _ = try run(["logout"])
    }

    // MARK: Session lifecycle

    /// Unlocks with the master password written to an inherited pipe and returns the session key.
    public func unlock(masterPassword: Data) throws -> String {
        let result = try run(["unlock", "--raw", "--passwordfile", "/dev/fd/3"], fd3: masterPassword)
        let session = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.status == 0, !session.isEmpty, !session.contains(" ") else {
            let text = (result.stderrText + result.stdoutText).lowercased()
            if text.contains("invalid master password") {
                throw GriphookError.setupInvalid("The Bitwarden master password changed. Run `griphook setup` again.")
            }
            if text.contains("not logged in") || text.contains("you are not logged in") {
                throw GriphookError.notSetUp("Griphook's Bitwarden login has ended. Run `griphook setup` again.")
            }
            throw failure(result, "bw unlock")
        }
        return session
    }

    public func lock() throws {
        let result = try run(["lock"])
        guard result.status == 0 else { throw failure(result, "bw lock") }
    }

    public func sync(session: String) throws {
        let result = try run(["sync"], session: session)
        guard result.status == 0 else { throw failure(result, "bw sync") }
    }

    // MARK: Reading

    public func listItems(session: String) throws -> [[String: Any]] {
        let result = try run(["list", "items"], session: session)
        guard result.status == 0,
              let items = try JSONSerialization.jsonObject(with: result.stdout) as? [[String: Any]] else {
            throw failure(result, "bw list items")
        }
        return items
    }

    public func listFolders(session: String) throws -> [String: String] {
        let result = try run(["list", "folders"], session: session)
        guard result.status == 0,
              let folders = try JSONSerialization.jsonObject(with: result.stdout) as? [[String: Any]] else {
            throw failure(result, "bw list folders")
        }
        var names: [String: String] = [:]
        for folder in folders {
            if let id = folder["id"] as? String, let name = folder["name"] as? String { names[id] = name }
        }
        return names
    }

    /// Returns the item JSON, or nil when the item no longer exists.
    public func getItem(id: String, session: String) throws -> [String: Any]? {
        let result = try run(["get", "item", id], session: session)
        if result.status != 0 {
            let text = (result.stderrText + result.stdoutText).lowercased()
            if text.contains("not found") { return nil }
            throw failure(result, "bw get item")
        }
        guard let item = try JSONSerialization.jsonObject(with: result.stdout) as? [String: Any] else {
            throw failure(result, "bw get item")
        }
        return item
    }
}

// MARK: Writing

extension Bitwarden {
    /// `bw generate` with already validated options. Works while the vault is locked.
    public func generate(_ options: [String]) throws -> String {
        let result = try run(["generate"] + options)
        let value = result.stdoutText.trimmingCharacters(in: .newlines)
        guard result.status == 0, !value.isEmpty else { throw failure(result, "bw generate") }
        return value
    }

    /// Creates an item from its JSON and returns the stored item.
    /// The JSON goes in base64 on stdin, never in arguments.
    public func createItem(_ item: [String: Any], session: String) throws -> [String: Any] {
        try write(["create", "item"], item, session: session, what: "bw create item")
    }

    /// Replaces an item with the given JSON and returns the stored item.
    public func editItem(id: String, _ item: [String: Any], session: String) throws -> [String: Any] {
        try write(["edit", "item", id], item, session: session, what: "bw edit item")
    }

    /// Moves an item to Bitwarden's trash. Never permanent: the human can restore it for 30 days.
    public func trashItem(id: String, session: String) throws {
        let result = try run(["delete", "item", id], session: session)
        guard result.status == 0 else { throw failure(result, "bw delete item") }
    }

    private func write(_ args: [String], _ item: [String: Any], session: String, what: String) throws -> [String: Any] {
        var json = try JSONSerialization.data(withJSONObject: item)
        defer { json.resetBytes(in: 0..<json.count) }
        var encoded = json.base64EncodedData()
        defer { encoded.resetBytes(in: 0..<encoded.count) }
        let result = try run(args, session: session, stdin: encoded)
        guard result.status == 0,
              let stored = try? JSONSerialization.jsonObject(with: result.stdout) as? [String: Any] else {
            throw failure(result, what)
        }
        return stored
    }
}

/// Finds `bw` on PATH or in common install locations. Symlinks are kept,
/// because some installers dispatch on the invoked name.
public func findBitwardenCLI(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
    var candidates: [String] = []
    for dir in (environment["PATH"] ?? "").split(separator: ":") where !dir.isEmpty {
        candidates.append("\(dir)/bw")
    }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    candidates += ["\(home)/.local/bin/bw", "/opt/homebrew/bin/bw", "/usr/local/bin/bw"]
    for candidate in candidates where candidate.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: candidate) {
        return candidate
    }
    return nil
}
