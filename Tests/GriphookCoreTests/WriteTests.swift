import Foundation
import os
import XCTest
@testable import GriphookCore

final class GeneratorTests: XCTestCase {
    func testDefaultsMatchBitwarden() throws {
        let options = try GeneratorOptions(arguments: [])
        XCTAssertEqual(options.bitwardenArguments, ["--uppercase", "--lowercase", "--number", "--length", "14"])
        XCTAssertEqual(options.summary, "14 characters: uppercase, lowercase and numbers")
    }

    func testCombinedShortFlagsAndValues() throws {
        let options = try GeneratorOptions(arguments: ["-ulns", "--length", "24", "--minSpecial=2", "--ambiguous"])
        XCTAssertEqual(options.bitwardenArguments,
                       ["--uppercase", "--lowercase", "--number", "--special", "--length", "24", "--minSpecial", "2", "--ambiguous"])
        XCTAssertEqual(options.summary, "24 characters: uppercase, lowercase, numbers and at least 2 symbols, no look-alike characters")
    }

    func testPassphrase() throws {
        let options = try GeneratorOptions(arguments: ["-pc", "--words", "5", "--separator", "space", "--includeNumber"])
        XCTAssertEqual(options.bitwardenArguments, ["--passphrase", "--words", "5", "--separator", "space", "--capitalize", "--includeNumber"])
        XCTAssertEqual(options.summary, "passphrase of 5 words separated by spaces, capitalized, with a number")
    }

    func testRejectsBadOptions() {
        for args in [["--length", "4"], ["--length", "x"], ["-p", "-u"], ["--words", "5"], ["--separator", "ab", "-p"],
                     ["--length", "5", "--minNumber", "3", "--minSpecial", "3"], ["-x"]] {
            XCTAssertThrowsError(try GeneratorOptions(arguments: args), "\(args)")
        }
    }
}

final class WriteRequestTests: XCTestCase {
    func testCreateWithGeneratorOptions() throws {
        let request = try parseWriteArguments(.create, ["-m", "Sign up", "--name", "Northwind", "--username", "mira@example.com",
                                                        "--url", "northwind.example", "-ulns", "--length", "24"])
        XCTAssertEqual(request.name, "Northwind")
        XCTAssertEqual(request.uris, ["https://northwind.example"])
        guard case .generate(let options) = request.password else { return XCTFail() }
        XCTAssertEqual(options.length, 24)
        XCTAssertTrue(options.special)
    }

    func testUpdateWithPasswordFileDropsOneNewline() throws {
        let request = try parseWriteArguments(.update, ["-m", "Rotate", "--item", "gh", "--with-old", "--password-file", "f"],
                                              readFile: { _ in Data("s3cret pass\n".utf8) })
        XCTAssertEqual(request.password, .supplied("s3cret pass"))
        XCTAssertTrue(request.giveOld)
    }

    func testUsageErrors() {
        let cases: [(WriteCommand, [String])] = [
            (.create, ["--name", "X", "--generate"]),                       // no reason
            (.create, ["-m", "why", "--generate"]),                         // no name
            (.create, ["-m", "why", "--name", "X"]),                        // no password source
            (.update, ["-m", "why", "--generate"]),                         // no item
            (.update, ["-m", "why", "--item", "gh"]),                       // nothing to change
            (.update, ["-m", "why", "--item", "gh", "--username", "x", "--with-old"]), // --with-old without a password
            (.update, ["-m", "why", "--item", "gh", "-u", "--password-file", "f"]),
            (.create, ["-m", "why", "--name", "X", "--with-old", "--generate"]),
            (.update, ["-m", "why", "--item", "gh", "--name", "X", "--generate"]),
            (.create, ["-m", "why", "--name", "X", "--remove-url", "a.com", "--generate"]),
            (.delete, ["-m", "why"]),                                       // no item
            (.delete, ["-m", "why", "--item", "gh", "--generate"]),
            (.delete, ["-m", "why", "--item", "gh", "-ulns"]),
            (.delete, ["-m", "why", "--item", "gh", "--username", "x"]),
            (.delete, ["--item", "gh"]),                                    // no reason
            (.create, ["-m", "why", "--name", "X", "--url", "not a url", "--generate"]),
        ]
        for (command, args) in cases {
            XCTAssertThrowsError(try parseWriteArguments(command, args, readFile: { _ in Data("pw".utf8) }), "\(args)") { error in
                XCTAssertEqual((error as? GriphookError)?.exitCode, .usageOrCancelled)
            }
        }
        XCTAssertThrowsError(try parseWriteArguments(.update, ["-m", "w", "--item", "gh", "--password-file", "f"],
                                                     readFile: { _ in Data("\n".utf8) }))
    }

    func testCreateRefusesDuplicateAndUpdateNeedsLogin() throws {
        let index = VaultIndex(builtAt: Date(), items: [
            sampleItem(id: "gh", name: "GitHub", username: "mira-okafor"),
            IndexItem(id: "note", name: "Recovery codes", type: 2, username: nil, hosts: [], folder: nil, revisionDate: nil,
                      hasPassword: false, hasTotp: false, hasNotes: true, fields: []),
        ])
        let dup = try parseWriteArguments(.create, ["-m", "w", "--name", "github", "--username", "Mira-Okafor", "--generate"])
        XCTAssertThrowsError(try index.change(for: .create, dup))
        let other = try parseWriteArguments(.create, ["-m", "w", "--name", "GitHub", "--username", "bot", "--generate"])
        guard case .create(let login) = try index.change(for: .create, other) else { return XCTFail() }
        XCTAssertEqual(login.label, "GitHub (bot)")
        let note = try parseWriteArguments(.update, ["-m", "w", "--item", "note", "--generate"])
        XCTAssertThrowsError(try index.change(for: .update, note))
    }

    func testUpdateUsernameAndWebsitesWithoutPassword() throws {
        let gh = sampleItem(id: "gh", name: "GitHub", username: "mira-okafor") // hosts: github.com
        let index = VaultIndex(builtAt: Date(), items: [gh])
        let request = try parseWriteArguments(.update, ["-m", "w", "--item", "gh", "--username", "mira",
                                                        "--url", "gist.github.com", "--url", "https://github.com/login",
                                                        "--remove-url", "github.com"])
        guard case .update(let update) = try index.change(for: .update, request) else { return XCTFail() }
        XCTAssertNil(update.password)
        XCTAssertEqual(update.username, "mira")
        XCTAssertEqual(update.removeHosts, ["github.com"])
        XCTAssertEqual(update.addURIs, ["https://gist.github.com", "https://github.com/login"], "re-adding a removed host is allowed")
        XCTAssertEqual(update.hostsAfter, ["gist.github.com", "github.com"])
        XCTAssertEqual(VaultChange.update(update).touchIDReason, "change the username and websites of GitHub (mira-okafor) in your vault")

        // Adding a host it already has, or the same username, is a no-op and refused.
        let noop = try parseWriteArguments(.update, ["-m", "w", "--item", "gh", "--username", "mira-okafor", "--url", "github.com"])
        XCTAssertThrowsError(try index.change(for: .update, noop))
        let missing = try parseWriteArguments(.update, ["-m", "w", "--item", "gh", "--remove-url", "gitlab.com"])
        XCTAssertThrowsError(try index.change(for: .update, missing))
    }

    func testTouchIDReasons() throws {
        let gh = sampleItem(id: "gh", name: "GitHub", username: "mira-okafor")
        let options = try GeneratorOptions(arguments: [])
        XCTAssertEqual(VaultChange.update(LoginUpdate(item: gh, password: .generate(options), giveOld: false)).touchIDReason,
                       "change the password of GitHub (mira-okafor) in your vault")
        XCTAssertEqual(VaultChange.update(LoginUpdate(item: gh, password: .generate(options), giveOld: true)).touchIDReason,
                       "change the password of GitHub (mira-okafor) and give an agent the old password")
        XCTAssertEqual(VaultChange.create(NewLogin(name: "Northwind", username: nil, uris: [], password: .supplied("x"))).touchIDReason,
                       "save a new login, Northwind, to your vault")
    }
}

final class VaultWriteTests: XCTestCase {
    func testUpdateGeneratesSavesThroughStdinAndLocks() throws {
        let fake = try FakeBitwarden()
        let index = try fake.buildIndex()
        let password = fake.password
        let reasons = OSAllocatedUnfairLock<[String]>(initialState: [])
        let change = VaultChange.update(LoginUpdate(item: index.item(id: "gh")!, password: .generate(try GeneratorOptions(arguments: ["-ulns"])), giveOld: true))
        let result = try fake.releaser(openMaster: { reason in
            reasons.withLock { $0.append(reason) }
            return Data(password.utf8)
        }).apply(change)
        XCTAssertEqual(reasons.withLock { $0.count }, 1)
        XCTAssertEqual(result.itemID, "gh")
        XCTAssertEqual(result.values.map(\.name), ["password", "old_password"])
        XCTAssertTrue(result.values[0].value.hasPrefix("Gen-PASS-"))
        XCTAssertEqual(result.values[1].value, "gh-PASS-value")
        XCTAssertEqual(fake.calls, ["unlock", "sync", "get", "generate", "edit", "lock"])
        XCTAssertFalse(fake.argLines.contains(result.values[0].value), "new password in arguments")
        XCTAssertFalse(fake.argLines.contains("gh-PASS-value"), "old password in arguments")
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: fake.dir.appendingPathComponent("item-gh.json"))) as! [String: Any]
        XCTAssertEqual((saved["login"] as! [String: Any])["password"] as? String, result.values[0].value)
        XCTAssertEqual((saved["login"] as! [String: Any])["username"] as? String, "mira-okafor", "other fields kept")
        XCTAssertEqual((saved["fields"] as? [[String: Any]])?.count, 1)
    }

    func testUpdateUsernameAndWebsitesKeepsPassword() throws {
        let fake = try FakeBitwarden()
        let index = try fake.buildIndex()
        let update = LoginUpdate(item: index.item(id: "gh")!, username: "mira", addURIs: ["https://gist.github.com"], removeHosts: ["github.com"])
        let result = try fake.releaser().apply(.update(update))
        XCTAssertTrue(result.values.isEmpty, "no password, nothing to deliver")
        XCTAssertEqual(fake.calls, ["unlock", "sync", "get", "edit", "list", "list", "lock"])
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: fake.dir.appendingPathComponent("item-gh.json"))) as! [String: Any]
        let login = saved["login"] as! [String: Any]
        XCTAssertEqual(login["password"] as? String, "gh-PASS-value")
        XCTAssertEqual(login["username"] as? String, "mira")
        XCTAssertEqual((login["uris"] as? [[String: Any]])?.compactMap { $0["uri"] as? String }, ["https://gist.github.com"])
    }

    func testCreateSuppliedPasswordRefreshesIndex() throws {
        let fake = try FakeBitwarden()
        _ = try fake.buildIndex()
        let login = NewLogin(name: "Northwind", username: "mira@example.com", uris: ["https://northwind.example"], password: .supplied("Chosen-PASS-1"))
        let result = try fake.releaser().apply(.create(login))
        XCTAssertEqual(result.itemID, "new-1")
        XCTAssertEqual(result.values.map(\.value), ["Chosen-PASS-1"])
        XCTAssertEqual(fake.calls, ["unlock", "sync", "create", "list", "list", "lock"])
        XCTAssertFalse(fake.argLines.contains("Chosen-PASS-1"))
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: fake.dir.appendingPathComponent("item-new-1.json"))) as! [String: Any]
        XCTAssertEqual(saved["name"] as? String, "Northwind")
        XCTAssertEqual(((saved["login"] as! [String: Any])["uris"] as? [[String: Any]])?.first?["uri"] as? String, "https://northwind.example")
    }

    func testDeleteMovesToTrashOnlyAndRefreshesIndex() throws {
        let fake = try FakeBitwarden()
        let index = try fake.buildIndex()
        let change = try index.change(for: .delete, try parseWriteArguments(.delete, ["-m", "duplicate", "--item", "oa"]))
        XCTAssertEqual(change.touchIDReason, "move OpenAI (dev@example.com) to your vault's trash")
        let result = try fake.releaser().apply(change)
        XCTAssertTrue(result.values.isEmpty)
        XCTAssertEqual(result.itemID, "oa")
        XCTAssertEqual(fake.calls, ["unlock", "sync", "get", "delete", "list", "list", "lock"])
        XCTAssertTrue(fake.argLines.contains("delete item oa --nointeraction"))
        XCTAssertFalse(fake.argLines.contains("--permanent"), "never a permanent delete")
        XCTAssertNil(VaultIndex.load(fake.paths)?.item(id: "oa"))

        let entry = ReleaseLogEntry(time: Date(timeIntervalSince1970: 0), reason: "duplicate", requester: "claude", change: change, itemID: "oa")
        XCTAssertEqual(entry.action, "delete")
        XCTAssertTrue(ReleaseLog.format(entry, timeZone: TimeZone(identifier: "UTC")!).contains("moved to trash OpenAI (dev@example.com)"))
    }

    func testCancelledTouchIDWritesNothing() throws {
        let fake = try FakeBitwarden()
        let index = try fake.buildIndex()
        let change = VaultChange.update(LoginUpdate(item: index.item(id: "gh")!, password: .supplied("x-new"), giveOld: false))
        XCTAssertThrowsError(try fake.releaser(openMaster: { _ in throw GriphookError.touchIDCancelled }).apply(change))
        XCTAssertEqual(fake.calls, [])
    }

    func testSamePasswordIsRefusedBeforeWriting() throws {
        let fake = try FakeBitwarden()
        let index = try fake.buildIndex()
        let change = VaultChange.update(LoginUpdate(item: index.item(id: "gh")!, password: .supplied("gh-PASS-value"), giveOld: false))
        XCTAssertThrowsError(try fake.releaser().apply(change))
        XCTAssertFalse(fake.calls.contains("edit"))
        XCTAssertEqual(fake.calls.last, "lock")
    }

    func testChangeLogEntryHasNoValues() throws {
        let gh = sampleItem(id: "gh", name: "GitHub", username: "mira-okafor")
        let entry = ReleaseLogEntry(time: Date(timeIntervalSince1970: 0), reason: "Rotate", requester: "claude",
                                    change: .update(LoginUpdate(item: gh, password: .supplied("SECRET-x"), giveOld: true)), itemID: "gh")
        let line = String(decoding: try ReleaseLog.encoder().encode(entry), as: UTF8.self)
        XCTAssertFalse(line.contains("SECRET-x"))
        XCTAssertEqual(entry.action, "update")
        XCTAssertTrue(ReleaseLog.format(entry, timeZone: TimeZone(identifier: "UTC")!).contains("changed GitHub (mira-okafor) password  by claude"))
    }
}
