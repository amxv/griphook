import Foundation

/// A custom field's label and kind. Never its value.
public struct IndexField: Codable, Equatable, Sendable {
    public let label: String
    /// Bitwarden field type: 0 text, 1 hidden, 2 boolean, 3 linked.
    public let type: Int

    public init(label: String, type: Int) {
        self.label = label
        self.type = type
    }

    public var isHidden: Bool { type == 1 }
}

/// Metadata for one vault item. Holds no passwords, notes, TOTP seeds or custom field values.
public struct IndexItem: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    /// Bitwarden item type: 1 login, 2 secure note, 3 card, 4 identity, 5 SSH key.
    public let type: Int
    public let username: String?
    public let hosts: [String]
    public let folder: String?
    public let revisionDate: String?
    public let hasPassword: Bool
    public let hasTotp: Bool
    public let hasNotes: Bool
    public let fields: [IndexField]

    public init(id: String, name: String, type: Int, username: String?, hosts: [String], folder: String?,
                revisionDate: String?, hasPassword: Bool, hasTotp: Bool, hasNotes: Bool, fields: [IndexField]) {
        self.id = id
        self.name = name
        self.type = type
        self.username = username
        self.hosts = hosts
        self.folder = folder
        self.revisionDate = revisionDate
        self.hasPassword = hasPassword
        self.hasTotp = hasTotp
        self.hasNotes = hasNotes
        self.fields = fields
    }

    /// "mira-okafor · github.com · Work", for telling duplicates apart.
    public var detail: String {
        var parts: [String] = []
        if let username, !username.isEmpty { parts.append(username) }
        if let host = hosts.first { parts.append(host) }
        if let folder, !folder.isEmpty { parts.append(folder) }
        return parts.joined(separator: " · ")
    }

    /// Fields a request can map to, in menu order.
    public var availableFields: [FieldKind] {
        var kinds: [FieldKind] = []
        if type == 1 {
            kinds.append(.password)
            kinds.append(.username)
            if hasTotp { kinds.append(.totp) }
            if !hosts.isEmpty { kinds.append(.website) }
        }
        if hasNotes { kinds.append(.notes) }
        for field in fields where field.type != 3 {
            kinds.append(.custom(field.label))
        }
        return kinds
    }
}

public struct VaultIndex: Codable, Sendable {
    public var builtAt: Date
    public var items: [IndexItem]

    public init(builtAt: Date, items: [IndexItem]) {
        self.builtAt = builtAt
        self.items = items
    }

    /// Builds metadata from `bw list items` output, dropping every secret value.
    public static func build(items raw: [[String: Any]], folders: [String: String], now: Date = Date()) -> VaultIndex {
        var items: [IndexItem] = []
        for entry in raw {
            guard let id = entry["id"] as? String else { continue }
            if entry["deletedDate"] is String { continue }
            let type = entry["type"] as? Int ?? 0
            let login = entry["login"] as? [String: Any]
            let username = (login?["username"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            var hosts: [String] = []
            for uri in login?["uris"] as? [[String: Any]] ?? [] {
                if let text = uri["uri"] as? String, let host = hostOf(text), !hosts.contains(host) { hosts.append(host) }
            }
            let password = login?["password"] as? String
            let totp = login?["totp"] as? String
            let notes = entry["notes"] as? String
            var fields: [IndexField] = []
            for field in entry["fields"] as? [[String: Any]] ?? [] {
                let label = (field["name"] as? String) ?? ""
                guard !label.isEmpty else { continue }
                fields.append(IndexField(label: label, type: field["type"] as? Int ?? 0))
            }
            items.append(IndexItem(
                id: id,
                name: (entry["name"] as? String) ?? "(untitled)",
                type: type,
                username: username,
                hosts: hosts,
                folder: (entry["folderId"] as? String).flatMap { folders[$0] },
                revisionDate: entry["revisionDate"] as? String,
                hasPassword: !(password ?? "").isEmpty,
                hasTotp: !(totp ?? "").isEmpty,
                hasNotes: !(notes ?? "").isEmpty,
                fields: fields
            ))
        }
        items.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return VaultIndex(builtAt: now, items: items)
    }

    /// Rebuilds `index.json` from an unlocked session, keeping metadata only.
    public static func refresh(bitwarden: Bitwarden, session: String, paths: Paths, now: Date = Date()) throws {
        let raw = try bitwarden.listItems(session: session)
        let folders = try bitwarden.listFolders(session: session)
        try build(items: raw, folders: folders, now: now).save(paths)
    }

    public static func load(_ paths: Paths) -> VaultIndex? {
        guard let data = try? Data(contentsOf: paths.index) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(VaultIndex.self, from: data)
    }

    public func save(_ paths: Paths) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try ensurePrivateDirectory(paths.stateDir)
        try writePrivateFile(try encoder.encode(self), to: paths.index)
    }

    public func item(id: String) -> IndexItem? {
        items.first { $0.id == id }
    }

    /// Items matching every word of `query` in their name, username, hosts or folder.
    /// Name matches rank first. An empty query returns everything.
    public func search(_ query: String) -> [IndexItem] {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return items }
        var scored: [(Int, IndexItem)] = []
        for item in items {
            let name = item.name.lowercased()
            let rest = ([item.username ?? "", item.folder ?? ""] + item.hosts).joined(separator: " ").lowercased()
            var score = 0
            var matchedAll = true
            for word in words {
                if name == word { score += 4 }
                else if name.hasPrefix(word) { score += 3 }
                else if name.contains(word) { score += 2 }
                else if rest.contains(word) { score += 1 }
                else { matchedAll = false; break }
            }
            if matchedAll { scored.append((score, item)) }
        }
        return scored.sorted { $0.0 > $1.0 }.map(\.1)
    }
}

func hostOf(_ uri: String) -> String? {
    let trimmed = uri.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
    guard let host = URLComponents(string: withScheme)?.host?.lowercased(), !host.isEmpty else { return nil }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
}
