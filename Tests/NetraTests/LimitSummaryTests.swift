import XCTest
@testable import Netra

final class LimitSummaryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_400_000)

    private func window(used: Double, elapsedFraction: Double, duration: Double = 7 * 86400, label: String = "weekly") -> QuotaWindow {
        QuotaWindow(
            label: label, usedPercent: used,
            resetsAt: now.addingTimeInterval((1 - elapsedFraction) * duration),
            durationSeconds: duration
        )
    }

    func testTitlesReadAsSentenceCase() {
        XCTAssertEqual(LimitText.title("5h"), "Session · 5h")
        XCTAssertEqual(LimitText.title("weekly"), "Weekly")
        XCTAssertEqual(LimitText.title("weekly · Fable"), "Weekly · Fable")
        XCTAssertEqual(LimitText.title("auto models"), "Auto models")
        XCTAssertEqual(LimitText.title("2h"), "2-hour")
        XCTAssertEqual(LimitText.title("Grok Bot"), "Grok Bot")
    }

    func testAmountHonoursUsedOrRemainingAndClamps() {
        let w = window(used: 54.4, elapsedFraction: 0.5)
        XCTAssertEqual(LimitText.amount(w, showRemaining: false, isEstimate: false), "54% used")
        XCTAssertEqual(LimitText.amount(w, showRemaining: true, isEstimate: false), "46% left")
        let over = window(used: 130, elapsedFraction: 0.5)
        XCTAssertEqual(LimitText.amount(over, showRemaining: true, isEstimate: false), "0% left")
        XCTAssertEqual(LimitText.amount(over, showRemaining: false, isEstimate: true), "1.3× of peak")
    }

    func testShortTitlesNameAWindowInOneWord() {
        XCTAssertEqual(LimitText.shortTitle("5h"), "Session")
        XCTAssertEqual(LimitText.shortTitle("weekly"), "Weekly")
        XCTAssertEqual(LimitText.shortTitle("weekly · Fable"), "Fable")
        XCTAssertEqual(LimitText.shortTitle("included usage"), "Included")
        XCTAssertEqual(LimitText.shortTitle("API models"), "API")
        XCTAssertEqual(LimitText.shortTitle("monthly"), "Monthly")
    }

    func testResetTimeIsTheResetWithoutItsVerb() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let soon = now.addingTimeInterval(3 * 3600 + 48 * 60)
        XCTAssertEqual(LimitText.resetTime(soon, style: .countdown, now: now), "3h 48m")
        XCTAssertEqual(LimitText.reset(soon, style: .countdown, now: now), "Resets in 3h 48m")
        XCTAssertEqual(
            LimitText.reset(soon, style: .clock, now: now),
            "Resets \(LimitText.resetTime(soon, style: .clock, now: now))"
        )
    }

    func testOnlyAPaceThatRunsOutOrIsReachedNeedsItsOwnLine() {
        XCTAssertTrue(LimitText.needsAttention(.exhausted))
        XCTAssertTrue(LimitText.needsAttention(.ahead(points: 14, runsOutIn: 7_000)))
        XCTAssertFalse(LimitText.needsAttention(.ahead(points: 14, runsOutIn: nil)))
        XCTAssertFalse(LimitText.needsAttention(.behind(points: 48)))
        XCTAssertFalse(LimitText.needsAttention(.onPace))
        XCTAssertFalse(LimitText.needsAttention(nil))
    }

    func testCountdownAndClockResets() {
        XCTAssertEqual(LimitText.reset(now.addingTimeInterval(2 * 86400 + 4 * 3600), style: .countdown, now: now), "Resets in 2d 4h")
        XCTAssertEqual(LimitText.reset(now.addingTimeInterval(3 * 3600 + 12 * 60), style: .countdown, now: now), "Resets in 3h 12m")
        XCTAssertEqual(LimitText.reset(now.addingTimeInterval(20), style: .countdown, now: now), "Resets in 1m")
        XCTAssertTrue(LimitText.reset(now.addingTimeInterval(2 * 86400), style: .clock, now: now).hasPrefix("Resets "))
    }

    func testPaceComparesUsageWithEvenBurn() {
        XCTAssertEqual(LimitText.pace(window(used: 50, elapsedFraction: 0.52), now: now), .onPace)
        XCTAssertEqual(LimitText.pace(window(used: 100, elapsedFraction: 0.4), now: now), .exhausted)
        XCTAssertEqual(LimitText.pace(window(used: 20, elapsedFraction: 0.5), now: now), .behind(points: 30))
        // 60% used halfway through a week: at this rate the rest lasts
        // 40 / (60 / 3.5d) ≈ 2.33d, before the 3.5d reset.
        guard case .ahead(let points, let runsOut)? = LimitText.pace(window(used: 60, elapsedFraction: 0.5), now: now) else {
            return XCTFail("expected ahead of pace")
        }
        XCTAssertEqual(points, 10)
        XCTAssertEqual(try XCTUnwrap(runsOut), 2.333 * 86400, accuracy: 3600)
        // Linear burn: being ahead always means running out before the reset.
        guard case .ahead(_, let early)? = LimitText.pace(window(used: 30, elapsedFraction: 0.2), now: now) else {
            return XCTFail("expected ahead of pace")
        }
        XCTAssertEqual(try XCTUnwrap(early), (70.0 / 30.0) * 0.2 * 7 * 86400, accuracy: 60)
        // Unknown length or too early: no judgement.
        XCTAssertNil(LimitText.pace(QuotaWindow(label: "weekly", usedPercent: 50, resetsAt: now), now: now))
        XCTAssertNil(LimitText.pace(window(used: 5, elapsedFraction: 0.01), now: now))
        XCTAssertNil(LimitText.pace(window(used: 0, elapsedFraction: 0.4), now: now), "no usage, no pace")
    }

    func testProviderLimitsFollowOrderAndPickIconWindows() {
        let snapshot = UsageSnapshot(
            fetchedAt: now, report: CCUnifiedReport(daily: [], weekly: [], monthly: []),
            activeBlock: nil,
            codexQuota: CodexQuota(windows: [window(used: 52, elapsedFraction: 0.5)], planType: "team", observedAt: now),
            claudeQuota: ClaudeQuota(
                windows: [
                    window(used: 1, elapsedFraction: 0.5, duration: 5 * 3600, label: "5h"),
                    window(used: 54, elapsedFraction: 0.5),
                    window(used: 70, elapsedFraction: 0.5, label: "weekly · Fable"),
                ],
                subscriptionType: "Max 5x", fetchedAt: now, source: .claudeCodeCache
            )
        )
        let limits = snapshot.providerLimits(order: ["codex", "claude", "cursor"], now: now)
        XCTAssertEqual(limits.map(\.agent), ["codex", "claude"])
        let claude = limits[1]
        XCTAssertEqual(claude.mostConstrained?.label, "weekly · Fable")
        XCTAssertEqual(claude.iconWindows?.top.label, "5h")
        XCTAssertEqual(claude.iconWindows?.bottom?.label, "weekly · Fable")
    }

    /// Grok Bot shares Cursor's login but has its own weekly allowance, so
    /// it is lifted out of Cursor's card into a provider of its own.
    func testGrokBotWindowBecomesItsOwnProvider() throws {
        let cursor = CursorQuota(
            windows: [
                window(used: 54, elapsedFraction: 0.4, duration: 30 * 86400, label: "included usage"),
                window(used: 88, elapsedFraction: 0.4, duration: 30 * 86400, label: "API models"),
                window(used: 9, elapsedFraction: 0.2, label: CursorUsageFetcher.grokWindowLabel),
            ],
            planType: "pro", fetchedAt: now
        )
        let snapshot = UsageSnapshot(
            fetchedAt: now, report: CCUnifiedReport(daily: [], weekly: [], monthly: []),
            activeBlock: nil, codexQuota: nil, claudeQuota: nil, cursorQuota: cursor
        )
        let limits = snapshot.providerLimits(order: AppPreferences.limitProviders, now: now)
        XCTAssertEqual(limits.map(\.agent), ["cursor", "cursor-grok-bot"])
        XCTAssertEqual(limits[0].windows.map(\.label), ["included usage", "API models"])
        XCTAssertEqual(limits[0].mostConstrained?.label, "API models")
        let grok = limits[1]
        XCTAssertEqual(grok.windows.map(\.label), ["weekly"])
        XCTAssertEqual(try XCTUnwrap(grok.windows.first).usedPercent, 9)
        XCTAssertEqual(grok.source, "Reported by Cursor")
        XCTAssertNil(grok.plan)
        // The reset keeps its stored key but is credited to Grok Bot.
        let reset = try XCTUnwrap(snapshot.celebratableWindows().first { $0.key == "cursor:Grok Bot" })
        XCTAssertEqual(reset.provider, "cursor-grok-bot")
    }

    func testNoGrokAllowanceMeansNoGrokCard() {
        let cursor = CursorQuota(
            windows: [window(used: 54, elapsedFraction: 0.4, duration: 30 * 86400, label: "included usage")],
            planType: "pro", fetchedAt: now
        )
        let snapshot = UsageSnapshot(
            fetchedAt: now, report: CCUnifiedReport(daily: [], weekly: [], monthly: []),
            activeBlock: nil, codexQuota: nil, claudeQuota: nil, cursorQuota: cursor
        )
        XCTAssertEqual(snapshot.providerLimits(order: AppPreferences.limitProviders, now: now).map(\.agent), ["cursor"])
    }

    func testAntigravityLimitsDropExpiredWindows() {
        let antigravity = AntigravityQuota(
            windows: [
                QuotaWindow(label: "Claude Sonnet 4.5", usedPercent: 100, resetsAt: now.addingTimeInterval(-60)),
                QuotaWindow(label: "Gemini", usedPercent: 28, resetsAt: now.addingTimeInterval(3600)),
            ],
            planType: "Google AI Pro",
            fetchedAt: now
        )
        let activeSnapshot = UsageSnapshot(
            fetchedAt: now, report: CCUnifiedReport(daily: [], weekly: [], monthly: []),
            activeBlock: nil, codexQuota: nil, claudeQuota: nil, antigravityQuota: antigravity
        )
        let limits = activeSnapshot.providerLimits(order: AppPreferences.limitProviders, now: now)
        XCTAssertEqual(limits.map(\.agent), ["antigravity"])
        XCTAssertEqual(limits[0].windows.map(\.label), ["Gemini"])
        XCTAssertEqual(limits[0].plan, "Google AI Pro")
        XCTAssertEqual(limits[0].source, "Reported by Google")

        let allExpired = AntigravityQuota(
            windows: [QuotaWindow(label: "Gemini", usedPercent: 28, resetsAt: now.addingTimeInterval(-1))],
            planType: "Google AI Pro",
            fetchedAt: now
        )
        let expiredSnapshot = UsageSnapshot(
            fetchedAt: now, report: CCUnifiedReport(daily: [], weekly: [], monthly: []),
            activeBlock: nil, codexQuota: nil, claudeQuota: nil, antigravityQuota: allExpired
        )
        XCTAssertTrue(expiredSnapshot.providerLimits(order: AppPreferences.limitProviders, now: now).isEmpty)
    }

    @MainActor
    func testPersonalizationPreferencesPersist() {
        let suite = "NetraTests.LimitPrefs"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = AppPreferences(defaults: defaults)
        XCTAssertEqual(preferences.orderedLimitProviders, ["claude", "codex", "cursor", "cursor-grok-bot", "antigravity"])
        preferences.barsShowRemaining = true
        preferences.resetTimeStyle = .clock
        preferences.showsPace = false
        preferences.defaultPeriod = .week
        preferences.moveLimitProvider("cursor", by: -1)

        let reloaded = AppPreferences(defaults: defaults)
        XCTAssertTrue(reloaded.barsShowRemaining)
        XCTAssertEqual(reloaded.resetTimeStyle, .clock)
        XCTAssertFalse(reloaded.showsPace)
        XCTAssertEqual(reloaded.defaultPeriod, .week)
        XCTAssertEqual(reloaded.orderedLimitProviders, ["claude", "cursor", "codex", "cursor-grok-bot", "antigravity"])
    }
}
