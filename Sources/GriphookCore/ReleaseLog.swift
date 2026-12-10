import Foundation

/// A local record of every release and vault change: when, which items and
/// fields, the agent's reason and which program asked. Never values.
public struct ReleaseLogEntry: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let username: String?
        public let fields: [String]
        public let names: [String]
    }

    public let time: Date
    public let reason: String
    public let requester: String
    public let touchID: Bool
    public let items: [Item]
    /// nil for a read; "create", "update" or "delete" for a vault change.
    public let action: String?

    public init(time: Date, reason: String, requester: String, mappings: [Mapping]) {
        self.time = time
        self.reason = reason
        self.requester = requester
        self.touchID = Releaser.needsTouchID(mappings)
        var items: [Item] = []
        for group in groupByItem(mappings) {
            let names = mappings.filter { $0.item.id == group.item.id }.map(\.name)
            items.append(Item(id: group.item.id, name: group.item.name, username: group.item.username,
                              fields: group.fields.map(\.token), names: names))
        }
        self.items = items
        self.action = nil
    }

    public init(time: Date, reason: String, requester: String, change: VaultChange, itemID: String) {
        self.time = time
        self.reason = reason
        self.requester = requester
        self.touchID = true
        switch change {
        case .create(let login):
            action = "create"
            items = [Item(id: itemID, name: login.name, username: login.username, fields: ["password"], names: [VaultChange.newPasswordName])]
        case .update(let update):
            action = "update"
            var names: [String] = []
            if update.password != nil { names.append(VaultChange.newPasswordName) }
            if update.giveOld { names.append(VaultChange.oldPasswordName) }
            items = [Item(id: itemID, name: update.item.name, username: update.item.username, fields: update.fieldTokens, names: names)]
        case .delete(let item):
            action = "delete"
            items = [Item(id: itemID, name: item.name, username: item.username, fields: [], names: [])]
        }
    }
}

public enum ReleaseLog {
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    /// Appends one JSON line to `releases.log` (mode 0600).
    public static func append(_ entry: ReleaseLogEntry, paths: Paths) throws {
        try ensurePrivateDirectory(paths.stateDir)
        var line = try encoder().encode(entry)
        line.append(0x0a)
        let fd = open(paths.releaseLog.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw GriphookError.io("could not open releases.log") }
        defer { close(fd) }
        let written = line.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
        guard written == line.count else { throw GriphookError.io("could not write releases.log") }
    }

    /// The newest `limit` entries, oldest first. Unreadable lines are skipped.
    public static func recent(_ limit: Int, paths: Paths) -> [ReleaseLogEntry] {
        guard let text = try? String(contentsOf: paths.releaseLog, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let entries = text.split(separator: "\n").compactMap { try? decoder.decode(ReleaseLogEntry.self, from: Data($0.utf8)) }
        return Array(entries.suffix(limit))
    }

    /// "2026-12-08 14:02  GitHub (mira) password, totp  by claude: Rotating the deploy key."
    public static func format(_ entry: ReleaseLogEntry, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        var items = entry.items.map { item -> String in
            let label = item.username.map { "\(item.name) (\($0))" } ?? item.name
            return "\(label) \(item.fields.joined(separator: ", "))"
        }.joined(separator: "; ")
        switch entry.action {
        case "create": items = "saved new login " + items
        case "update": items = "changed " + items
        case "delete": items = "moved to trash " + items
        default: break
        }
        return "\(formatter.string(from: entry.time))  \(items)  by \(entry.requester): \(shortReason(entry.reason))"
    }

    static func shortReason(_ text: String, limit: Int = 100) -> String {
        let flat = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }
}
