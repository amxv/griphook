import Foundation
import XCTest
@testable import GriphookCore

/// Runs the built `griphook` binary. None of these paths may open a window.
final class CLITests: XCTestCase {
    var home: URL!

    override func setUp() {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("griphook-cli-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: home)
    }

    var binary: String {
        Bundle(for: CLITests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("griphook").path
    }

    func run(_ args: [String]) throws -> ProcessResult {
        try runProcess(binary, args, environment: [
            "PATH": "/usr/bin:/bin",
            "HOME": home.path,
            "GRIPHOOK_HOME": home.appendingPathComponent("state").path,
            "GRIPHOOK_TEMP_ROOT": home.appendingPathComponent("tmp").path,
        ])
    }

    func testUsageErrorsExit2WithoutWindow() throws {
        for args in [["ask", "--item", "x", "A"], ["ask", "-m", "", "--item", "x", "A"], ["ask", "-m", "why", "--item", "x", "A", "A"], ["ask", "-m", "why", "A"], ["bogus"]] {
            let result = try run(args)
            XCTAssertEqual(result.status, 2, "\(args): \(result.stderrText)")
            XCTAssertEqual(result.stdout.count, 0)
        }
    }

    func testHelpIsTheAgentContract() throws {
        let help = try run(["--help"]).stdoutText
        XCTAssertTrue(help.contains("griphook ask -m REASON --item ITEM"))
        XCTAssertTrue(help.contains("For the human (agents: do not run these)"))
        let ask = try run(["ask", "--help"]).stdoutText
        XCTAssertTrue(ask.contains("Exit codes"))
        XCTAssertTrue(ask.contains("TOTP"))
    }

    func testSearchAndUsernameAskWithoutTouchID() throws {
        let paths = Paths(stateDir: home.appendingPathComponent("state"), tempRoot: home.appendingPathComponent("tmp"))
        // A runnable stand-in for bw so the setup check passes; it must never run.
        let bw = home.appendingPathComponent("bw")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try "#!/bin/sh\ntouch \"\(home.path)/bw-ran\"\nexit 1\n".write(to: bw, atomically: true, encoding: .utf8)
        chmod(bw.path, 0o755)
        try Config(bwPath: bw.path, userID: "user-1", email: "t@example.com").save(paths)
        try writePrivateFile(Data("blob".utf8), to: paths.keyBlob)
        try writePrivateFile(Data("sealed".utf8), to: paths.sealedMaster)
        try VaultIndex(builtAt: Date(), items: [sampleItem(id: "gh-1", name: "GitHub", username: "mira-okafor"),
                                                 sampleItem(id: "gh-2", name: "GitHub", username: "bot")]).save(paths)

        let search = try run(["search", "github"])
        XCTAssertEqual(search.status, 0, search.stderrText)
        let items = try JSONSerialization.jsonObject(with: search.stdout) as! [[String: Any]]
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0]["fields"] as? [String], ["password", "username", "website"])

        let ambiguous = try run(["ask", "-m", "why", "--item", "GitHub", "GH_USER"])
        XCTAssertEqual(ambiguous.status, 2)
        XCTAssertTrue(ambiguous.stderrText.contains("gh-2"))

        let ask = try run(["ask", "-m", "Need the username.", "--item", "gh-2", "GH_USER", "GH_HOST=website"])
        XCTAssertEqual(ask.status, 0, ask.stderrText)
        let dir = ask.stdoutText.trimmingCharacters(in: .newlines)
        XCTAssertEqual(ask.stdoutText, dir + "\n", "stdout is only the path")
        XCTAssertEqual(try String(contentsOfFile: dir + "/GH_USER", encoding: .utf8), "bot")
        XCTAssertEqual(try String(contentsOfFile: dir + "/GH_HOST", encoding: .utf8), "github.com")
        XCTAssertTrue(ask.stderrText.contains("Received GH_USER (3 chars)."))
        XCTAssertFalse(ask.stderrText.contains("bot"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("bw-ran").path))

        let timeout = try run(["timeout", "30s"])
        XCTAssertEqual(timeout.stdoutText, "Auto-delete timeout: 30s\n")
        XCTAssertEqual(try run(["timeout"]).stdoutText, "Auto-delete timeout: 30s\n")
        XCTAssertEqual(try run(["timeout", "5"]).status, 2)
    }

    func testNotSetUpSearchExits1() throws {
        let result = try run(["search", "x"])
        XCTAssertEqual(result.status, 1)
        XCTAssertEqual(result.stderrText, "Griphook is not set up; ask the human to run griphook setup.\n")
    }
}
