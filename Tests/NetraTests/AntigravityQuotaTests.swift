import Foundation
import XCTest
@testable import Netra

/// Contract tests for `agy usage --json` (agy 1.5.22). The fixture is a real
/// capture with no account data.
final class AntigravityQuotaTests: XCTestCase {
    private let now = ISODate.parse("2026-12-03T05:00:00Z")!

    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"),
            "missing fixture \(name)"
        )
        return try Data(contentsOf: url)
    }

    private func envelope(groups: String, status: String = "SUCCESS") -> Data {
        Data(#"{"status":"\#(status)","response":"","command":{"name":"usage","data":{"groups":\#(groups)}}}"#.utf8)
    }

    private struct RunnerFailure: Error {}

    // MARK: - Mapping

    /// agy runs on a timer, so a child that ignores SIGTERM must still be
    /// gone once its timeout passes, not pile up across refreshes.
    func testTimedOutChildThatIgnoresTermIsKilled() throws {
        let started = Date.now
        let result = try ProcessRunner.run(
            "/usr/bin/perl", ["-e", "$| = 1; $SIG{TERM} = 'IGNORE'; print \"$$\\n\"; sleep 60"], timeout: 0.5
        )
        XCTAssertTrue(result.timedOut)
        XCTAssertLessThan(Date.now.timeIntervalSince(started), 10)
        let pid = try XCTUnwrap(Int32(String(decoding: result.stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(pid, 0), -1, "the child is gone")
    }

    func testRealCaptureMapsWindowsWithDurationsAndShortWindowFirst() throws {
        let quota = try AntigravityQuotaFetcher.quota(fromUsageOutput: try fixture("agy-usage.json"), now: now)
        XCTAssertNil(quota.planType)
        XCTAssertNil(quota.accountKey)
        XCTAssertEqual(quota.fetchedAt, now)
        // The capture lists weekly first; the 5-hour window comes out first.
        XCTAssertEqual(quota.windows.map(\.label), ["5h", "weekly"])
        XCTAssertEqual(quota.windows.map(\.durationSeconds), [18000, 604800])
        XCTAssertEqual(quota.windows[0].usedPercent, 0, accuracy: 0.0001)
        XCTAssertEqual(quota.windows[1].usedPercent, 8.402544, accuracy: 0.0001)
        XCTAssertEqual(quota.windows[0].resetsAt, ISODate.parse("2026-12-03T10:15:49Z"))
        XCTAssertEqual(quota.windows[1].resetsAt, ISODate.parse("2026-12-08T18:32:49Z"))
    }

    func testOtherGroupShownOnceTouchedAndGeminiStaysFirst() throws {
        let groups = #"""
        [{"name":"Claude and GPT models","buckets":[
           {"window":"weekly","reset_time":"2026-12-09T16:48:37Z","remaining_fraction":0.5},
           {"window":"5h","reset_time":"2026-12-02T21:48:37Z","remaining_fraction":0.75}]},
         {"name":"Gemini Models","buckets":[
           {"window":"weekly","reset_time":"2026-12-08T18:32:49Z","remaining_fraction":0.9},
           {"window":"5h","reset_time":"2026-12-02T17:31:53Z","remaining_fraction":1}]}]
        """#
        let quota = try AntigravityQuotaFetcher.quota(fromUsageOutput: envelope(groups: groups), now: now)
        XCTAssertEqual(quota.windows.map(\.label), ["Gemini 5h", "Gemini Wk", "Claude 5h", "Claude Wk"])
    }

    func testUntouchedGroupIsDroppedWhileAnotherIsUsed() throws {
        let groups = #"""
        [{"name":"Claude and GPT models","buckets":[{"window":"5h","reset_time":"2026-12-02T21:48:37Z","remaining_fraction":1}]},
         {"name":"Gemini Models","buckets":[{"window":"5h","reset_time":"2026-12-02T17:31:53Z","remaining_fraction":0.4}]}]
        """#
        let quota = try AntigravityQuotaFetcher.quota(fromUsageOutput: envelope(groups: groups), now: now)
        XCTAssertEqual(quota.windows.map(\.label), ["5h"])
        XCTAssertEqual(quota.windows[0].usedPercent, 60, accuracy: 0.0001)
    }

    func testFirstGroupKeptWhenEverythingIsUntouched() throws {
        let groups = #"""
        [{"name":"Claude and GPT models","buckets":[{"window":"5h","reset_time":"2026-12-02T21:48:37Z","remaining_fraction":1}]},
         {"name":"Gemini Models","buckets":[{"window":"5h","reset_time":"2026-12-02T17:31:53Z","remaining_fraction":1}]}]
        """#
        let quota = try AntigravityQuotaFetcher.quota(fromUsageOutput: envelope(groups: groups), now: now)
        XCTAssertEqual(quota.windows.map(\.label), ["5h"], "Gemini sorts first, so it is the one kept")
        XCTAssertEqual(quota.windows[0].resetsAt, ISODate.parse("2026-12-02T17:31:53Z"))
    }

    func testFractionsAreClamped() throws {
        let groups = #"""
        [{"name":"Gemini Models","buckets":[
           {"window":"5h","reset_time":"2026-12-02T17:31:53Z","remaining_fraction":-0.25},
           {"window":"weekly","reset_time":"2026-12-08T18:32:49Z","remaining_fraction":1.5}]}]
        """#
        let quota = try AntigravityQuotaFetcher.quota(fromUsageOutput: envelope(groups: groups), now: now)
        XCTAssertEqual(quota.windows[0].usedPercent, 100, accuracy: 0.0001)
        XCTAssertEqual(quota.windows[1].usedPercent, 0, accuracy: 0.0001)
    }

    func testWindowSecondsParsing() {
        XCTAssertEqual(AntigravityQuotaFetcher.windowSeconds("5h"), 18000)
        XCTAssertEqual(AntigravityQuotaFetcher.windowSeconds("weekly"), 604800)
        XCTAssertEqual(AntigravityQuotaFetcher.windowSeconds("daily"), 86400)
        XCTAssertEqual(AntigravityQuotaFetcher.windowSeconds("24h"), 86400)
        XCTAssertNil(AntigravityQuotaFetcher.windowSeconds("fortnightly"))
    }

    // MARK: - Failures

    func testNonSuccessStatusThrows() throws {
        let groups = #"[{"name":"Gemini Models","buckets":[{"window":"5h","reset_time":"2026-12-02T17:31:53Z","remaining_fraction":0.5}]}]"#
        XCTAssertThrowsError(
            try AntigravityQuotaFetcher.quota(fromUsageOutput: envelope(groups: groups, status: "ERROR"), now: now)
        ) { XCTAssertEqual($0 as? AntigravityQuotaError, .decoding) }
    }

    func testGarbageAndEmptyOutputThrow() {
        for bad in ["not json", "{}", #"{"status":"SUCCESS"}"#] {
            XCTAssertThrowsError(try AntigravityQuotaFetcher.quota(fromUsageOutput: Data(bad.utf8), now: now)) {
                XCTAssertEqual($0 as? AntigravityQuotaError, .decoding)
            }
        }
        XCTAssertThrowsError(try AntigravityQuotaFetcher.quota(fromUsageOutput: envelope(groups: "[]"), now: now))
        XCTAssertThrowsError(
            try AntigravityQuotaFetcher.quota(fromUsageOutput: envelope(groups: #"[{"name":"Gemini Models","buckets":[]}]"#), now: now)
        )
    }

    func testFetchUsesRunnerOutputAndPropagatesRunnerFailure() async throws {
        let data = try fixture("agy-usage.json")
        let quota = try await AntigravityQuotaFetcher.fetch(now: now, run: { data })
        XCTAssertEqual(quota.windows.count, 2)

        do {
            _ = try await AntigravityQuotaFetcher.fetch(now: now, run: { throw RunnerFailure() })
            XCTFail("expected the runner failure")
        } catch {
            XCTAssertTrue(error is RunnerFailure)
        }
    }

    func testOldPersistedSnapshotWithPlanAndAccountKeyStillDecodes() throws {
        let json = #"{"windows":[],"planType":"Google AI Pro","fetchedAt":0,"accountKey":"abc"}"#
        let quota = try JSONDecoder().decode(AntigravityQuota.self, from: Data(json.utf8))
        XCTAssertEqual(quota.planType, "Google AI Pro")
        XCTAssertEqual(quota.accountKey, "abc")
    }

    // MARK: - Menu bar

    func testMenuBarSessionAndWeeklyPickGeminiWindows() throws {
        let quota = try AntigravityQuotaFetcher.quota(fromUsageOutput: try fixture("agy-usage.json"), now: now)
        let limits = ProviderLimits(
            agent: "antigravity", plan: nil, source: "Reported by Google",
            observedAt: now, windows: quota.windows
        )
        XCTAssertEqual(MenuBarLabelModel.sessionWindow(limits)?.label, "5h")
        XCTAssertEqual(MenuBarLabelModel.weeklyWindow(limits)?.label, "weekly")
        XCTAssertEqual(limits.iconWindows?.top.label, "5h")
        XCTAssertEqual(limits.iconWindows?.bottom?.label, "weekly")
    }

    func testRunsUsageWithoutLeavingAgyLogFiles() {
        XCTAssertEqual(AntigravityQuotaFetcher.arguments, ["--log-file", "/dev/null", "usage", "--json"])
    }
}
