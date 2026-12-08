import CryptoKit
import Foundation
import LocalAuthentication

/// HPKE sealing of the master password to a P-256 key-agreement key.
/// Format: version byte, 2-byte big-endian encapsulated-key length, encapsulated key, ciphertext.
/// Associated data binds the seal to the Bitwarden user ID.
public enum Seal {
    static let version: UInt8 = 1
    static let ciphersuite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
    static let info = Data("griphook/v1".utf8)

    static func associatedData(userID: String) -> Data {
        Data("griphook/v1/master".utf8) + Data([0]) + Data(userID.utf8)
    }

    public static func seal(_ plaintext: Data, to publicKey: P256.KeyAgreement.PublicKey, userID: String) throws -> Data {
        var sender = try HPKE.Sender(recipientKey: publicKey, ciphersuite: ciphersuite, info: info)
        let ciphertext = try sender.seal(plaintext, authenticating: associatedData(userID: userID))
        let encapsulated = sender.encapsulatedKey
        var out = Data([version, UInt8(encapsulated.count >> 8), UInt8(encapsulated.count & 0xff)])
        out += encapsulated
        out += ciphertext
        return out
    }

    public static func open<Key: HPKEDiffieHellmanPrivateKey>(_ sealed: Data, with key: Key, userID: String) throws -> Data {
        let bytes = [UInt8](sealed)
        guard bytes.count > 3, bytes[0] == version else { throw GriphookError.setupInvalid("The sealed master password is unreadable. Run `griphook setup` again.") }
        let length = Int(bytes[1]) << 8 | Int(bytes[2])
        guard bytes.count > 3 + length else { throw GriphookError.setupInvalid("The sealed master password is unreadable. Run `griphook setup` again.") }
        let encapsulated = Data(bytes[3..<(3 + length)])
        let ciphertext = Data(bytes[(3 + length)...])
        var recipient = try HPKE.Recipient(privateKey: key, ciphersuite: ciphersuite, info: info, encapsulatedKey: encapsulated)
        return try recipient.open(ciphertext, authenticating: associatedData(userID: userID))
    }
}

/// The Secure Enclave key whose use needs Touch ID.
public enum EnclaveKey {
    public static var isAvailable: Bool { SecureEnclave.isAvailable }

    public static func accessControl(_ policy: TouchIDPolicy) throws -> SecAccessControl {
        var error: Unmanaged<CFError>?
        let flags: SecAccessControlCreateFlags = policy == .userPresence
            ? [.privateKeyUsage, .userPresence]
            : [.privateKeyUsage, .biometryCurrentSet]
        guard let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, flags, &error) else {
            throw GriphookError.io("could not create the Touch ID access control: \(error?.takeRetainedValue().localizedDescription ?? "unknown error")")
        }
        return control
    }

    /// Creates a new key. Returns its opaque blob (usable only on this Mac's Secure Enclave) and public half.
    public static func create(policy: TouchIDPolicy) throws -> (blob: Data, publicKey: P256.KeyAgreement.PublicKey) {
        guard SecureEnclave.isAvailable else { throw GriphookError.io("This Mac has no Secure Enclave.") }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: try accessControl(policy))
        return (key.dataRepresentation, key.publicKey)
    }

    public static func publicKey(blob: Data) throws -> P256.KeyAgreement.PublicKey {
        try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob).publicKey
    }

    /// Opens a sealed value. This is where the Touch ID sheet appears, reading
    /// "Griphook is trying to <reason>."
    public static func open(_ sealed: Data, blob: Data, userID: String, reason: String) throws -> Data {
        let context = LAContext()
        context.localizedReason = reason
        context.localizedCancelTitle = "Cancel"
        do {
            let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob, authenticationContext: context)
            return try Seal.open(sealed, with: key, userID: userID)
        } catch let error as GriphookError {
            throw error
        } catch {
            throw classify(error)
        }
    }

    static func classify(_ error: Error) -> GriphookError {
        let ns = error as NSError
        if ns.domain == LAErrorDomain {
            switch LAError.Code(rawValue: ns.code) {
            case .userCancel, .appCancel, .systemCancel, .userFallback, .authenticationFailed, .notInteractive:
                return .touchIDCancelled
            case .biometryLockout:
                return .io("Touch ID is locked after too many attempts. Unlock your Mac with its password, then try again.")
            case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet:
                return .setupInvalid("Touch ID is not available. Run `griphook setup` again (with --allow-password if needed).")
            default:
                break
            }
        }
        return .setupInvalid("The Touch ID key no longer works (fingerprints may have changed). Run `griphook setup` again.")
    }
}
