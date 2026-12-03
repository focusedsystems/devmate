@testable import DevMateCore
import Foundation
import XCTest

final class ProcessRunnerTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testAProgramThatFinishesIsUnaffected() {
        let result = ProcessRunner.run("/bin/echo", ["hello"], timeout: 5)
        XCTAssertEqual(result?.status, 0)
        XCTAssertEqual(result?.output, "hello\n")
    }

    func testAProgramThatIgnoresTheStopIsKilledAfterTheGrace() {
        let started = Date()
        let result = ProcessRunner.run("/bin/sh", ["-c", "trap '' TERM; while :; do sleep 1; done"],
                                       timeout: 0.3, killGrace: 0.3)
        XCTAssertNil(result)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testOnlyTheStartedProcessIsKilledNotItsChildren() throws {
        let pidFile = folder.appendingPathComponent("child.pid").path
        let script = "sleep 30 >/dev/null 2>&1 & echo $! > '\(pidFile)'; trap '' TERM; while :; do sleep 1; done"
        let result = ProcessRunner.run("/bin/sh", ["-c", script], timeout: 0.5, killGrace: 0.3)
        XCTAssertNil(result)
        let text = try String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let child = try XCTUnwrap(pid_t(text))
        defer { kill(child, SIGKILL) }
        XCTAssertEqual(kill(child, 0), 0, "the child should still be running")
    }

    func testAProcessThatAlreadyExitedIsNotSignalled() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        XCTAssertFalse(ProcessRunner.killIfStillRunning(process))
    }

    func testARunningProcessIsKilled() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        XCTAssertTrue(ProcessRunner.killIfStillRunning(process))
        process.waitUntilExit()
        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
    }
}
