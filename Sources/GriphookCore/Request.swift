import Foundation

extension FieldKind {
    /// The spelling agents use after `=`: password, username, totp, notes, website, field:LABEL.
    public var token: String {
        switch self {
        case .username: return "username"
        case .password: return "password"
        case .totp: return "totp"
        case .notes: return "notes"
        case .website: return "website"
        case .custom(let label): return "field:\(label)"
        }
    }

    public init?(token: String) {
        if token.lowercased().hasPrefix("field:") {
            let label = String(token.dropFirst("field:".count))
            guard !label.isEmpty else { return nil }
            self = .custom(label)
            return
        }
        switch token.lowercased() {
        case "username", "user", "email", "login": self = .username
        case "password", "pass": self = .password
        case "totp", "otp", "2fa", "mfa": self = .totp
        case "notes", "note": self = .notes
        case "website", "host", "url", "uri": self = .website
        default: return nil
        }
    }
}

/// One requested name, before it is resolved against the index.
public struct RequestedName: Equatable, Sendable {
    public let name: String
    public let field: FieldKind?
}

/// `--item REF NAME[=FIELD]...` as typed by the agent.
public struct RequestedItem: Equatable, Sendable {
    public let reference: String
    public var names: [RequestedName]
}

public struct AskRequest: Equatable, Sendable {
    public let message: String
    public let items: [RequestedItem]

    public var allNames: [String] { items.flatMap { $0.names.map(\.name) } }
}

/// Parses `ask` arguments. Every name follows the `--item` it comes from.
public func parseAskArguments(_ args: [String]) throws -> AskRequest {
    var message: String?
    var items: [RequestedItem] = []
    var index = 0
    var optionsEnded = false
    func value(for flag: String) throws -> String {
        guard index + 1 < args.count else { throw GriphookError.usage("\(flag) needs a value.") }
        index += 1
        return args[index]
    }
    while index < args.count {
        let arg = args[index]
        if !optionsEnded {
            if arg == "--" { optionsEnded = true; index += 1; continue }
            if arg == "-m" || arg == "--message" {
                message = try value(for: arg)
                index += 1
                continue
            }
            if arg.hasPrefix("--message=") {
                message = String(arg.dropFirst("--message=".count))
                index += 1
                continue
            }
            if arg == "-i" || arg == "--item" {
                let reference = try value(for: arg).trimmingCharacters(in: .whitespaces)
                guard !reference.isEmpty else { throw GriphookError.usage("--item needs an item ID or name from `griphook search`.") }
                items.append(RequestedItem(reference: reference, names: []))
                index += 1
                continue
            }
            if arg.hasPrefix("--item=") {
                let reference = String(arg.dropFirst("--item=".count)).trimmingCharacters(in: .whitespaces)
                guard !reference.isEmpty else { throw GriphookError.usage("--item needs an item ID or name from `griphook search`.") }
                items.append(RequestedItem(reference: reference, names: []))
                index += 1
                continue
            }
            if arg.hasPrefix("-") && arg.count > 1 {
                throw GriphookError.usage("Unknown option \(arg). See `griphook ask --help`.")
            }
        }
        guard !items.isEmpty else {
            throw GriphookError.usage("Put --item ITEM before \(arg). Find items with `griphook search QUERY`.")
        }
        let name: String
        var field: FieldKind?
        if let eq = arg.firstIndex(of: "=") {
            name = String(arg[..<eq])
            let token = String(arg[arg.index(after: eq)...])
            guard let kind = FieldKind(token: token) else {
                throw GriphookError.usage("Unknown field \"\(token)\" in \(arg). Use password, username, totp, notes, website or field:LABEL.")
            }
            field = kind
        } else {
            name = arg
        }
        items[items.count - 1].names.append(RequestedName(name: name, field: field))
        index += 1
    }

    guard let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw GriphookError.usage("griphook ask needs -m REASON: one or two sentences on why you need the credential.")
    }
    guard !items.isEmpty else {
        throw GriphookError.usage("Name an item with --item ITEM, then the names to fill from it. Find items with `griphook search QUERY`.")
    }
    for item in items where item.names.isEmpty {
        throw GriphookError.usage("--item \(item.reference) has no names after it, for example GITHUB_PASSWORD.")
    }
    let request = AskRequest(message: message.trimmingCharacters(in: .whitespacesAndNewlines), items: items)
    try validateNames(request.allNames)
    return request
}

extension VaultIndex {
    /// Finds an item by exact ID, or by a name that matches exactly one item (case-insensitive).
    public func resolve(_ reference: String) throws -> IndexItem {
        if let item = items.first(where: { $0.id == reference }) { return item }
        let matches = items.filter { $0.name.caseInsensitiveCompare(reference) == .orderedSame }
        if matches.count == 1 { return matches[0] }
        if matches.count > 1 {
            let list = matches.map { "  \($0.id)  \($0.name)\($0.detail.isEmpty ? "" : "  (\($0.detail))")" }.joined(separator: "\n")
            throw GriphookError.usage("\"\(reference)\" matches \(matches.count) items. Pass one ID with --item:\n\(list)")
        }
        throw GriphookError.usage("No item \"\(reference)\" in the index. Run `griphook search \(reference)`. If it was just added to the vault, ask the human to run `griphook sync`.")
    }

    /// Resolves every requested name to an item and field.
    public func mappings(for request: AskRequest) throws -> [Mapping] {
        var mappings: [Mapping] = []
        for requested in request.items {
            let item = try resolve(requested.reference)
            for entry in requested.names {
                let available = item.availableFields
                let field: FieldKind
                if let wanted = entry.field {
                    guard available.contains(wanted) else {
                        throw GriphookError.usage("\(item.name) has no \(wanted.token). Its fields: \(available.map(\.token).joined(separator: ", ")).")
                    }
                    field = wanted
                } else if let guess = guessField(forName: entry.name, item: item) {
                    field = guess
                } else {
                    throw GriphookError.usage("\(item.name) has no fields to give for \(entry.name).")
                }
                mappings.append(Mapping(name: entry.name, item: item, field: field))
            }
        }
        return mappings
    }
}

/// What `griphook search` prints for one item. Metadata only.
public struct SearchResult: Encodable {
    public let id: String
    public let name: String
    public let type: String
    public let username: String?
    public let hosts: [String]
    public let folder: String?
    public let fields: [String]

    public init(_ item: IndexItem) {
        id = item.id
        name = item.name
        type = ["", "login", "note", "card", "identity", "ssh-key"].indices.contains(item.type)
            ? ["", "login", "note", "card", "identity", "ssh-key"][item.type] : "other"
        username = item.username
        hosts = item.hosts
        folder = item.folder
        fields = item.availableFields.map(\.token)
    }
}
