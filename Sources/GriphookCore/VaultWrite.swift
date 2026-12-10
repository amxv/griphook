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

/// A new password for an existing login item.
public struct PasswordChange: Equatable, Sendable {
    public let item: IndexItem
    public let password: PasswordSource
    /// Also deliver the password being replaced, for a website's change-password form.
    public let giveOld: Bool

    public init(item: IndexItem, password: PasswordSource, giveOld: Bool) {
        self.item = item
        self.password = password
        self.giveOld = giveOld
    }
}

/// A change to the vault that the human approves with Touch ID.
public enum VaultChange: Equatable, Sendable {
    case create(NewLogin)
    case update(PasswordChange)

    /// The file names delivered after the change.
    public static let newPasswordName = "password"
    public static let oldPasswordName = "old_password"

    /// Shown as "Griphook is trying to <reason>."
    public var touchIDReason: String {
        switch self {
        case .create(let login):
            return "save a new login, \(login.label), to your vault"
        case .update(let change):
            let base = "change the password of \(itemLabel(change.item))"
            return change.giveOld ? base + " and give an agent the old one" : base + " in your vault"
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

    private func update(_ change: PasswordChange, session: String, now: Date, stage: (ReleaseStage) -> Void) throws -> ChangeResult {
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
        let password = try newPassword(change.password)
        if password == old {
            throw GriphookError.usage("The new password is the same as the current one. Nothing was changed.")
        }
        login["password"] = password
        item["login"] = login
        stage(.saving)
        let stored = try bitwarden.editItem(id: change.item.id, item, session: session)
        guard (stored["login"] as? [String: Any])?["password"] as? String == password else {
            throw GriphookError.bitwarden("Bitwarden did not confirm the new password. Check the item before trying again.")
        }
        refreshIndexIfNeeded(session: session, now: now, force: !change.item.hasPassword)
        var values = [(name: VaultChange.newPasswordName, value: password)]
        if change.giveOld { values.append((VaultChange.oldPasswordName, old)) }
        return ChangeResult(values: values, itemID: change.item.id)
    }
}
