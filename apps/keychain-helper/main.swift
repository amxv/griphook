// griphook-keychain: the only program that touches Griphook's login-Keychain item.
//
// macOS pins a Keychain item to the exact build hash (cdhash) of the program that
// created it when that program has no Apple Team ID. This helper is therefore built
// and signed once, committed as a binary, and shipped unchanged in every release, so
// its hash never changes while the main `griphook` program is updated freely.
//
// It serves only a parent process signed as Griphook with Griphook's release
// certificate. Do not change this file without a plan for existing installs: a new
// helper hash means every user must run `griphook setup` again.
//
// Usage (by griphook only):
//   griphook-keychain load ACCOUNT     writes the item's bytes to stdout
//   griphook-keychain save ACCOUNT     reads the new bytes from descriptor 3
//   griphook-keychain delete ACCOUNT
// Exit codes: 0 ok, 2 usage, 3 caller is not Griphook, 4 not found, 5 access denied,
// 6 keychain locked, 7 other Keychain error.

import Foundation
import Security

let service = "xyz.ashray.griphook"
let requirement = "identifier \"xyz.ashray.griphook\" and certificate root = H\"2f1580a046573b28fc54cf72ea10918bed4267c6\""

func fail(_ code: Int32, _ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func parentIsGriphook() -> Bool {
    var code: SecCode?
    let attributes = [kSecGuestAttributePid: getppid()] as CFDictionary
    guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
    var parsed: SecRequirement?
    guard SecRequirementCreateWithString(requirement as CFString, [], &parsed) == errSecSuccess, let parsed else { return false }
    return SecCodeCheckValidity(code, [], parsed) == errSecSuccess
}

func exitCode(for status: OSStatus) -> Int32 {
    switch status {
    case errSecItemNotFound: return 4
    case errSecAuthFailed: return 5
    case errSecInteractionNotAllowed: return 6
    default: return 7
    }
}

let args = CommandLine.arguments
guard args.count == 3, !args[2].isEmpty else { fail(2, "usage: griphook-keychain load|save|delete ACCOUNT") }
guard parentIsGriphook() else { fail(3, "griphook-keychain serves only Griphook") }

// Never show a Keychain dialog; Griphook reports problems itself.
SecKeychainSetUserInteractionAllowed(false)
let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: service,
    kSecAttrAccount as String: args[2],
]

switch args[1] {
case "load":
    var request = query
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    guard status == errSecSuccess, let data = result as? Data else { fail(exitCode(for: status), "load failed: \(status)") }
    FileHandle.standardOutput.write(data)
case "save":
    guard let data = FileHandle(fileDescriptor: 3, closeOnDealloc: true).readDataToEndOfFile() as Data?, !data.isEmpty else {
        fail(2, "save needs the bytes on descriptor 3")
    }
    let removed = SecItemDelete(query as CFDictionary)
    guard removed == errSecSuccess || removed == errSecItemNotFound else { fail(exitCode(for: removed), "replace failed: \(removed)") }
    var item = query
    item[kSecValueData as String] = data
    item[kSecAttrLabel as String] = "Griphook"
    item[kSecAttrDescription as String] = "Griphook sealed Bitwarden master password"
    let status = SecItemAdd(item as CFDictionary, nil)
    guard status == errSecSuccess else { fail(exitCode(for: status), "save failed: \(status)") }
case "delete":
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else { fail(exitCode(for: status), "delete failed: \(status)") }
default:
    fail(2, "usage: griphook-keychain load|save|delete ACCOUNT")
}
