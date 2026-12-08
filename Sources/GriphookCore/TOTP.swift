import CryptoKit
import Foundation

/// RFC 6238 codes computed locally, so TOTP needs no Bitwarden Premium.
public struct TOTP: Equatable, Sendable {
    public enum Algorithm: String, Sendable { case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512" }

    public let secret: Data
    public let digits: Int
    public let period: Int
    public let algorithm: Algorithm

    /// Accepts a bare base32 secret or an `otpauth://totp/...` URI.
    public init(uri text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var secretText = trimmed
        var digits = 6
        var period = 30
        var algorithm = Algorithm.sha1
        if trimmed.lowercased().hasPrefix("otpauth://") {
            guard let components = URLComponents(string: trimmed), components.host?.lowercased() == "totp" else {
                throw GriphookError.itemMissing("Only time-based (TOTP) codes are supported.")
            }
            secretText = ""
            for query in components.queryItems ?? [] {
                switch query.name.lowercased() {
                case "secret": secretText = query.value ?? ""
                case "digits": digits = Int(query.value ?? "") ?? 6
                case "period": period = Int(query.value ?? "") ?? 30
                case "algorithm": algorithm = Algorithm(rawValue: (query.value ?? "").uppercased()) ?? .sha1
                default: break
                }
            }
        } else if trimmed.lowercased().hasPrefix("steam://") {
            throw GriphookError.itemMissing("Steam Guard codes are not supported.")
        }
        guard let secret = base32Decode(secretText), !secret.isEmpty, (6...10).contains(digits), period > 0 else {
            throw GriphookError.itemMissing("The TOTP secret could not be read.")
        }
        self.secret = secret
        self.digits = digits
        self.period = period
        self.algorithm = algorithm
    }

    public func code(at date: Date) -> String {
        var counter = UInt64(date.timeIntervalSince1970 / Double(period)).bigEndian
        let message = Data(bytes: &counter, count: 8)
        let key = SymmetricKey(data: secret)
        let mac: [UInt8]
        switch algorithm {
        case .sha1: mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: mac = Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: mac = Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let value = (UInt32(mac[offset] & 0x7f) << 24) | (UInt32(mac[offset + 1]) << 16)
            | (UInt32(mac[offset + 2]) << 8) | UInt32(mac[offset + 3])
        var modulus: UInt64 = 1
        for _ in 0..<digits { modulus *= 10 }
        let code = String(UInt64(value) % modulus)
        return String(repeating: "0", count: digits - code.count) + code
    }
}

func base32Decode(_ text: String) -> Data? {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    var lookup: [Character: UInt8] = [:]
    for (i, ch) in alphabet.enumerated() { lookup[ch] = UInt8(i) }
    var buffer: UInt32 = 0
    var bits = 0
    var out = Data()
    for ch in text.uppercased() where ch != "=" && ch != " " && ch != "-" {
        guard let value = lookup[ch] else { return nil }
        buffer = (buffer << 5) | UInt32(value)
        bits += 5
        if bits >= 8 {
            bits -= 8
            out.append(UInt8((buffer >> UInt32(bits)) & 0xff))
        }
    }
    return out
}
