import Foundation

/// A new login item to save in the vault.
public struct NewLogin: Equatable, Sendable {
    public let name: String
    public let username: String?
    public let uris: [String]
    public let password: PasswordSource

    public init(name: String, username: String?, uris: [String], password: PasswordSource) {
        self.name = name
        self.username = username
        self.uris = uris
        self.password = password
    }

    /// "Netflix (mira@example.com)"
    public var label: String {
        guard let username, !username.isEmpty else { return name }
        return "\(name) (\(username))"
    }

    public var hosts: [String] {
        var hosts: [String] = []
        for uri in uris { if let host = hostOf(uri), !hosts.contains(host) { hosts.append(host) } }
        return hosts
    }
}

/// Changes to an existing login item: its password, username and autofill websites.
public struct LoginUpdate: Equatable, Sendable {
    public let item: IndexItem
    public let password: PasswordSource?
    public let username: String?
    /// Websites to add, as full URIs.
    public let addURIs: [String]
    /// Hosts whose websites are removed.
    public let removeHosts: [String]
    /// Also deliver the password being replaced, for a website's change-password form.
    public let giveOld: Bool

    public init(item: IndexItem, password: PasswordSource? = nil, username: String? = nil,
                addURIs: [String] = [], removeHosts: [String] = [], giveOld: Bool = false) {
        self.item = item
        self.password = password
        self.username = username
        self.addURIs = addURIs
        self.removeHosts = removeHosts
        self.giveOld = giveOld
    }

    public var changesWebsites: Bool { !addURIs.isEmpty || !removeHosts.isEmpty }

    /// "password, username and websites"
    public var changedParts: [String] {
        var parts: [String] = []
        if password != nil { parts.append("password") }
        if username != nil { parts.append("username") }
        if changesWebsites { parts.append("websites") }
        return parts
    }

    /// The item's hosts after the change.
    public var hostsAfter: [String] {
        var hosts = item.hosts.filter { !removeHosts.contains($0) }
        for uri in addURIs { if let host = hostOf(uri), !hosts.contains(host) { hosts.append(host) } }
        return hosts
    }

    /// Index field tokens the change touches, for the release log.
    var fieldTokens: [String] {
        changedParts.map { $0 == "websites" ? "website" : $0 }
    }
}

/// A change to the vault that the human approves with Touch ID.
public enum VaultChange: Equatable, Sendable {
    case create(NewLogin)
    case update(LoginUpdate)
    /// Moves an item of any type to Bitwarden's trash.
    case delete(IndexItem)

    /// The file names delivered after the change.
    public static let newPasswordName = "password"
    public static let oldPasswordName = "old_password"

    /// Shown as "Griphook is trying to <reason>."
    public var touchIDReason: String {
        switch self {
        case .create(let login):
            return "save a new login, \(login.label), to your vault"
        case .update(let update):
            let base = "change the \(joinedList(update.changedParts)) of \(itemLabel(update.item))"
            return update.giveOld ? base + " and give an agent the old password" : base + " in your vault"
        case .delete(let item):
            return "move \(itemLabel(item)) to your vault's trash"
        }
    }
}

/// What a vault change produced: the delivered values and the item it touched.
public struct ChangeResult: Sendable {
    public let values: [(name: String, value: String)]
    public let itemID: String
}

extension Releaser {
    /// One Touch ID, then unlock, sync, write and lock. Returns the new password
    /// (and the old one, when asked) for delivery. Bitwarden keeps the replaced
    /// password in the item's password history.
    public func apply(_ change: VaultChange, now: @escaping () -> Date = Date.init,
                      stage: (ReleaseStage) -> Void = { _ in }) throws -> ChangeResult {
        try withUnlockedVault(reason: change.touchIDReason, stage: stage) { session in
            switch change {
            case .create(let login):
                return try create(login, session: session, now: now(), stage: stage)
            case .update(let update):
                return try self.update(update, session: session, now: now(), stage: stage)
            case .delete(let item):
                return try trash(item, session: session, now: now(), stage: stage)
            }
        }
    }

    private func newPassword(_ source: PasswordSource) throws -> String {
        switch source {
        case .generate(let options): return try bitwarden.generate(options.bitwardenArguments)
        case .supplied(let value): return value
        }
    }

    private func create(_ login: NewLogin, session: String, now: Date, stage: (ReleaseStage) -> Void) throws -> ChangeResult {
        let password = try newPassword(login.password)
        let item: [String: Any] = [
            "type": 1,
            "name": login.name,
            "notes": NSNull(),
            "favorite": false,
            "fields": [Any](),
            "login": [
                "uris": login.uris.map { ["match": NSNull(), "uri": $0] as [String: Any] },
                "username": login.username.map { $0 as Any } ?? NSNull(),
                "password": password,
                "totp": NSNull(),
            ] as [String: Any],
            "folderId": NSNull(),
            "organizationId": NSNull(),
            "collectionIds": NSNull(),
            "reprompt": 0,
        ]
        stage(.saving)
        let stored = try bitwarden.createItem(item, session: session)
        guard let id = stored["id"] as? String,
              (stored["login"] as? [String: Any])?["password"] as? String == password else {
            throw GriphookError.bitwarden("Bitwarden did not confirm the new login. Check the vault before trying again.")
        }
        refreshIndexIfNeeded(session: session, now: now, force: true)
        return ChangeResult(values: [(VaultChange.newPasswordName, password)], itemID: id)
    }

    private func update(_ change: LoginUpdate, session: String, now: Date, stage: (ReleaseStage) -> Void) throws -> ChangeResult {
        guard var item = try bitwarden.getItem(id: change.item.id, session: session) else {
            refreshIndexIfNeeded(session: session, now: now, force: true)
            throw GriphookError.itemMissing("\(change.item.name) is no longer in the vault. Pick another item.")
        }
        guard item["type"] as? Int == 1, var login = item["login"] as? [String: Any] else {
            throw GriphookError.usage("\(change.item.name) is not a login item.")
        }
        let old = login["password"] as? String ?? ""
        if change.giveOld && old.isEmpty {
            throw GriphookError.itemMissing("\(change.item.name) has no current password to give.")
        }
        var password: String?
        if let source = change.password {
            let value = try newPassword(source)
            if value == old {
                throw GriphookError.usage("The new password is the same as the current one. Nothing was changed.")
            }
            login["password"] = value
            password = value
        }
        if let username = change.username {
            login["username"] = username
        }
        var expectedHosts: Set<String> = []
        if change.changesWebsites {
            var uris = (login["uris"] as? [[String: Any]] ?? []).filter { entry in
                guard let host = (entry["uri"] as? String).flatMap(hostOf) else { return true }
                return !change.removeHosts.contains(host)
            }
            for uri in change.addURIs { uris.append(["match": NSNull(), "uri": uri]) }
            login["uris"] = uris
            expectedHosts = Set(uris.compactMap { ($0["uri"] as? String).flatMap(hostOf) })
        }
        item["login"] = login
        stage(.saving)
        let stored = try bitwarden.editItem(id: change.item.id, item, session: session)
        let storedLogin = stored["login"] as? [String: Any]
        let storedHosts = Set((storedLogin?["uris"] as? [[String: Any]] ?? []).compactMap { ($0["uri"] as? String).flatMap(hostOf) })
        guard password == nil || storedLogin?["password"] as? String == password,
              change.username == nil || storedLogin?["username"] as? String == change.username,
              !change.changesWebsites || storedHosts == expectedHosts else {
            throw GriphookError.bitwarden("Bitwarden did not confirm the change. Check the item before trying again.")
        }
        // Usernames and websites are in the index, so refresh it for search.
        refreshIndexIfNeeded(session: session, now: now,
                             force: change.username != nil || change.changesWebsites || (password != nil && !change.item.hasPassword))
        var values: [(name: String, value: String)] = []
        if let password { values.append((VaultChange.newPasswordName, password)) }
        if change.giveOld { values.append((VaultChange.oldPasswordName, old)) }
        return ChangeResult(values: values, itemID: change.item.id)
    }

    private func trash(_ item: IndexItem, session: String, now: Date, stage: (ReleaseStage) -> Void) throws -> ChangeResult {
        guard try bitwarden.getItem(id: item.id, session: session) != nil else {
            refreshIndexIfNeeded(session: session, now: now, force: true)
            throw GriphookError.itemMissing("\(item.name) is no longer in the vault.")
        }
        stage(.saving)
        try bitwarden.trashItem(id: item.id, session: session)
        refreshIndexIfNeeded(session: session, now: now, force: true)
        return ChangeResult(values: [], itemID: item.id)
    }
}
