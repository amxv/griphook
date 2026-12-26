import Foundation

/// One requested name mapped to an item field.
public struct Mapping: Equatable, Sendable {
    public let name: String
    public let item: IndexItem
    public let field: FieldKind

    public init(name: String, item: IndexItem, field: FieldKind) {
        self.name = name
        self.item = item
        self.field = field
    }
}

public enum ReleaseStage: Sendable {
    case touchID
    case waitingForOtherRequest
    case fetching
    case saving
}

/// Mappings grouped by vault item, in request order.
public func groupByItem(_ mappings: [Mapping]) -> [(item: IndexItem, fields: [FieldKind])] {
    var groups: [(item: IndexItem, fields: [FieldKind])] = []
    for mapping in mappings {
        if let i = groups.firstIndex(where: { $0.item.id == mapping.item.id }) {
            if !groups[i].fields.contains(mapping.field) { groups[i].fields.append(mapping.field) }
        } else {
            groups.append((mapping.item, [mapping.field]))
        }
    }
    return groups
}

/// "username, password and TOTP"
public func fieldList(_ fields: [FieldKind]) -> String {
    joinedList(fields.map(\.shortTitle))
}

func joinedList(_ parts: [String]) -> String {
    switch parts.count {
    case 0: return ""
    case 1: return parts[0]
    default: return parts.dropLast().joined(separator: ", ") + " and " + parts.last!
    }
}

/// "GitHub (mira-okafor)"
public func itemLabel(_ item: IndexItem) -> String {
    guard let username = item.username, !username.isEmpty else { return item.name }
    return "\(item.name) (\(username))"
}

/// Builds the Touch ID text, which the system shows as "Griphook is trying to <reason>."
/// The agent's reason is in the window behind the sheet, so it is not repeated here.
public func touchIDReason(mappings: [Mapping]) -> String {
    let parts = groupByItem(mappings).map { "\(itemLabel($0.item)) \(fieldList($0.fields))" }
    return "give an agent " + (parts.count <= 2 ? parts.joined(separator: ", and ") : parts.joined(separator: "; "))
}

/// Fetches the mapped values: from the index for usernames and hosts only,
/// otherwise through one Touch ID, unlock, sync, get, and lock.
public struct Releaser: Sendable {
    public let paths: Paths
    public let bitwarden: Bitwarden
    public let userID: String
    /// Opens the sealed master password given the Touch ID reason. Real runs use the Secure Enclave.
    public let openMaster: @Sendable (String) throws -> Data
    /// Drops the sealed master password after Bitwarden rejects it.
    public let forgetMaster: @Sendable () -> Void
    public let indexMaxAge: TimeInterval

    public init(paths: Paths, bitwarden: Bitwarden, userID: String, indexMaxAge: TimeInterval = 3600,
                openMaster: @escaping @Sendable (String) throws -> Data, forgetMaster: @escaping @Sendable () -> Void) {
        self.paths = paths
        self.bitwarden = bitwarden
        self.userID = userID
        self.indexMaxAge = indexMaxAge
        self.openMaster = openMaster
        self.forgetMaster = forgetMaster
    }

    public static func needsTouchID(_ mappings: [Mapping]) -> Bool {
        mappings.contains { !$0.field.isCheap }
    }

    public func release(_ mappings: [Mapping], now: @escaping () -> Date = Date.init, stage: (ReleaseStage) -> Void = { _ in }) throws -> [(name: String, value: String)] {
        if !Releaser.needsTouchID(mappings) {
            return try mappings.map { ($0.name, try cheapValue($0)) }
        }

        return try withUnlockedVault(reason: touchIDReason(mappings: mappings), stage: stage) { session in
            try fetch(mappings, session: session, now: now)
        }
    }

    /// One Touch ID, then the vault lock, unlock and sync. `body` runs with the
    /// session key; the vault locks again afterwards, whatever happens.
    func withUnlockedVault<T>(reason: String, stage: (ReleaseStage) -> Void, _ body: (String) throws -> T) throws -> T {
        stage(.touchID)
        var master = try openMaster(reason)
        defer { master.resetBytes(in: 0..<master.count) }

        let lock = VaultLock(paths: paths, bitwarden: bitwarden)
        try lock.acquire(waiting: { stage(.waitingForOtherRequest) })
        defer { lock.relock() }
        stage(.fetching)
        try lock.markUnlocking()

        let session: String
        do {
            session = try bitwarden.unlock(masterPassword: master)
        } catch GriphookError.setupInvalid(let message) {
            forgetMaster()
            throw GriphookError.setupInvalid(message)
        }
        master.resetBytes(in: 0..<master.count)
        try bitwarden.sync(session: session)
        return try body(session)
    }

    /// Refreshes `index.json` when it is older than `indexMaxAge`, or always with `force`.
    func refreshIndexIfNeeded(session: String, now: Date, force: Bool = false) {
        let index = VaultIndex.load(paths)
        if force || index == nil || now.timeIntervalSince(index!.builtAt) > indexMaxAge {
            try? VaultIndex.refresh(bitwarden: bitwarden, session: session, paths: paths, now: now)
        }
    }

    private func fetch(_ mappings: [Mapping], session: String, now: () -> Date) throws -> [(name: String, value: String)] {
        var items: [String: [String: Any]] = [:]
        var missing: [String] = []
        for mapping in mappings where items[mapping.item.id] == nil {
            if let item = try bitwarden.getItem(id: mapping.item.id, session: session) {
                items[mapping.item.id] = item
            } else {
                missing.append(mapping.item.name)
            }
        }

        refreshIndexIfNeeded(session: session, now: now(), force: !missing.isEmpty)
        if let name = missing.first {
            throw GriphookError.itemMissing("\(name) is no longer in the vault. Pick another item.")
        }

        var values: [(name: String, value: String)] = []
        for mapping in mappings {
            values.append((mapping.name, try extractField(mapping.field, from: items[mapping.item.id]!, now: now())))
        }
        return values
    }

    private func cheapValue(_ mapping: Mapping) throws -> String {
        switch mapping.field {
        case .username:
            guard let username = mapping.item.username, !username.isEmpty else {
                throw GriphookError.itemMissing("\(mapping.item.name) has no username.")
            }
            return username
        case .website:
            guard let host = mapping.item.hosts.first else { throw GriphookError.itemMissing("\(mapping.item.name) has no website.") }
            return host
        default:
            throw GriphookError.io("internal error: \(mapping.field.title) needs Touch ID")
        }
    }
}
