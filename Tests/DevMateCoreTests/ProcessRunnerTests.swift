@testable import DevMateCore
import Foundation
import XCTest

final class ProcessRunnerTests: XCTestCase {
    private var folder: URL!
    /// Every process or child these tests start on purpose. Each is killed in
    /// `tearDown`, whether the test passed or not, so none can outlive the run.
    private var startedProcesses: [Process] = []
    private var startedChildren: [pid_t] = []

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("devmate-run-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for process in startedProcesses where process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        for process in startedProcesses {
            Self.waitForExit(process, limit: 5)
        }
        for child in startedChildren {
            kill(child, SIGKILL)
        }
        startedProcesses = []
        startedChildren = []
        try? FileManager.default.removeItem(at: folder)
    }

    /// Waits for `process` to end, at most `limit` seconds.
    private static func waitForExit(_ process: Process, limit: TimeInterval) {
        let end = Date().addingTimeInterval(limit)
        while process.isRunning && Date() < end { Thread.sleep(forTimeInterval: 0.02) }
    }

    /// A process of the test's own, with no pipes and no shared output, so it
    /// cannot hold anything of the test run open.
    private func start(_ path: String, _ arguments: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        startedProcesses.append(process)
        return process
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
        // The stop signal is ignored before the child starts, so the child
        // inherits that and only a kill aimed at it could end it.
        let script = "trap '' TERM; sleep 30 >/dev/null 2>&1 </dev/null & echo $! > '\(pidFile)'; while :; do sleep 1; done"
        let result = ProcessRunner.run("/bin/sh", ["-c", script], timeout: 0.5, killGrace: 0.3)
        XCTAssertNil(result)
        let text = try String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let child = try XCTUnwrap(pid_t(text))
        startedChildren.append(child)
        XCTAssertEqual(kill(child, 0), 0, "the child should still be running")
    }

    func testAProcessThatAlreadyExitedIsNotSignalled() throws {
        let process = try start("/usr/bin/true", [])
        Self.waitForExit(process, limit: 5)
        XCTAssertFalse(process.isRunning)
        XCTAssertFalse(ProcessRunner.killIfStillRunning(process))
    }

    func testARunningProcessIsKilled() throws {
        let process = try start("/bin/sleep", ["30"])
        XCTAssertTrue(ProcessRunner.killIfStillRunning(process))
        Self.waitForExit(process, limit: 5)
        XCTAssertFalse(process.isRunning)
        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
    }
}
