import Foundation

/// Keeps the Secure Enclave key reference and the sealed master password in one
/// login-Keychain item, through the `griphook-keychain` helper inside the app.
///
/// macOS pins a Keychain item to the exact build hash of the program that created it
/// when that program has no Apple Team ID. The helper ships unchanged in every
/// release, so its hash and the item's access stay fixed across updates. It serves
/// only a parent signed with Griphook's release certificate; other programs that try
/// the item directly get a macOS prompt that needs the Mac login password.
public struct SecretStore: Sendable {
    /// One item per state directory, so test and scratch setups never collide.
    public let account: String
    public let helperPath: String

    public init(paths: Paths, helperPath: String = SecretStore.defaultHelperPath()) {
        self.account = paths.stateDir.path
        self.helperPath = helperPath
    }

    /// `Griphook.app/Contents/Helpers/griphook-keychain`, next to the running executable.
    public static func defaultHelperPath() -> String {
        URL(fileURLWithPath: currentExecutablePath())
            .deletingLastPathComponent()  // MacOS
            .deletingLastPathComponent()  // Contents
            .appendingPathComponent("Helpers/griphook-keychain").path
    }

    public struct Contents: Equatable, Sendable {
        public let keyBlob: Data
        public let sealedMaster: Data

        public init(keyBlob: Data, sealedMaster: Data) {
            self.keyBlob = keyBlob
            self.sealedMaster = sealedMaster
        }
    }

    // MARK: Encoding: version byte, 2-byte big-endian key length, key blob, sealed master.

    static func encode(_ contents: Contents) -> Data {
        let count = contents.keyBlob.count
        return Data([1, UInt8(count >> 8), UInt8(count & 0xff)]) + contents.keyBlob + contents.sealedMaster
    }

    static func decode(_ data: Data) -> Contents? {
        let bytes = [UInt8](data)
        guard bytes.count > 3, bytes[0] == 1 else { return nil }
        let count = Int(bytes[1]) << 8 | Int(bytes[2])
        guard bytes.count > 3 + count else { return nil }
        return Contents(keyBlob: Data(bytes[3..<(3 + count)]), sealedMaster: Data(bytes[(3 + count)...]))
    }

    // MARK: Helper calls

    private func run(_ command: String, fd3: Data? = nil) throws -> ProcessResult {
        guard FileManager.default.isExecutableFile(atPath: helperPath) else {
            throw GriphookError.io("Griphook's Keychain helper is missing at \(helperPath). Reinstall Griphook.")
        }
        return try runProcess(helperPath, [command, account], environment: ["PATH": "/usr/bin:/bin"], fd3: fd3)
    }

    private func failure(_ result: ProcessResult, _ what: String) -> GriphookError {
        switch result.status {
        case 3:
            return .setupInvalid("This Griphook build isn't signed with Griphook's release certificate, so it can't use the Keychain. Install Griphook with its install script.")
        case 5:
            return .setupInvalid("Griphook's Keychain helper may not read the Keychain item. Run `griphook setup` again.")
        case 6:
            return .io("Your login keychain is locked. Unlock it, then try again.")
        default:
            let detail = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            return .io("could not \(what) the Keychain item (\(detail.isEmpty ? "exit \(result.status)" : detail))")
        }
    }

    /// Replaces the item.
    public func save(_ contents: Contents) throws {
        let result = try run("save", fd3: SecretStore.encode(contents))
        guard result.status == 0 else { throw failure(result, "save") }
    }

    /// Returns nil when there is no item for this setup. Never shows a Keychain prompt.
    public func load() throws -> Contents? {
        let result = try run("load")
        if result.status == 4 { return nil }
        guard result.status == 0 else { throw failure(result, "read") }
        guard let contents = SecretStore.decode(result.stdout) else {
            throw GriphookError.setupInvalid("Griphook's Keychain item is unreadable. Run `griphook setup` again.")
        }
        return contents
    }

    public func delete() throws {
        let result = try run("delete")
        guard result.status == 0 else { throw failure(result, "delete") }
    }
}
