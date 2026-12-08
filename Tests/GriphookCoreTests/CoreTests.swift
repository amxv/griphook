import CryptoKit
import Foundation
import XCTest
@testable import GriphookCore

final class RequestParsingTests: XCTestCase {
    func testParsesItemsNamesAndFields() throws {
        let request = try parseAskArguments(["-m", "Rotate the key.", "--item", "GitHub", "GH_USER", "GH_PASS=password", "-i", "abc", "TOKEN=field:API Key"])
        XCTAssertEqual(request.message, "Rotate the key.")
        XCTAssertEqual(request.items.count, 2)
        XCTAssertEqual(request.items[0].names, [RequestedName(name: "GH_USER", field: nil), RequestedName(name: "GH_PASS", field: .password)])
        XCTAssertEqual(request.items[1].names, [RequestedName(name: "TOKEN", field: .custom("API Key"))])
    }

    func testUsageErrors() {
        let cases: [[String]] = [
            ["--item", "GitHub", "A"],
            ["-m", "", "--item", "GitHub", "A"],
            ["-m", "   ", "--item", "GitHub", "A"],
            ["-m", "why", "A"],
            ["-m", "why", "--item", "GitHub"],
            ["-m", "why", "--item", "GitHub", "A", "A"],
            ["-m", "why", "--item", "GitHub", "a/b"],
            ["-m", "why", "--item", "GitHub", ".."],
            ["-m", "why", "--item", "GitHub", "."],
            ["-m", "why", "--item", "GitHub", "A\u{0}B"],
            ["-m", "why", "--item", "GitHub", "A=bogus"],
            ["-m", "why", "--bogus", "--item", "GitHub", "A"],
            ["-m"],
        ]
        for args in cases {
            XCTAssertThrowsError(try parseAskArguments(args), "\(args)") { error in
                XCTAssertEqual((error as? GriphookError)?.exitCode, .usageOrCancelled, "\(args)")
            }
        }
    }

    func testResolveByIDNameAndAmbiguity() throws {
        let index = VaultIndex(builtAt: Date(), items: [
            sampleItem(id: "1", name: "GitHub", username: "mira-okafor"),
            sampleItem(id: "2", name: "GitHub", username: "bot"),
            sampleItem(id: "3", name: "OpenAI", username: "dev@example.com"),
        ])
        XCTAssertEqual(try index.resolve("2").username, "bot")
        XCTAssertEqual(try index.resolve("openai").id, "3")
        XCTAssertThrowsError(try index.resolve("GitHub")) { error in
            XCTAssertTrue("\(error)".contains("matches 2 items"))
        }
        XCTAssertThrowsError(try index.resolve("Nope"))
    }

    func testMappingsRejectMissingField() throws {
        let index = VaultIndex(builtAt: Date(), items: [sampleItem(id: "1", name: "GitHub", username: "mira-okafor")])
        let request = try parseAskArguments(["-m", "why", "--item", "1", "CODE=totp"])
        XCTAssertThrowsError(try index.mappings(for: request))
    }
}

final class DeliveryTests: XCTestCase {
    var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("griphook-test-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    func testWritesPrivateFilesWithExactBytes() throws {
        let delivery = Delivery(root: root)
        let (dir, deleteAt) = try delivery.write([("A", "secret-1"), ("B", "ünïcode\nline")], autoDeleteSeconds: 300)
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertEqual(try mode(root), 0o700)
        XCTAssertEqual(try mode(dir.appendingPathComponent("A")), 0o600)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("A")), Data("secret-1".utf8))
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("B"), encoding: .utf8), "ünïcode\nline")
        XCTAssertTrue(dir.lastPathComponent.hasPrefix("\(Int(deleteAt.timeIntervalSince1970))-"))
    }

    func testSweepRemovesExpiredOnly() throws {
        let delivery = Delivery(root: root)
        let now = Date()
        let (old, _) = try delivery.write([("A", "x")], autoDeleteSeconds: 10, now: now.addingTimeInterval(-60))
        let (fresh, _) = try delivery.write([("A", "x")], autoDeleteSeconds: 300, now: now)
        delivery.sweepExpired(now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }

    func testCleanupRemovesAtDeadlineAndRefusesOutsidePaths() throws {
        let delivery = Delivery(root: root)
        let (dir, _) = try delivery.write([("A", "x")], autoDeleteSeconds: 300)
        XCTAssertEqual(delivery.runCleanup(arguments: [dir.path, String(Int(Date().timeIntervalSince1970) - 1)]), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        XCTAssertEqual(delivery.runCleanup(arguments: [FileManager.default.temporaryDirectory.path, "0"]), 2)
        XCTAssertEqual(delivery.runCleanup(arguments: [root.appendingPathComponent("../etc").path, "0"]), 2)
        XCTAssertEqual(delivery.runCleanup(arguments: ["only-one"]), 2)
    }

    private func mode(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as! NSNumber).intValue
    }
}

final class IndexTests: XCTestCase {
    func testBuildDropsEverySecretValue() throws {
        let secrets = ["pw-SECRET-1", "JBSWY3DPEHPK3PXP", "note-SECRET-2", "hidden-SECRET-3", "text-SECRET-4"]
        let raw: [[String: Any]] = [[
            "id": "i1", "name": "GitHub", "type": 1, "folderId": "f1", "revisionDate": "2026-12-01T00:00:00Z",
            "notes": secrets[2],
            "login": ["username": "mira-okafor", "password": secrets[0], "totp": secrets[1], "uris": [["uri": "https://www.github.com/login"]]],
            "fields": [["name": "API Key", "value": secrets[3], "type": 1], ["name": "Org", "value": secrets[4], "type": 0]],
        ]]
        let index = VaultIndex.build(items: raw, folders: ["f1": "Work"])
        let encoded = String(decoding: try JSONEncoder().encode(index), as: UTF8.self)
        for secret in secrets { XCTAssertFalse(encoded.contains(secret), secret) }
        let item = index.items[0]
        XCTAssertEqual(item.hosts, ["github.com"])
        XCTAssertEqual(item.folder, "Work")
        XCTAssertTrue(item.hasTotp && item.hasPassword && item.hasNotes)
        XCTAssertEqual(item.fields, [IndexField(label: "API Key", type: 1), IndexField(label: "Org", type: 0)])
        XCTAssertEqual(item.availableFields.map(\.token), ["password", "username", "totp", "website", "notes", "field:API Key", "field:Org"])
    }

    func testSearchMatchesAllWordsAndRanksNames() {
        let index = VaultIndex(builtAt: Date(), items: [
            sampleItem(id: "1", name: "Personal", username: "github-fan"),
            sampleItem(id: "2", name: "GitHub", username: "mira-okafor"),
            sampleItem(id: "3", name: "GitLab", username: "mira-okafor"),
        ])
        XCTAssertEqual(index.search("github").map(\.id), ["2", "1"])
        XCTAssertEqual(index.search("git mira").map(\.id).sorted(), ["2", "3"])
        XCTAssertEqual(index.search("").count, 3)
    }

    func testFieldGuessing() {
        let item = IndexItem(id: "1", name: "OpenAI", type: 1, username: "dev", hosts: ["openai.com"], folder: nil, revisionDate: nil,
                             hasPassword: true, hasTotp: true, hasNotes: true,
                             fields: [IndexField(label: "API Key", type: 1), IndexField(label: "ORG_ID", type: 0)])
        let table: [(String, FieldKind)] = [
            ("OPENAI_USERNAME", .username), ("OPENAI_EMAIL", .username), ("LOGIN", .username), ("GITHUB_USER", .username),
            ("OPENAI_TOTP", .totp), ("GITHUB_2FA", .totp), ("MFA_CODE", .totp), ("OTP", .totp),
            ("OPENAI_API_KEY", .custom("API Key")), ("API_KEY", .custom("API Key")), ("OPENAI_ORG_ID", .custom("ORG_ID")),
            ("OPENAI_PASSWORD", .password), ("OPENAI", .password), ("OPENAI_HOST", .website), ("OPENAI_NOTES", .notes),
        ]
        for (name, expected) in table {
            XCTAssertEqual(guessField(forName: name, item: item), expected, name)
        }
        let note = IndexItem(id: "2", name: "Token", type: 2, username: nil, hosts: [], folder: nil, revisionDate: nil,
                             hasPassword: false, hasTotp: false, hasNotes: true, fields: [IndexField(label: "token", type: 1)])
        XCTAssertEqual(guessField(forName: "DEPLOY_SECRET", item: note), .custom("token"))
    }

    func testExtractField() throws {
        let item: [String: Any] = [
            "name": "GitHub",
            "notes": "n",
            "login": ["username": "u", "password": "p", "totp": "otpauth://totp/x?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8", "uris": [["uri": "github.com"]]],
            "fields": [["name": "API Key", "value": "k", "type": 1]],
        ]
        XCTAssertEqual(try extractField(.password, from: item), "p")
        XCTAssertEqual(try extractField(.username, from: item), "u")
        XCTAssertEqual(try extractField(.notes, from: item), "n")
        XCTAssertEqual(try extractField(.website, from: item), "github.com")
        XCTAssertEqual(try extractField(.custom("API Key"), from: item), "k")
        XCTAssertEqual(try extractField(.totp, from: item, now: Date(timeIntervalSince1970: 59)), "94287082")
        XCTAssertThrowsError(try extractField(.custom("Missing"), from: item))
    }
}

final class CryptoTests: XCTestCase {
    func testSealRoundTripWithSoftwareKey() throws {
        let key = P256.KeyAgreement.PrivateKey()
        let secret = Data("correct horse battery staple".utf8)
        let sealed = try Seal.seal(secret, to: key.publicKey, userID: "user-1")
        XCTAssertEqual(sealed.first, 1)
        XCTAssertFalse(sealed.range(of: secret) != nil)
        XCTAssertEqual(try Seal.open(sealed, with: key, userID: "user-1"), secret)
        XCTAssertThrowsError(try Seal.open(sealed, with: key, userID: "user-2"))
        XCTAssertThrowsError(try Seal.open(sealed, with: P256.KeyAgreement.PrivateKey(), userID: "user-1"))
        var tampered = sealed
        tampered[tampered.count - 1] ^= 1
        XCTAssertThrowsError(try Seal.open(tampered, with: key, userID: "user-1"))
    }

    func testTOTPMatchesRFC6238Vectors() throws {
        // RFC 6238 appendix B, SHA-1 secret "12345678901234567890".
        let totp = try TOTP(uri: "otpauth://totp/test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8&period=30")
        XCTAssertEqual(totp.code(at: Date(timeIntervalSince1970: 59)), "94287082")
        XCTAssertEqual(totp.code(at: Date(timeIntervalSince1970: 1_111_111_109)), "07081804")
        XCTAssertEqual(totp.code(at: Date(timeIntervalSince1970: 20_000_000_000)), "65353130")
        let bare = try TOTP(uri: "gezd gnbv gy3t qojq gezd gnbv gy3t qojq")
        XCTAssertEqual(bare.code(at: Date(timeIntervalSince1970: 59)), "287082")
        XCTAssertThrowsError(try TOTP(uri: "steam://ABC"))
        XCTAssertThrowsError(try TOTP(uri: "not base32 !"))
    }

    func testDurations() {
        XCTAssertEqual(parseDuration("5m"), 300)
        XCTAssertEqual(parseDuration("1h30m"), 5400)
        XCTAssertEqual(parseDuration("45"), 45)
        XCTAssertNil(parseDuration("5x"))
        XCTAssertNil(parseDuration("m"))
        XCTAssertNil(parseDuration("0"))
        XCTAssertEqual(formatDuration(300), "5m")
        XCTAssertEqual(formatDuration(5430), "1h30m30s")
        XCTAssertTrue(Bitwarden.versionIsSupported("2026.11.1"))
        XCTAssertTrue(Bitwarden.versionIsSupported("2027.1.0"))
        XCTAssertFalse(Bitwarden.versionIsSupported("2026.10.0"))
    }

    func testTouchIDReasonGroupsByItem() {
        let gh = sampleItem(id: "1", name: "GitHub", username: "mira-okafor")
        let oa = IndexItem(id: "2", name: "OpenAI", type: 1, username: nil, hosts: [], folder: nil, revisionDate: nil,
                           hasPassword: true, hasTotp: false, hasNotes: false, fields: [IndexField(label: "API Key", type: 1)])
        let reason = touchIDReason(mappings: [
            Mapping(name: "GITHUB_USERNAME", item: gh, field: .username),
            Mapping(name: "GITHUB_PASSWORD", item: gh, field: .password),
            Mapping(name: "GITHUB_TOTP", item: gh, field: .totp),
            Mapping(name: "OPENAI_API_KEY", item: oa, field: .custom("API Key")),
        ])
        XCTAssertEqual(reason, "give an agent GitHub (mira-okafor) username, password and TOTP, and OpenAI API Key")
        XCTAssertFalse(reason.contains("GITHUB_"))
    }
}

func sampleItem(id: String, name: String, username: String?) -> IndexItem {
    IndexItem(id: id, name: name, type: 1, username: username, hosts: ["\(name.lowercased()).com"], folder: nil,
              revisionDate: nil, hasPassword: true, hasTotp: false, hasNotes: false, fields: [])
}
