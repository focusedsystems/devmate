import XCTest
@testable import DevMateCore

final class DevChartFilterTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func pull(_ number: Int, repo: String = "app", author: String? = "sam", created: TimeInterval? = nil,
                      draft: Bool = false, conflicts: Bool = false) -> DevPullRequest {
        DevPullRequest(repoID: "example/\(repo)", repo: repo, number: number, title: "Change", author: author,
                       headBranch: "work", baseBranch: "main", isDraft: draft, checks: DevChecks(), review: .none,
                       updatedAt: nil, url: "https://example.invalid/pull/\(number)",
                       createdAt: created.map { now.addingTimeInterval(-$0) }, hasConflicts: conflicts)
    }

    private func run(_ id: Int, state: DevPipelineRun.State, pipeline: String = "CI", started: Date? = nil) -> DevPipelineRun {
        DevPipelineRun(repoID: "example/app", repo: "app", runID: id, title: "Run \(id)", pipeline: pipeline, branch: nil,
                       event: nil, state: state, isFinished: state != .running, detail: "",
                       startedAt: started, updatedAt: nil, url: "u")
    }

    func testPullBucketsMatchWhatTheGraphsCount() {
        let pulls = [pull(1, created: 3_600), pull(2, created: 3 * 86_400, draft: true),
                     pull(3, repo: "docs", author: "alex", created: 40 * 86_400, conflicts: true)]
        let ages = DevelopmentStats.pullRequestAges(pulls, now: now)
        for count in ages {
            let filter = DevChartFilter(.age, value: count.label)
            XCTAssertEqual(pulls.filter { filter.matches($0, now: now) }.count, count.value, count.label)
        }
        for (status, count) in DevelopmentStats.reviewStatuses(pulls) {
            let filter = DevChartFilter(.reviewStatus, value: status.rawValue)
            XCTAssertEqual(pulls.filter { filter.matches($0) }.count, count)
        }
        XCTAssertEqual(pulls.filter { DevChartFilter(.repository, value: "docs").matches($0) }.map(\.number), [3])
        XCTAssertEqual(pulls.filter { DevChartFilter(.author, value: "sam").matches($0) }.map(\.number), [1, 2])
    }

    func testOpenedWeekMatchesTheWeeksBar() throws {
        let pulls = [pull(1, created: 3_600), pull(2, created: 20 * 86_400)]
        let weeks = DevelopmentStats.perWeek(pulls.compactMap(\.createdAt), weeks: 12, now: now, calendar: calendar)
        let thisWeek = try XCTUnwrap(weeks.last)
        let filter = DevChartFilter.dated(.openedWeek, start: thisWeek.day)
        XCTAssertEqual(pulls.filter { filter.matches($0, calendar: calendar) }.map(\.number), [1])
    }

    func testCommitDayAndWeekday() throws {
        let day = calendar.startOfDay(for: now)
        let commits = [
            DevCommit(repoID: "r", repo: "app", sha: "a", message: "m", author: "sam", date: day.addingTimeInterval(60), url: "u"),
            DevCommit(repoID: "r", repo: "app", sha: "b", message: "m", author: "sam", date: day.addingTimeInterval(-60), url: "u"),
        ]
        XCTAssertEqual(commits.filter { DevChartFilter.dated(.commitDay, start: day).matches($0, calendar: calendar) }.map(\.sha), ["a"])
        let weekday = calendar.shortWeekdaySymbols[calendar.component(.weekday, from: day) - 1]
        XCTAssertEqual(commits.filter { DevChartFilter(.weekday, value: weekday).matches($0, calendar: calendar) }.map(\.sha), ["a"])
    }

    func testRunsByOutcomeAndFailingPipeline() {
        let runs = [run(1, state: .succeeded), run(2, state: .failed), run(3, state: .failed, pipeline: "Deploy")]
        XCTAssertEqual(runs.filter { DevChartFilter(.outcome, value: "Failed").matches($0) }.map(\.runID), [2, 3])
        XCTAssertEqual(runs.filter { DevChartFilter(.failingPipeline, value: "CI").matches($0) }.map(\.runID), [2])
        XCTAssertEqual(runs.filter { DevChartFilter(.pipeline, value: "CI").matches($0) }.map(\.runID), [1, 2])
    }

    func testSkillSourceUsesTheGraphsName() {
        let mine = SkillCatalog.Skill(name: "a", description: "", source: SkillCatalog.userSource, location: "~",
                                      file: URL(fileURLWithPath: "/tmp/a/SKILL.md"))
        let repo = SkillCatalog.Skill(name: "b", description: "", source: "app", location: ".claude/skills",
                                      file: URL(fileURLWithPath: "/tmp/b/SKILL.md"), kind: .hook)
        XCTAssertTrue(DevChartFilter(.skillSource, value: "This Mac").matches(mine))
        XCTAssertFalse(DevChartFilter(.skillSource, value: "This Mac").matches(repo))
        XCTAssertTrue(DevChartFilter(.skillKind, value: "Hooks").matches(repo))
        XCTAssertFalse(DevChartFilter(.skillKind, value: "Hooks").matches(mine))
    }

    func testAPointOnAGraphFindsItsBucket() {
        let day = calendar.startOfDay(for: now)
        let starts = [day.addingTimeInterval(-86_400), day]
        XCTAssertEqual(DevChartHit.bucket(at: day.addingTimeInterval(5 * 3_600), starts: starts, calendar: calendar), day)
        XCTAssertNil(DevChartHit.bucket(at: day.addingTimeInterval(-3 * 86_400), starts: starts, calendar: calendar))
        let counts: [(label: String, value: Int)] = [("Draft", 2), ("Approved", 3)]
        XCTAssertEqual(DevChartHit.slice(at: 1, counts: counts), "Draft")
        XCTAssertEqual(DevChartHit.slice(at: 2.5, counts: counts), "Approved")
        XCTAssertNil(DevChartHit.slice(at: 9, counts: counts))
        let center = CGPoint(x: 50, y: 50)
        XCTAssertEqual(DevChartHit.angleValue(at: CGPoint(x: 90, y: 50), center: center, total: 8) ?? -1, 2, accuracy: 0.001,
                       "three o'clock is a quarter of the way round")
        XCTAssertEqual(DevChartHit.angleValue(at: CGPoint(x: 10, y: 50), center: center, total: 8) ?? -1, 6, accuracy: 0.001)
        XCTAssertNil(DevChartHit.angleValue(at: center, center: center, total: 8))
    }

    func testExtraFoldersRoundTripAsJSON() throws {
        let folders = [SkillCatalog.ExtraFolder(source: "Shared", folder: URL(fileURLWithPath: "/tmp/shared", isDirectory: true))]
        let decoded = try JSONDecoder().decode([SkillCatalog.ExtraFolder].self, from: JSONEncoder().encode(folders))
        XCTAssertEqual(decoded, folders)
        XCTAssertEqual(decoded.first?.id, "/tmp/shared")
    }
}
