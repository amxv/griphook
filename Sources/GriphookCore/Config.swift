import Foundation

public enum TouchIDPolicy: String, Codable, Sendable {
    /// Fingerprint only. Enrolling a new finger invalidates the key.
    case biometryCurrentSet
    /// Fingerprint, Apple Watch or the Mac login password.
    case userPresence
}

/// Non-sensitive settings in `config.json`.
public struct Config: Codable, Equatable, Sendable {
    public var bwPath: String?
    public var server: String?
    public var touchIDPolicy: TouchIDPolicy
    public var autoDeleteSeconds: Int
    public var userID: String?
    public var email: String?
    /// When setup sealed the master password into the Keychain.
    public var sealedAt: Date?

    public static let defaultAutoDeleteSeconds = 60

    public init(
        bwPath: String? = nil,
        server: String? = nil,
        touchIDPolicy: TouchIDPolicy = .biometryCurrentSet,
        autoDeleteSeconds: Int = Config.defaultAutoDeleteSeconds,
        userID: String? = nil,
        email: String? = nil,
        sealedAt: Date? = nil
    ) {
        self.bwPath = bwPath
        self.server = server
        self.touchIDPolicy = touchIDPolicy
        self.autoDeleteSeconds = autoDeleteSeconds
        self.userID = userID
        self.email = email
        self.sealedAt = sealedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bwPath = try c.decodeIfPresent(String.self, forKey: .bwPath)
        server = try c.decodeIfPresent(String.self, forKey: .server)
        touchIDPolicy = try c.decodeIfPresent(TouchIDPolicy.self, forKey: .touchIDPolicy) ?? .biometryCurrentSet
        autoDeleteSeconds = try c.decodeIfPresent(Int.self, forKey: .autoDeleteSeconds) ?? Config.defaultAutoDeleteSeconds
        userID = try c.decodeIfPresent(String.self, forKey: .userID)
        email = try c.decodeIfPresent(String.self, forKey: .email)
        sealedAt = try c.decodeIfPresent(Date.self, forKey: .sealedAt)
    }

    public static func load(_ paths: Paths) -> Config {
        guard let data = try? Data(contentsOf: paths.config),
              let config = try? JSONDecoder().decode(Config.self, from: data) else {
            return Config()
        }
        return config
    }

    public func save(_ paths: Paths) throws {
        try ensurePrivateDirectory(paths.stateDir)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try writePrivateFile(try encoder.encode(self), to: paths.config)
    }
}

/// Parses durations such as `90s`, `5m`, `1h30m` or a bare number of seconds.
public func parseDuration(_ text: String) -> Int? {
    let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
    guard !trimmed.isEmpty else { return nil }
    if let seconds = Int(trimmed) { return seconds > 0 ? seconds : nil }
    var total = 0
    var number = ""
    for ch in trimmed {
        if ch.isASCII, ch.isNumber {
            number.append(ch)
            continue
        }
        guard let value = Int(number) else { return nil }
        switch ch {
        case "s": total += value
        case "m": total += value * 60
        case "h": total += value * 3600
        default: return nil
        }
        number = ""
    }
    guard number.isEmpty, total > 0 else { return nil }
    return total
}

/// Formats seconds compactly: `30s`, `5m`, `1h30m`.
public func formatDuration(_ seconds: Int) -> String {
    let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
    var out = ""
    if h > 0 { out += "\(h)h" }
    if m > 0 { out += "\(m)m" }
    if s > 0 || out.isEmpty { out += "\(s)s" }
    return out
}

/// Bounds for the auto-delete timeout.
public let autoDeleteRange = 10...(24 * 3600)
