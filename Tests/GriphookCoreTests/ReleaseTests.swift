import Foundation
import os
import XCTest
@testable import GriphookCore

/// A fake `bw` that records every call (arguments, whether BW_SESSION was set,
/// whether a password arrived on fd 3) and serves fixture items.
final class FakeBitwarden {
    let dir: URL
    let paths: Paths
    let password = "master-PASSWORD-123"
    let session = "fake-SESSION-key=="

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("griphook-fakebw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        paths = Paths(stateDir: dir.appendingPathComponent("state"), tempRoot: dir.appendingPathComponent("tmp"))
        let script = """
        #!/bin/bash
        log="\(dir.path)/log"
        args="$*"
        printf 'CALL %s | session=%s\\n' "$args" "${BW_SESSION:+set}" >> "$log"
        printf '%s\\n' "$args" >> "\(dir.path)/args"
        env >> "\(dir.path)/env"
        case "$1" in
          --version) echo 2026.11.1 ;;
          status) echo '{"status":"locked","userId":"user-1","userEmail":"t@example.com","serverUrl":null}' ;;
          unlock)
            pw="$(cat /dev/fd/3)"
            printf 'FD3 %s\\n' "${#pw}" >> "$log"
            if [ -f "\(dir.path)/unlock-sleep" ]; then sleep "$(cat "\(dir.path)/unlock-sleep")"; fi
            if [ "$pw" = "\(password)" ]; then printf '%s' "\(session)"; else echo "Invalid master password." >&2; exit 1; fi ;;
          lock) echo "Your vault is locked." ;;
          sync)
            [ -f "\(dir.path)/sync-fails" ] && { echo "Network down." >&2; exit 1; }
            [ "$BW_SESSION" = "\(session)" ] || { echo "Vault is locked." >&2; exit 1; }
            echo "Syncing complete." ;;
          list)
            [ "$BW_SESSION" = "\(session)" ] || { echo "Vault is locked." >&2; exit 1; }
            if [ "$2" = items ]; then cat "\(dir.path)/items.json"; else echo '[{"id":"f1","name":"Work"}]'; fi ;;
          get)
            [ "$BW_SESSION" = "\(session)" ] || { echo "Vault is locked." >&2; exit 1; }
            f="\(dir.path)/item-$3.json"
            [ -f "$f" ] && cat "$f" || { echo "Not found." >&2; exit 1; } ;;
          generate) printf '%s' "Gen-PASS-$(echo "$*" | tr -cd 'a-z0-9' | head -c 12)" ;;
          create)
            [ "$BW_SESSION" = "\(session)" ] || { echo "Vault is locked." >&2; exit 1; }
            base64 -D | /usr/bin/python3 -c 'import json,sys; d=json.load(sys.stdin); d["id"]="new-1"; json.dump(d, open(sys.argv[1]+"/item-new-1.json","w")); print(json.dumps(d))' "\(dir.path)" ;;
          edit)
            [ "$BW_SESSION" = "\(session)" ] || { echo "Vault is locked." >&2; exit 1; }
            base64 -D > "\(dir.path)/item-$3.json"; cat "\(dir.path)/item-$3.json" ;;
          delete)
            [ "$BW_SESSION" = "\(session)" ] || { echo "Vault is locked." >&2; exit 1; }
            rm -f "\(dir.path)/item-$3.json"
            /usr/bin/python3 -c 'import json,sys; p=sys.argv[1]+"/items.json"; d=[i for i in json.load(open(p)) if i["id"]!=sys.argv[2]]; json.dump(d, open(p,"w"))' "\(dir.path)" "$3" ;;
          *) echo "unexpected $1" >&2; exit 9 ;;
        esac
        """
        let bw = dir.appendingPathComponent("bw")
        try script.write(to: bw, atomically: true, encoding: .utf8)
        chmod(bw.path, 0o755)
        try addItem(["id": "gh", "name": "GitHub", "type": 1, "folderId": "f1",
                     "login": ["username": "mira-okafor", "password": "gh-PASS-value", "totp": "JBSWY3DPEHPK3PXP", "uris": [["uri": "https://github.com"]]],
                     "fields": [["name": "API Key", "value": "gh-API-value", "type": 1]]])
        try addItem(["id": "oa", "name": "OpenAI", "type": 1,
                     "login": ["username": "dev@example.com", "password": "oa-PASS-value", "uris": []]])
    }

    var items: [[String: Any]] = []

    func addItem(_ item: [String: Any]) throws {
        items.append(item)
        try JSONSerialization.data(withJSONObject: item).write(to: dir.appendingPathComponent("item-\(item["id"]!).json"))
        try JSONSerialization.data(withJSONObject: items).write(to: dir.appendingPathComponent("items.json"))
    }

    func removeItemFile(_ id: String) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("item-\(id).json"))
        items.removeAll { ($0["id"] as? String) == id }
        try? JSONSerialization.data(withJSONObject: items).write(to: dir.appendingPathComponent("items.json"))
    }

    var bitwarden: Bitwarden {
        Bitwarden(path: dir.appendingPathComponent("bw").path, appDataDir: paths.bwAppData, baseEnvironment: ["PATH": "/usr/bin:/bin", "BW_SESSION": "leaked"])
    }

    var log: [String] { ((try? String(contentsOf: dir.appendingPathComponent("log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    var argLines: String { (try? String(contentsOf: dir.appendingPathComponent("args"), encoding: .utf8)) ?? "" }
    var calls: [String] { log.filter { $0.hasPrefix("CALL ") }.map { String($0.dropFirst(5).split(separator: " ").first ?? "") } }

    private let forgets = OSAllocatedUnfairLock(initialState: 0)
    var forgotten: Int { forgets.withLock { $0 } }

    func releaser(openMaster: (@Sendable (String) throws -> Data)? = nil) -> Releaser {
        let password = self.password, forgets = self.forgets
        return Releaser(paths: paths, bitwarden: bitwarden, userID: "user-1",
                        openMaster: openMaster ?? { _ in Data(password.utf8) },
                        forgetMaster: { forgets.withLock { $0 += 1 } })
    }

    func buildIndex() throws -> VaultIndex {
        let index = VaultIndex.build(items: items, folders: ["f1": "Work"])
        try index.save(paths)
        return index
    }

    deinit { try? FileManager.default.removeItem(at: dir) }
}

final class ReleaseTests: XCTestCase {
    func testSecretReleaseUsesPipeAndEnvironmentOnlyThenLocks() throws {
        let fake = try FakeBitwarden()
        let index = try fake.buildIndex()
        let gh = index.item(id: "gh")!
        let password = fake.password
        let reasons = OSAllocatedUnfairLock<[String]>(initialState: [])
        let values = try fake.releaser(openMaster: { reason in
            reasons.withLock { $0.append(reason) }
            return Data(password.utf8)
        }).release([
            Mapping(name: "GH_USER", item: gh, field: .username),
            Mapping(name: "GH_PASS", item: gh, field: .password),
            Mapping(name: "GH_KEY", item: gh, field: .custom("API Key")),
            Mapping(name: "GH_TOTP", item: gh, field: .totp),
        ])
        XCTAssertEqual(values.map(\.name), ["GH_USER", "GH_PASS", "GH_KEY", "GH_TOTP"])
        XCTAssertEqual(values[0].value, "mira-okafor")
        XCTAssertEqual(values[1].value, "gh-PASS-value")
        XCTAssertEqual(values[2].value, "gh-API-value")
        XCTAssertEqual(values[3].value.count, 6)
        XCTAssertEqual(reasons.withLock { $0.count }, 1, "exactly one Touch ID for the whole request")

        XCTAssertEqual(fake.calls, ["unlock", "sync", "get", "lock"])
        XCTAssertTrue(fake.log.contains("FD3 \(fake.password.count)"))
        XCTAssertFalse(fake.argLines.contains(fake.password), "master password in arguments")
        XCTAssertFalse(fake.argLines.contains(fake.session), "session key in arguments")
        XCTAssertFalse(fake.argLines.contains("leaked"))
        XCTAssertTrue(fake.argLines.split(separator: "\n").allSatisfy { $0.hasSuffix("--nointeraction") })
        // The inherited BW_SESSION never reaches bw; only Griphook's own session does.
        XCTAssertFalse(fake.log.contains { $0.hasPrefix("CALL unlock") && $0.hasSuffix("session=set") })
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.paths.unlockedMarker.path))
    }

    func testUsernameOnlyNeverRunsBitwarden() throws {
        let fake = try FakeBitwarden()
        let index = try fake.buildIndex()
        let values = try fake.releaser(openMaster: { _ in XCTFail("no Touch ID for usernames"); return Data() })
            .release([Mapping(name: "U", item: index.item(id: "oa")!, field: .username),
                      Mapping(name: "H", item: index.item(id: "gh")!, field: .website)])
        XCTAssertEqual(values.map(\.value), ["dev@example.com", "github.com"])
        XCTAssertEqual(fake.calls, [])
    }

    func testTouchIDCancelRunsNoBitwarden() throws {
        let fake = try FakeBitwarden()
        let index = try fake.buildIndex()
        XCTAssertThrowsError(try fake.releaser(openMaster: { _ in throw GriphookError.touchIDCancelled })
            .release([Mapping(name: "P", item: index.item(id: "gh")!, field: .password)])) { error in
            XCTAssertEqual(error as? GriphookError, .touchIDCancelled)
        }
        XCTAssertEqual(fake.calls, [])
    }

    func testLocksAfterFetchErrorAndMissingItem() throws {
        let fake = try FakeBitwarden()
        let index = try fake.buildIndex()
        FileManager.default.createFile(atPath: fake.dir.appendingPathComponent("sync-fails").path, contents: Data())
        XCTAssertThrowsError(try fake.releaser().release([Mapping(name: "P", item: index.item(id: "gh")!, field: .password)]))
        XCTAssertEqual(fake.calls.last, "lock")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fake.paths.unlockedMarker.path))

        try FileManager.default.removeItem(at: fake.dir.appendingPathComponent("sync-fails"))
        fake.removeItemFile("oa")
        XCTAssertThrowsError(try fake.releaser().release([Mapping(name: "P", item: index.item(id: "oa")!, field: .password)])) { error in
            guard case .itemMissing = error as? GriphookError else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(fake.calls.last, "lock")
        XCTAssertNil(VaultIndex.load(fake.paths)?.item(id: "oa"), "index refreshed after a missing item")
    }

    func testWrongMasterPasswordDeletesSealAndLocks() throws {
        let fake = try FakeBitwarden()
        let index = try fake.buildIndex()
        XCTAssertThrowsError(try fake.releaser(openMaster: { _ in Data("old-password".utf8) })
            .release([Mapping(name: "P", item: index.item(id: "gh")!, field: .password)])) { error in
            guard case .setupInvalid = error as? GriphookError else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(fake.forgotten, 1, "the rejected sealed password is dropped")
        XCTAssertEqual(fake.calls.last, "lock")
    }

    func testLeftoverMarkerTriggersLockFirst() throws {
        let fake = try FakeBitwarden()
        let index = try fake.buildIndex()
        try writePrivateFile(Data("999\n".utf8), to: fake.paths.unlockedMarker)
        _ = try fake.releaser().release([Mapping(name: "P", item: index.item(id: "gh")!, field: .password)])
        XCTAssertEqual(fake.calls.first, "lock")
        XCTAssertEqual(fake.calls.filter { $0 == "lock" }.count, 2)
    }

    func testConcurrentReleasesSerializeAndBothSucceed() throws {
        let fake = try FakeBitwarden()
        let index = try fake.buildIndex()
        try "0.4".write(to: fake.dir.appendingPathComponent("unlock-sleep"), atomically: true, encoding: .utf8)
        let mapping = Mapping(name: "P", item: index.item(id: "gh")!, field: .password)
        let results = OSAllocatedUnfairLock<[String?]>(initialState: [])
        let releaser = fake.releaser()
        DispatchQueue.concurrentPerform(iterations: 2) { _ in
            let value = try? releaser.release([mapping]).first?.value
            results.withLock { $0.append(value) }
        }
        XCTAssertEqual(results.withLock { $0 }, ["gh-PASS-value", "gh-PASS-value"])
        // Each unlock is followed by its own lock before the next unlock.
        let sequence = fake.calls.filter { $0 == "unlock" || $0 == "lock" }
        XCTAssertEqual(sequence, ["unlock", "lock", "unlock", "lock"])
    }

    /// A signal can release the lock while the main thread does. Closing its descriptor twice would
    /// close whatever file another thread opened in between.
    func testReleasingTheLockTwiceAtOnceClosesOnlyItsOwnDescriptor() throws {
        let fake = try FakeBitwarden()
        let bitwarden = fake.bitwarden, paths = fake.paths
        let closedForOthers = OSAllocatedUnfairLock(initialState: 0)
        for _ in 0..<3000 {
            let lock = VaultLock(paths: paths, bitwarden: bitwarden)
            try lock.acquire()
            let waiting = OSAllocatedUnfairLock(initialState: 2)
            DispatchQueue.concurrentPerform(iterations: 2) { _ in
                waiting.withLock { $0 -= 1 }
                while waiting.withLock({ $0 }) > 0 {}   // start together
                lock.relock()
                let other = open("/dev/null", O_RDONLY)
                usleep(1)
                if close(other) != 0 { closedForOthers.withLock { $0 += 1 } }
            }
        }
        XCTAssertEqual(closedForOthers.withLock { $0 }, 0)
    }
}
