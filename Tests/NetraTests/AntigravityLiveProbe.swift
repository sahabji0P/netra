import XCTest
@testable import Netra

/// Opt-in check that runs this Mac's real `agy usage --json`. Prints only
/// window labels, used percent, duration and reset time; never tokens or
/// emails. Netra's own data files are not touched.
/// NETRA_ANTIGRAVITY_LIVE=1 swift test --filter AntigravityLiveProbe
final class AntigravityLiveProbe: XCTestCase {
    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["NETRA_ANTIGRAVITY_LIVE"] != nil else {
            throw XCTSkip("set NETRA_ANTIGRAVITY_LIVE=1 to run the real agy CLI")
        }
    }

    func testLiveFetch() async throws {
        print("agy binary found:", AntigravityQuotaFetcher.resolveBinary() != nil)
        let quota = try await AntigravityQuotaFetcher.fetch()
        print("ANTIGRAVITY windows=\(quota.windows.count)")
        for window in quota.windows {
            let reset = window.resetsAt.map { ISO8601DateFormatter().string(from: $0) } ?? "-"
            let length = window.durationSeconds.map { "\(Int($0))s" } ?? "-"
            print("  \(window.label): \(String(format: "%.1f", window.usedPercent))% used, duration \(length), resets \(reset)")
        }
        XCTAssertFalse(quota.windows.isEmpty)
    }
}
