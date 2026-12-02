import Foundation
import XCTest
@testable import Netra

final class AntigravityQuotaTests: XCTestCase {
    private let now = ISODate.parse("2026-12-01T20:00:00Z")!

    private func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(
            Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"),
            "missing fixture \(name)"
        )
        return try Data(contentsOf: url)
    }

    // MARK: - Quota Parsing

    func testQuotaParsesRealShapeSharedGeminiWindowAndPlan() throws {
        let modelsData = try fixture("antigravity-available-models.json")
        let codeAssistData = try fixture("antigravity-load-code-assist.json")

        let quota = try AntigravityQuotaFetcher.quota(
            fromModels: modelsData,
            codeAssist: codeAssistData,
            accountKey: "acct-key-1",
            now: now
        )

        XCTAssertEqual(quota.planType, "Google AI Pro")
        XCTAssertEqual(quota.fetchedAt, now)
        XCTAssertEqual(quota.accountKey, "acct-key-1")

        // Every Gemini model shares one quotaInfo, so they collapse into one window.
        // The tab model (fraction 1, no reset) and the disabled Claude models
        // (no quotaInfo) never produce a window.
        XCTAssertEqual(quota.windows.count, 1)
        let shared = quota.windows[0]
        XCTAssertEqual(shared.label, "Gemini")
        XCTAssertEqual(shared.usedPercent, 3.119946, accuracy: 0.0001)
        XCTAssertEqual(shared.resetsAt, ISODate.parse("2026-12-02T17:31:53Z"))
    }

    func testPlanTypeFallsBackToCurrentTierWhenPaidTierAbsent() throws {
        let modelsData = try fixture("antigravity-available-models.json")
        let currentOnly = Data(#"{"currentTier":{"id":"standard-tier","name":"Antigravity"}}"#.utf8)

        let withCurrent = try AntigravityQuotaFetcher.quota(
            fromModels: modelsData, codeAssist: currentOnly, accountKey: nil, now: now
        )
        XCTAssertEqual(withCurrent.planType, "Antigravity")

        let withoutCodeAssist = try AntigravityQuotaFetcher.quota(
            fromModels: modelsData, codeAssist: nil, accountKey: nil, now: now
        )
        XCTAssertNil(withoutCodeAssist.planType)
    }

    func testQuotaClampsOutOfRangeFractionsAndSortsTiesByLabel() throws {
        let json = """
        {
          "models": {
            "zeta": {
              "displayName": "Zeta Model",
              "quotaInfo": { "remainingFraction": 1.5, "resetTime": "2026-12-02T02:00:00Z" }
            },
            "alpha": {
              "displayName": "Alpha Model",
              "quotaInfo": { "remainingFraction": 1.2, "resetTime": "2026-12-02T03:00:00Z" }
            },
            "over": {
              "displayName": "Overused Model",
              "quotaInfo": { "remainingFraction": -0.25, "resetTime": "2026-12-02T00:00:00Z" }
            }
          }
        }
        """
        let quota = try AntigravityQuotaFetcher.quota(
            fromModels: Data(json.utf8), codeAssist: nil, accountKey: nil, now: now
        )

        XCTAssertEqual(quota.windows.map(\.label), ["Overused Model", "Alpha Model", "Zeta Model"])
        XCTAssertEqual(quota.windows[0].usedPercent, 100.0, accuracy: 0.001)
        XCTAssertEqual(quota.windows[1].usedPercent, 0.0, accuracy: 0.001)
        XCTAssertEqual(quota.windows[2].usedPercent, 0.0, accuracy: 0.001)
    }

    func testQuotaThrowsDecodingOnInvalidPayload() {
        XCTAssertThrowsError(
            try AntigravityQuotaFetcher.quota(fromModels: Data("{}".utf8), codeAssist: nil, accountKey: nil, now: now)
        ) { error in
            XCTAssertEqual(error as? AntigravityQuotaError, .decoding)
        }
    }

    // MARK: - Keychain Credential Decoding

    private func syntheticCredentialJSON(
        token: String = "synthetic-antigravity-token",
        expiry: String = "2026-12-01T21:00:00Z",
        email: String? = "test@example.com"
    ) -> Data {
        var object: [String: Any] = [
            "token": [
                "access_token": token,
                "expiry": expiry,
            ],
        ]
        if let email {
            object["id_token_email"] = email
        }
        return try! JSONSerialization.data(withJSONObject: object)
    }

    func testCredentialsDecodePlainBase64AndHexKeyringFormats() throws {
        let jsonData = syntheticCredentialJSON()
        let expectedExpiry = ISODate.parse("2026-12-01T21:00:00Z")!

        // 1. Plain JSON
        let plain = try AntigravityQuotaFetcher.credentials(fromKeychainData: jsonData, now: now)
        XCTAssertEqual(plain.accessToken, "synthetic-antigravity-token")
        XCTAssertEqual(plain.expiresAt, expectedExpiry)
        let expectedKey = try XCTUnwrap(plain.accountKey)
        XCTAssertEqual(expectedKey.count, 16)
        XCTAssertFalse(expectedKey.contains("test@example.com"))

        // 2. go-keyring-base64:
        let b64Payload = Data(("go-keyring-base64:" + jsonData.base64EncodedString() + "\n").utf8)
        let fromB64 = try AntigravityQuotaFetcher.credentials(fromKeychainData: b64Payload, now: now)
        XCTAssertEqual(fromB64, plain)

        // 3. go-keyring-encoded: (hex)
        let hex = jsonData.map { String(format: "%02x", $0) }.joined()
        let hexPayload = Data(("go-keyring-encoded:" + hex).utf8)
        let fromHex = try AntigravityQuotaFetcher.credentials(fromKeychainData: hexPayload, now: now)
        XCTAssertEqual(fromHex, plain)

        // Reusable when > 60s left, not reusable within 60s of expiry
        XCTAssertTrue(AntigravityQuotaFetcher.isReusable(plain, now: now))
        XCTAssertFalse(AntigravityQuotaFetcher.isReusable(plain, now: expectedExpiry.addingTimeInterval(-60)))
    }

    func testCredentialsThrowTokenExpiredWhenExpiryAtOrBeforeNow() {
        let expiredData = syntheticCredentialJSON(expiry: "2026-12-01T19:59:59Z")
        XCTAssertThrowsError(
            try AntigravityQuotaFetcher.credentials(fromKeychainData: expiredData, now: now)
        ) { error in
            XCTAssertEqual(error as? AntigravityQuotaError, .tokenExpired)
        }

        let boundaryData = syntheticCredentialJSON(expiry: "2026-12-01T20:00:00Z")
        XCTAssertThrowsError(
            try AntigravityQuotaFetcher.credentials(fromKeychainData: boundaryData, now: now)
        ) { error in
            XCTAssertEqual(error as? AntigravityQuotaError, .tokenExpired)
        }
    }

    func testCredentialsThrowDecodingForMalformedPayloads() {
        for bad in [
            Data("go-keyring-base64:%%%".utf8),
            Data("go-keyring-encoded:zz".utf8),
            Data("go-keyring-encoded:abc".utf8),
            Data("{}".utf8),
        ] {
            XCTAssertThrowsError(try AntigravityQuotaFetcher.credentials(fromKeychainData: bad, now: now)) { error in
                XCTAssertEqual(error as? AntigravityQuotaError, .decoding)
            }
        }
    }

    func testAccountKeyMismatchIdentifiesDifferentAccountsAndDropsPreviousQuota() throws {
        let first = try AntigravityQuotaFetcher.credentials(
            fromKeychainData: syntheticCredentialJSON(email: "test@example.com"), now: now
        )
        let second = try AntigravityQuotaFetcher.credentials(
            fromKeychainData: syntheticCredentialJSON(email: "other@example.com"), now: now
        )
        XCTAssertNotNil(first.accountKey)
        XCTAssertNotNil(second.accountKey)
        XCTAssertNotEqual(first.accountKey, second.accountKey)

        // When UsageStore compares a previous quota's accountKey against the current
        // cached accountKey, a mismatch must not reuse the previous account's quota.
        let previousQuota = AntigravityQuota(
            windows: [QuotaWindow(label: "Gemini", usedPercent: 40, resetsAt: now.addingTimeInterval(3600))],
            planType: "Google AI Pro",
            fetchedAt: now,
            accountKey: first.accountKey
        )
        let canKeepOnError = previousQuota.accountKey == nil
            || second.accountKey == nil
            || previousQuota.accountKey == second.accountKey
        XCTAssertFalse(canKeepOnError)
    }

    // MARK: - agy-assisted refresh

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var _keychain: Data?
        private var _posts: [String] = []
        private var _tokens: [String] = []
        var failFirstModelsWith401 = false
        var summaryFails = false
        private var failed = false

        init(keychain: Data?) { _keychain = keychain }
        var keychain: Data? {
            get { lock.lock(); defer { lock.unlock() }; return _keychain }
            set { lock.lock(); defer { lock.unlock() }; _keychain = newValue }
        }
        var posts: [String] { lock.lock(); defer { lock.unlock() }; return _posts }
        var tokens: [String] { lock.lock(); defer { lock.unlock() }; return _tokens }
        func record(_ suffix: String, _ token: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            _posts.append(suffix); _tokens.append(token)
            if failFirstModelsWith401, suffix == ":retrieveUserQuotaSummary", !failed {
                failed = true
                return false
            }
            return true
        }
    }

    private func credentialPayload(token: String, expiry: String) -> Data {
        syntheticCredentialJSON(token: token, expiry: expiry)
    }

    private func environment(
        box: Box, refresher: AntigravityQuotaFetcher.AgyRefresher
    ) throws -> AntigravityQuotaFetcher.Environment {
        let models = try fixture("antigravity-available-models.json")
        let codeAssist = try fixture("antigravity-load-code-assist.json")
        let summary = try fixture("antigravity-quota-summary.json")
        return AntigravityQuotaFetcher.Environment(
            readKeychain: { _ in box.keychain },
            post: { suffix, token in
                if !box.record(suffix, token) { throw AntigravityQuotaError.http(401) }
                switch suffix {
                case ":retrieveUserQuotaSummary":
                    if box.summaryFails { throw AntigravityQuotaError.http(500) }
                    return summary
                case ":fetchAvailableModels": return models
                default: return codeAssist
                }
            },
            refresher: refresher
        )
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        var value: Int { lock.lock(); defer { lock.unlock() }; return n }
        func bump() { lock.lock(); n += 1; lock.unlock() }
    }

    func testExpiredTokenRunsAgyOnceThenRereadsKeychainAndSucceeds() async throws {
        AntigravityQuotaFetcher.resetCachesForTesting()
        defer { AntigravityQuotaFetcher.resetCachesForTesting() }
        let box = Box(keychain: credentialPayload(token: "stale-synthetic", expiry: "2026-12-01T19:00:00Z"))
        let runs = Counter()
        let fresh = credentialPayload(token: "fresh-synthetic", expiry: "2026-12-01T21:00:00Z")
        let refresher = AntigravityQuotaFetcher.AgyRefresher {
            runs.bump()
            box.keychain = fresh
        }

        let quota = try await AntigravityQuotaFetcher.fetch(
            now: now, environment: try environment(box: box, refresher: refresher)
        )

        XCTAssertEqual(runs.value, 1)
        XCTAssertEqual(quota.windows.map(\.label), ["Gemini · 5h", "Gemini · Weekly"])
        XCTAssertEqual(Set(box.tokens), ["fresh-synthetic"], "the stale token is never sent")
    }

    func testStillExpiredAfterAgyFailsCleanlyAndThrottlesRepeatRuns() async throws {
        AntigravityQuotaFetcher.resetCachesForTesting()
        defer { AntigravityQuotaFetcher.resetCachesForTesting() }
        let box = Box(keychain: credentialPayload(token: "stale-synthetic", expiry: "2026-12-01T19:00:00Z"))
        let runs = Counter()
        let refresher = AntigravityQuotaFetcher.AgyRefresher { runs.bump() }
        let env = try environment(box: box, refresher: refresher)

        for offset in [0.0, 60.0, 540.0] {
            do {
                _ = try await AntigravityQuotaFetcher.fetch(now: now.addingTimeInterval(offset), environment: env)
                XCTFail("expected tokenExpired")
            } catch {
                XCTAssertEqual(error as? AntigravityQuotaError, .tokenExpired)
            }
        }
        XCTAssertEqual(runs.value, 1, "agy runs at most once per interval, even after failure")
        XCTAssertTrue(box.posts.isEmpty, "no network call without a valid token")

        do {
            _ = try await AntigravityQuotaFetcher.fetch(now: now.addingTimeInterval(11 * 60), environment: env)
            XCTFail("expected tokenExpired")
        } catch {
            XCTAssertEqual(error as? AntigravityQuotaError, .tokenExpired)
        }
        XCTAssertEqual(runs.value, 2, "allowed again after the interval")
    }

    func testHTTP401RefreshesViaAgyAndRetriesOnce() async throws {
        AntigravityQuotaFetcher.resetCachesForTesting()
        defer { AntigravityQuotaFetcher.resetCachesForTesting() }
        let box = Box(keychain: credentialPayload(token: "revoked-synthetic", expiry: "2026-12-01T21:00:00Z"))
        box.failFirstModelsWith401 = true
        let runs = Counter()
        let fresh = credentialPayload(token: "fresh-synthetic", expiry: "2026-12-01T22:00:00Z")
        let refresher = AntigravityQuotaFetcher.AgyRefresher {
            runs.bump()
            box.keychain = fresh
        }

        let quota = try await AntigravityQuotaFetcher.fetch(
            now: now, environment: try environment(box: box, refresher: refresher)
        )

        XCTAssertEqual(runs.value, 1)
        XCTAssertEqual(quota.planType, "Google AI Pro")
        XCTAssertEqual(box.tokens.first, "revoked-synthetic")
        XCTAssertEqual(box.tokens.last, "fresh-synthetic")
    }

    func testMissingKeychainItemDoesNotRunAgy() async throws {
        AntigravityQuotaFetcher.resetCachesForTesting()
        defer { AntigravityQuotaFetcher.resetCachesForTesting() }
        let runs = Counter()
        let refresher = AntigravityQuotaFetcher.AgyRefresher { runs.bump() }
        do {
            _ = try await AntigravityQuotaFetcher.fetch(
                now: now, environment: try environment(box: Box(keychain: nil), refresher: refresher)
            )
            XCTFail("expected noCredentials")
        } catch {
            XCTAssertEqual(error as? AntigravityQuotaError, .noCredentials)
        }
        XCTAssertEqual(runs.value, 0)
    }

    // MARK: - Quota summary

    func testSummaryMapsGeminiWindowsWithDurationsAndDropsUntouchedGroup() throws {
        let quota = try AntigravityQuotaFetcher.quota(
            fromSummary: try fixture("antigravity-quota-summary.json"),
            codeAssist: try fixture("antigravity-load-code-assist.json"),
            accountKey: nil, now: now
        )
        XCTAssertEqual(quota.planType, "Google AI Pro")
        XCTAssertEqual(quota.windows.map(\.label), ["Gemini · 5h", "Gemini · Weekly"])
        XCTAssertEqual(quota.windows.map(\.durationSeconds), [18000, 604800])
        XCTAssertEqual(quota.windows[0].usedPercent, 3.119946, accuracy: 0.0001)
        XCTAssertEqual(quota.windows[1].usedPercent, 8.121336, accuracy: 0.0001)
        XCTAssertEqual(quota.windows[0].resetsAt, ISODate.parse("2026-12-02T17:31:53Z"))
    }

    func testSummaryShowsOtherGroupOnceTouchedAndKeepsGeminiFirst() throws {
        let json = #"""
        {"groups":[
         {"displayName":"Claude and GPT models","buckets":[
           {"window":"weekly","resetTime":"2026-12-09T16:48:37Z","remainingFraction":0.5},
           {"window":"5h","resetTime":"2026-12-02T21:48:37Z","remainingFraction":0.75}]},
         {"displayName":"Gemini Models","buckets":[
           {"window":"weekly","resetTime":"2026-12-08T18:32:49Z","remainingFraction":0.9},
           {"window":"5h","resetTime":"2026-12-02T17:31:53Z","remainingFraction":1}]}]}
        """#
        let windows = AntigravityQuotaFetcher.summaryWindows(fromSummary: Data(json.utf8))
        XCTAssertEqual(windows.map(\.label), ["Gemini · 5h", "Gemini · Weekly", "Claude & GPT · 5h", "Claude & GPT · Weekly"])
    }

    func testSummaryKeepsFirstGroupWhenEverythingIsUntouched() {
        let json = #"""
        {"groups":[
         {"displayName":"Claude and GPT models","buckets":[{"window":"5h","resetTime":"2026-12-02T21:48:37Z","remainingFraction":1}]},
         {"displayName":"Gemini Models","buckets":[{"window":"5h","resetTime":"2026-12-02T17:31:53Z","remainingFraction":1}]}]}
        """#
        let windows = AntigravityQuotaFetcher.summaryWindows(fromSummary: Data(json.utf8))
        XCTAssertEqual(windows.map(\.label), ["Gemini · 5h"], "Gemini sorts first, so it is the one kept")
    }

    func testWindowSecondsParsing() {
        XCTAssertEqual(AntigravityQuotaFetcher.windowSeconds("5h"), 18000)
        XCTAssertEqual(AntigravityQuotaFetcher.windowSeconds("weekly"), 604800)
        XCTAssertEqual(AntigravityQuotaFetcher.windowSeconds("daily"), 86400)
        XCTAssertEqual(AntigravityQuotaFetcher.windowSeconds("24h"), 86400)
        XCTAssertNil(AntigravityQuotaFetcher.windowSeconds("fortnightly"))
    }

    func testFetchFallsBackToPerModelQuotaWhenSummaryFails() async throws {
        AntigravityQuotaFetcher.resetCachesForTesting()
        defer { AntigravityQuotaFetcher.resetCachesForTesting() }
        let box = Box(keychain: credentialPayload(token: "ok-synthetic", expiry: "2026-12-01T21:00:00Z"))
        box.summaryFails = true
        let quota = try await AntigravityQuotaFetcher.fetch(
            now: now, environment: try environment(box: box, refresher: .init { })
        )
        XCTAssertEqual(quota.windows.map(\.label), ["Gemini"])
        XCTAssertNil(quota.windows[0].durationSeconds)
        XCTAssertEqual(box.posts.prefix(2), [":retrieveUserQuotaSummary", ":fetchAvailableModels"])
    }

    func testMenuBarSessionAndWeeklyPickGeminiWindows() throws {
        let quota = try AntigravityQuotaFetcher.quota(
            fromSummary: try fixture("antigravity-quota-summary.json"),
            codeAssist: nil, accountKey: nil, now: now
        )
        let limits = ProviderLimits(
            agent: "antigravity", plan: nil, source: "Reported by Google",
            observedAt: now, windows: quota.windows
        )
        XCTAssertEqual(MenuBarLabelModel.sessionWindow(limits)?.label, "Gemini · 5h")
        XCTAssertEqual(MenuBarLabelModel.weeklyWindow(limits)?.label, "Gemini · Weekly")
        XCTAssertEqual(limits.iconWindows?.top.label, "Gemini · 5h")
        XCTAssertEqual(limits.iconWindows?.bottom?.label, "Gemini · Weekly")
    }
}
