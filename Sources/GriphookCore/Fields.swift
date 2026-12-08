import Foundation

/// Which part of a vault item a requested name receives.
public enum FieldKind: Equatable, Hashable, Codable, Sendable {
    case username
    case password
    case totp
    case notes
    case website
    case custom(String)

    /// Usernames and website hosts are released after a click, without Touch ID.
    public var isCheap: Bool {
        switch self {
        case .username, .website: return true
        default: return false
        }
    }

    public var title: String {
        switch self {
        case .username: return "Username"
        case .password: return "Password"
        case .totp: return "TOTP code"
        case .notes: return "Notes"
        case .website: return "Website host"
        case .custom(let label): return label
        }
    }

    /// Short lowercase form for the Touch ID sheet.
    public var shortTitle: String {
        switch self {
        case .username: return "username"
        case .password: return "password"
        case .totp: return "TOTP"
        case .notes: return "notes"
        case .website: return "host"
        case .custom(let label): return label
        }
    }
}

private func normalized(_ text: String) -> String {
    text.uppercased().filter { $0.isLetter || $0.isNumber }
}

/// Guesses the field for `name` on `item`:
/// USER/EMAIL/LOGIN → Username, TOTP/OTP/2FA/MFA → TOTP, HOST/URL/WEBSITE → Website,
/// else a custom field whose label matches, else Password.
public func guessField(forName name: String, item: IndexItem) -> FieldKind? {
    let available = item.availableFields
    let words = Set(name.uppercased().split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == "." }).map(String.init))
    let key = normalized(name)
    for kind in available {
        if case .custom(let label) = kind {
            let wanted = normalized(label)
            guard !wanted.isEmpty else { continue }
            if key == wanted || key.hasSuffix(wanted) { return kind }
        }
    }
    if !words.isDisjoint(with: ["USER", "USERNAME", "EMAIL", "LOGIN"]), available.contains(.username) { return .username }
    if !words.isDisjoint(with: ["TOTP", "OTP", "2FA", "MFA"]), available.contains(.totp) { return .totp }
    if !words.isDisjoint(with: ["HOST", "URL", "WEBSITE", "DOMAIN"]), available.contains(.website) { return .website }
    if !words.isDisjoint(with: ["NOTE", "NOTES"]), available.contains(.notes) { return .notes }
    if available.contains(.password), item.hasPassword { return .password }
    if let hidden = item.fields.first(where: { $0.isHidden }) { return .custom(hidden.label) }
    if available.contains(.notes) { return .notes }
    return available.first
}

/// Extracts exactly one mapped field from a full `bw get item` object.
public func extractField(_ kind: FieldKind, from item: [String: Any], now: Date = Date()) throws -> String {
    let login = item["login"] as? [String: Any]
    func nonEmpty(_ value: String?, _ what: String) throws -> String {
        guard let value, !value.isEmpty else {
            throw GriphookError.itemMissing("\((item["name"] as? String) ?? "The item") has no \(what).")
        }
        return value
    }
    switch kind {
    case .username:
        return try nonEmpty(login?["username"] as? String, "username")
    case .password:
        return try nonEmpty(login?["password"] as? String, "password")
    case .notes:
        return try nonEmpty(item["notes"] as? String, "notes")
    case .website:
        let uris = (login?["uris"] as? [[String: Any]] ?? []).compactMap { $0["uri"] as? String }
        return try nonEmpty(uris.lazy.compactMap(hostOf).first, "website")
    case .totp:
        let seed = try nonEmpty(login?["totp"] as? String, "TOTP")
        return try TOTP(uri: seed).code(at: now)
    case .custom(let label):
        let fields = item["fields"] as? [[String: Any]] ?? []
        guard let field = fields.first(where: { ($0["name"] as? String) == label }) else {
            throw GriphookError.itemMissing("\((item["name"] as? String) ?? "The item") no longer has a field named \(label).")
        }
        return try nonEmpty(field["value"] as? String, label)
    }
}
