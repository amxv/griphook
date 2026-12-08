import Foundation
import XCTest
@testable import GriphookCore

final class SecretStoreTests: XCTestCase {
    /// A fake helper keeping the item in a file and honouring the real exit codes.
    func makeFakeHelper(in dir: URL, exitCode: Int32? = nil) throws -> String {
        let helper = dir.appendingPathComponent("griphook-keychain")
        let store = dir.appendingPathComponent("item")
        let forced = exitCode.map { "echo forced >&2; exit \($0)" } ?? ""
        let script = """
        #!/bin/bash
        \(forced)
        echo "$1 $2" >> "\(dir.path)/calls"
        case "$1" in
          load) [ -f "\(store.path)" ] || exit 4; cat "\(store.path)" ;;
          save) cat /dev/fd/3 > "\(store.path)" ;;
          delete) rm -f "\(store.path)" ;;
          *) exit 2 ;;
        esac
        """
        try script.write(to: helper, atomically: true, encoding: .utf8)
        chmod(helper.path, 0o755)
        return helper.path
    }

    func testSaveLoadReplaceDeleteThroughHelper() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("griphook-kc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = Paths(stateDir: dir.appendingPathComponent("state"), tempRoot: dir)
        let store = SecretStore(paths: paths, helperPath: try makeFakeHelper(in: dir))
        XCTAssertNil(try store.load())
        let first = SecretStore.Contents(keyBlob: Data(repeating: 7, count: 569), sealedMaster: Data("sealed-1".utf8))
        try store.save(first)
        XCTAssertEqual(try store.load(), first)
        try store.delete()
        XCTAssertNil(try store.load())
        let calls = try String(contentsOf: dir.appendingPathComponent("calls"), encoding: .utf8)
        XCTAssertTrue(calls.contains("save \(paths.stateDir.path)"), "the account is the state directory")
    }

    func testHelperRefusalsBecomeClearErrors() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("griphook-kc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = Paths(stateDir: dir, tempRoot: dir)
        for (code, expectSetupInvalid) in [(Int32(3), true), (5, true), (6, false), (7, false)] {
            let store = SecretStore(paths: paths, helperPath: try makeFakeHelper(in: dir, exitCode: code))
            XCTAssertThrowsError(try store.load()) { error in
                if case .setupInvalid = error as? GriphookError { XCTAssertTrue(expectSetupInvalid, "\(code)") }
                else { XCTAssertFalse(expectSetupInvalid, "\(code): \(error)") }
            }
        }
        XCTAssertThrowsError(try SecretStore(paths: paths, helperPath: dir.appendingPathComponent("missing").path).load())
    }

    func testEncodingRejectsGarbage() {
        XCTAssertNil(SecretStore.decode(Data([2, 0, 1, 9, 9])))
        XCTAssertNil(SecretStore.decode(Data([1, 0, 9, 1])))
        let contents = SecretStore.Contents(keyBlob: Data([9, 8]), sealedMaster: Data([7]))
        XCTAssertEqual(SecretStore.decode(SecretStore.encode(contents)), contents)
    }
}

final class ReleaseLogTests: XCTestCase {
    func testAppendsWithoutValuesAndReadsRecent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("griphook-log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = Paths(stateDir: dir, tempRoot: dir.appendingPathComponent("tmp"))
        let gh = sampleItem(id: "gh", name: "GitHub", username: "mira-okafor")
        let mappings = [Mapping(name: "GH_PASS", item: gh, field: .password), Mapping(name: "GH_TOTP", item: gh, field: .totp)]
        for i in 0..<3 {
            try ReleaseLog.append(ReleaseLogEntry(time: Date(timeIntervalSince1970: TimeInterval(1_800_000_000 + i)),
                                                  reason: "Rotate key \(i).", requester: "claude", mappings: mappings), paths: paths)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: paths.releaseLog.path)
        XCTAssertEqual((attributes[.posixPermissions] as! NSNumber).intValue, 0o600)
        let recent = ReleaseLog.recent(2, paths: paths)
        XCTAssertEqual(recent.map(\.reason), ["Rotate key 1.", "Rotate key 2."])
        XCTAssertEqual(recent[0].items, [ReleaseLogEntry.Item(id: "gh", name: "GitHub", username: "mira-okafor",
                                                              fields: ["password", "totp"], names: ["GH_PASS", "GH_TOTP"])])
        XCTAssertTrue(recent[0].touchID)
        let line = ReleaseLog.format(recent[1], timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertEqual(line, "2027-01-15 08:00  GitHub (mira-okafor) password, totp  by claude: Rotate key 2.")
    }
}
