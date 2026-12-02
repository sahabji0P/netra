import CryptoKit
import Foundation
import os

enum AntigravityQuotaError: Error, Equatable {
    case noCredentials
    case tokenExpired
    case http(Int)
    case decoding
}

/// Fetches Antigravity quota windows from Google's Cloud Code internal API
/// using the OAuth token stored in the macOS Keychain under service `"gemini"`,
/// account `"antigravity"`. Never calls Google's token endpoint (an expired
/// token is refreshed by running the agy CLI) and never stores raw emails.
enum AntigravityQuotaFetcher {
    struct Credentials: Equatable, Sendable {
        var accessToken: String
        var expiresAt: Date?
        var accountKey: String?
    }

    static let baseURL = URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal")!

    private static let log = Logger(subsystem: "com.sahabji0P.netra", category: "antigravity")
    private static let securityReader = QuietSecurityRead()
    private static let credentialCache = OSAllocatedUnfairLock<Credentials?>(initialState: nil)
    private static let planCache = OSAllocatedUnfairLock<(accountKey: String?, plan: String?, fetchedAt: Date)?>(initialState: nil)
    private static let planTTL: TimeInterval = 60 * 60

    static func invalidateCachedCredentials() {
        credentialCache.withLock { $0 = nil }
    }

    static func cachedAccountKey() -> String? {
        credentialCache.withLock { $0?.accountKey }
    }

    static func isReusable(_ credentials: Credentials, now: Date = .now) -> Bool {
        guard let expiresAt = credentials.expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) > 60
    }

    private static func cachedCredentials(now: Date = .now) -> Credentials? {
        credentialCache.withLock { cached in
            if let credentials = cached, !isReusable(credentials, now: now) { cached = nil }
            return cached
        }
    }

    // MARK: - Keychain & Credential Decoding

    static func credentials(fromKeychainData data: Data, now: Date = .now) throws -> Credentials {
        let jsonData = try unwrapKeyringPayload(data)
        guard let object = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let token = object["token"] as? [String: Any],
              let accessToken = JSONValue.string(token["access_token"]) else {
            throw AntigravityQuotaError.decoding
        }

        let expiresAt = JSONValue.string(token["expiry"]).flatMap(ISODate.parse)
        if let expiresAt, expiresAt <= now {
            throw AntigravityQuotaError.tokenExpired
        }

        let accountKey = JSONValue.string(object["id_token_email"]).map(hashAccountKey)
        return Credentials(accessToken: accessToken, expiresAt: expiresAt, accountKey: accountKey)
    }

    private static func unwrapKeyringPayload(_ data: Data) throws -> Data {
        let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("go-keyring-base64:") {
            let encoded = String(raw.dropFirst("go-keyring-base64:".count))
            guard let decoded = Data(base64Encoded: encoded) else {
                throw AntigravityQuotaError.decoding
            }
            return decoded
        }
        if raw.hasPrefix("go-keyring-encoded:") {
            let hex = String(raw.dropFirst("go-keyring-encoded:".count))
            guard let decoded = decodeHex(hex) else {
                throw AntigravityQuotaError.decoding
            }
            return decoded
        }
        return data
    }

    private static func decodeHex(_ hex: String) -> Data? {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var bytes = Data()
        bytes.reserveCapacity(chars.count / 2)
        for index in stride(from: 0, to: chars.count, by: 2) {
            let pair = String(bytes: [chars[index], chars[index + 1]], encoding: .utf8) ?? ""
            guard let byte = UInt8(pair, radix: 16) else { return nil }
            bytes.append(byte)
        }
        return bytes
    }

    private static func hashAccountKey(_ email: String) -> String {
        let digest = SHA256.hash(data: Data(email.lowercased().utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return String(hex.prefix(16))
    }

    // MARK: - agy-assisted token refresh

    /// Antigravity's access token lives about an hour and only the `agy` CLI
    /// refreshes it. Netra never calls Google's token endpoint; instead, when the
    /// token is expired, it runs `agy models` (which makes agy refresh and save
    /// its own sign-in) and re-reads the Keychain. Attempts are spaced so a
    /// signed-out or missing agy never spawns a process on every refresh.
    final class AgyRefresher: Sendable {
        static let shared = AgyRefresher()
        static let minInterval: TimeInterval = 10 * 60
        static let timeout: TimeInterval = 20

        private let run: @Sendable () async -> Void
        private let lastAttempt = OSAllocatedUnfairLock<Date?>(initialState: nil)

        init(run: @escaping @Sendable () async -> Void = AgyRefresher.runAgyModels) {
            self.run = run
        }

        /// Runs agy at most once per `minInterval` (counted from the last
        /// attempt, successful or not). Returns whether it ran.
        @discardableResult
        func refreshIfAllowed(now: Date = .now) async -> Bool {
            let allowed = lastAttempt.withLock { last -> Bool in
                if let last, now.timeIntervalSince(last) < Self.minInterval { return false }
                last = now
                return true
            }
            guard allowed else { return false }
            await run()
            return true
        }

        static func resolveBinary() -> URL? {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let candidates = [
                ProcessInfo.processInfo.environment["NETRA_AGY"],
                "\(home)/.local/bin/agy",
                "/opt/homebrew/bin/agy",
                "/usr/local/bin/agy",
            ].compactMap { $0 }
            return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
                .map { URL(fileURLWithPath: $0) }
        }

        /// Blocking work stays off the cooperative pool and the main actor.
        @Sendable private static func runAgyModels() async {
            guard let binary = resolveBinary() else { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    _ = try? ProcessRunner.run(
                        binary.path, ["models"], capturesOutput: false, timeout: timeout
                    )
                    continuation.resume()
                }
            }
        }
    }

    // MARK: - Network Fetch

    /// The outside world, injectable so tests need no Keychain, agy or network.
    struct Environment: Sendable {
        var readKeychain: @Sendable (_ allowingPrompt: Bool) -> Data?
        var post: @Sendable (_ suffix: String, _ accessToken: String) async throws -> Data
        var refresher: AgyRefresher

        static let live = Environment(
            readKeychain: { allowingPrompt in
                securityReader.read(service: "gemini", account: "antigravity", allowingPrompt: allowingPrompt)
            },
            post: { try await postEmptyRPC($0, accessToken: $1) },
            refresher: .shared
        )
    }

    /// Test hook: forget every cached credential and plan.
    static func resetCachesForTesting() {
        credentialCache.withLock { $0 = nil }
        planCache.withLock { $0 = nil }
    }

    private static func loadCredentials(
        _ env: Environment, allowingPrompt: Bool, now: Date
    ) throws -> Credentials {
        guard let data = env.readKeychain(allowingPrompt) else {
            throw AntigravityQuotaError.noCredentials
        }
        let parsed = try credentials(fromKeychainData: data, now: now)
        credentialCache.withLock { $0 = parsed }
        return parsed
    }

    /// Asks agy to refresh its own token (throttled), then re-reads the Keychain.
    private static func credentialsAfterAgyRefresh(
        _ env: Environment, allowingPrompt: Bool, now: Date
    ) async throws -> Credentials {
        await env.refresher.refreshIfAllowed(now: now)
        invalidateCachedCredentials()
        return try loadCredentials(env, allowingPrompt: allowingPrompt, now: now)
    }

    static func fetch(
        allowingPrompt: Bool = false,
        now: Date = .now,
        environment env: Environment = .live
    ) async throws -> AntigravityQuota {
        var credentials: Credentials
        var refreshed = false
        if let cached = cachedCredentials(now: now) {
            credentials = cached
        } else {
            do {
                credentials = try loadCredentials(env, allowingPrompt: allowingPrompt, now: now)
            } catch AntigravityQuotaError.tokenExpired {
                refreshed = true
                credentials = try await credentialsAfterAgyRefresh(env, allowingPrompt: allowingPrompt, now: now)
            }
        }

        /// One data call with the agy-assisted retry on a 401 (at most once).
        func call(_ suffix: String) async throws -> Data {
            do {
                return try await env.post(suffix, credentials.accessToken)
            } catch AntigravityQuotaError.http(401) {
                invalidateCachedCredentials()
                guard !refreshed else { throw AntigravityQuotaError.http(401) }
                refreshed = true
                credentials = try await credentialsAfterAgyRefresh(env, allowingPrompt: allowingPrompt, now: now)
                do {
                    return try await env.post(suffix, credentials.accessToken)
                } catch AntigravityQuotaError.http(401) {
                    invalidateCachedCredentials()
                    throw AntigravityQuotaError.http(401)
                }
            }
        }

        // Primary: the quota summary (5-hour and weekly windows per model
        // group). Any failure or an empty answer falls back to the per-model
        // quota of fetchAvailableModels, which only shows the 5-hour bucket.
        var summaryData: Data?
        do {
            let data = try await call(":retrieveUserQuotaSummary")
            if !summaryWindows(fromSummary: data).isEmpty { summaryData = data }
        } catch {
            log.error("antigravity quota summary unavailable, using per-model quota")
        }
        let modelsData = summaryData == nil ? try await call(":fetchAvailableModels") : nil

        func parse(_ codeAssist: Data?) throws -> AntigravityQuota {
            if let summaryData {
                return try quota(
                    fromSummary: summaryData, codeAssist: codeAssist,
                    accountKey: credentials.accountKey, now: now
                )
            }
            return try quota(
                fromModels: modelsData ?? Data(), codeAssist: codeAssist,
                accountKey: credentials.accountKey, now: now
            )
        }

        let accountKey = credentials.accountKey
        let cachedPlan = planCache.withLock { entry -> (hit: Bool, plan: String?) in
            guard let entry,
                  entry.accountKey == accountKey,
                  now.timeIntervalSince(entry.fetchedAt) < planTTL else {
                return (false, nil)
            }
            return (true, entry.plan)
        }

        if cachedPlan.hit {
            var parsed = try parse(nil)
            parsed.planType = cachedPlan.plan
            return parsed
        }

        let codeAssistData = try? await env.post(":loadCodeAssist", credentials.accessToken)
        let parsed = try parse(codeAssistData)
        if codeAssistData != nil {
            planCache.withLock {
                $0 = (accountKey: accountKey, plan: parsed.planType, fetchedAt: now)
            }
        }
        return parsed
    }

    fileprivate static func postEmptyRPC(_ suffix: String, accessToken: String) async throws -> Data {
        guard let url = URL(string: baseURL.absoluteString + suffix) else {
            throw AntigravityQuotaError.decoding
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("antigravity/1.0", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data("{}".utf8)
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AntigravityQuotaError.http(-1) }
        guard http.statusCode == 200 else {
            log.error("antigravity \(suffix, privacy: .public) HTTP \(http.statusCode)")
            throw AntigravityQuotaError.http(http.statusCode)
        }
        return data
    }

    // MARK: - Quota summary parser

    /// `:retrieveUserQuotaSummary`: groups of models that share a 5-hour and a
    /// weekly limit. Groups come out Gemini first, then in response order;
    /// inside a group the short window comes first. A group whose buckets are
    /// all untouched (remaining fraction 1) is dropped so the card shows only
    /// real usage, unless every group is untouched, when the first one stays
    /// so the card is not empty. Unknown keys (e.g. `bankedResets`) are ignored.
    /// Labels fit the popover's narrow label column: one group uses Claude's
    /// raw labels ("5h", "weekly"); several prefix the group's first word
    /// ("Gemini 5h", "Claude Wk").
    static func summaryWindows(fromSummary data: Data) -> [QuotaWindow] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawGroups = root["groups"] as? [[String: Any]] else { return [] }

        struct Group { var name: String; var windows: [(kind: String?, window: QuotaWindow)]; var touched: Bool; var isGemini: Bool }
        var groups: [Group] = []
        for raw in rawGroups {
            let name = groupName(JSONValue.string(raw["displayName"]))
            var windows: [(kind: String?, window: QuotaWindow)] = []
            var touched = false
            for bucket in raw["buckets"] as? [[String: Any]] ?? [] {
                let reset = JSONValue.string(bucket["resetTime"]).flatMap(ISODate.parse)
                guard let remaining = JSONValue.number(bucket["remainingFraction"])
                    ?? (reset != nil ? 0.0 : nil) else { continue }
                let clamped = min(max(remaining, 0), 1)
                if clamped < 1 { touched = true }
                let kind = JSONValue.string(bucket["window"])
                windows.append((kind, QuotaWindow(
                    label: "",
                    usedPercent: (1 - clamped) * 100,
                    resetsAt: reset,
                    durationSeconds: kind.flatMap(windowSeconds)
                )))
            }
            guard !windows.isEmpty else { continue }
            windows.sort { ($0.window.durationSeconds ?? .infinity) < ($1.window.durationSeconds ?? .infinity) }
            groups.append(Group(name: name, windows: windows, touched: touched, isGemini: name.lowercased().contains("gemini")))
        }
        groups = groups.filter(\.isGemini) + groups.filter { !$0.isGemini }
        let touched = groups.filter(\.touched)
        let shown = touched.isEmpty ? Array(groups.prefix(1)) : touched
        let prefixed = shown.count > 1
        return shown.flatMap { group in
            group.windows.map { entry in
                var window = entry.window
                window.label = windowLabel(entry.kind, group: prefixed ? group.name : nil)
                return window
            }
        }
    }

    static func quota(
        fromSummary data: Data,
        codeAssist codeAssistData: Data?,
        accountKey: String?,
        now: Date = .now
    ) throws -> AntigravityQuota {
        let windows = summaryWindows(fromSummary: data)
        guard !windows.isEmpty else { throw AntigravityQuotaError.decoding }
        return AntigravityQuota(
            windows: windows,
            planType: codeAssistData.flatMap(planType(fromCodeAssist:)),
            fetchedAt: now,
            accountKey: accountKey
        )
    }

    /// "Gemini Models" -> "Gemini", "Claude and GPT models" -> "Claude & GPT".
    private static func groupName(_ displayName: String?) -> String {
        var name = displayName?.trimmingCharacters(in: .whitespaces) ?? ""
        for suffix in [" Models", " models"] where name.hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
        }
        name = name.replacingOccurrences(of: " and ", with: " & ")
        return name.isEmpty ? "Antigravity" : name
    }

    /// Alone: Claude's raw labels ("5h", "weekly"), which `LimitText` shows
    /// as "Session" / "Weekly". With a group: its first word plus the short
    /// window, "Gemini 5h" / "Claude Wk".
    private static func windowLabel(_ kind: String?, group: String?) -> String {
        let lower = kind?.lowercased() ?? ""
        guard let group else {
            switch lower {
            case "week": return "weekly"
            case "day": return "daily"
            case "": return "limit"
            default: return lower
            }
        }
        let short: String
        switch lower {
        case "weekly", "week": short = "Wk"
        case "daily", "day": short = "Day"
        default: short = lower.isEmpty ? "limit" : lower
        }
        let word = group.split(separator: " ").first.map(String.init) ?? group
        return "\(word) \(short)"
    }

    /// "5h" -> 18000, "weekly" -> 604800, "daily" -> 86400, "24h", "7d"; else nil.
    static func windowSeconds(_ kind: String) -> Double? {
        let lower = kind.lowercased()
        switch lower {
        case "weekly", "week": return 7 * 86400
        case "daily", "day": return 86400
        default: break
        }
        guard let unit = lower.last, let count = Double(lower.dropLast()), count > 0 else { return nil }
        switch unit {
        case "h": return count * 3600
        case "d": return count * 86400
        default: return nil
        }
    }

    // MARK: - Pure Parser

    private struct BucketKey: Hashable {
        var resetTime: String
        var remainingBasisPoints: Int
    }

    private struct BucketEntry {
        var modelKey: String
        var displayName: String?
        var resetDate: Date?
        var usedPercent: Double
    }

    static func quota(
        fromModels modelsData: Data,
        codeAssist codeAssistData: Data?,
        accountKey: String?,
        now: Date = .now
    ) throws -> AntigravityQuota {
        guard let root = try? JSONSerialization.jsonObject(with: modelsData) as? [String: Any],
              let models = root["models"] as? [String: Any] else {
            throw AntigravityQuotaError.decoding
        }

        var buckets: [BucketKey: [BucketEntry]] = [:]
        for (modelKey, rawValue) in models {
            guard let entry = rawValue as? [String: Any],
                  let quotaInfo = entry["quotaInfo"] as? [String: Any] else { continue }

            let resetTimeString = JSONValue.string(quotaInfo["resetTime"])
            let remaining = JSONValue.number(quotaInfo["remainingFraction"]) ?? (resetTimeString != nil ? 0.0 : nil)
            guard let remaining else { continue }
            if resetTimeString == nil && remaining >= 1.0 { continue }

            let clamped = min(max(remaining, 0), 1)
            let usedPercent = (1.0 - clamped) * 100.0
            let key = BucketKey(
                resetTime: resetTimeString ?? "",
                remainingBasisPoints: Int((clamped * 10_000).rounded())
            )
            let resetDate = resetTimeString.flatMap(ISODate.parse)
            let displayName = JSONValue.string(entry["displayName"])
            buckets[key, default: []].append(BucketEntry(
                modelKey: modelKey,
                displayName: displayName,
                resetDate: resetDate,
                usedPercent: usedPercent
            ))
        }

        let windows: [QuotaWindow] = buckets.values.compactMap { entries in
            guard let first = entries.first else { return nil }
            let label = bucketLabel(for: entries)
            return QuotaWindow(
                label: label,
                usedPercent: first.usedPercent,
                resetsAt: first.resetDate,
                durationSeconds: nil
            )
        }
        .sorted {
            $0.usedPercent == $1.usedPercent ? $0.label < $1.label : $0.usedPercent > $1.usedPercent
        }

        return AntigravityQuota(
            windows: windows,
            planType: codeAssistData.flatMap(planType(fromCodeAssist:)),
            fetchedAt: now,
            accountKey: accountKey
        )
    }

    private static func planType(fromCodeAssist data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let paidTier = object["paidTier"] as? [String: Any], let name = JSONValue.string(paidTier["name"]) {
            return name
        }
        if let currentTier = object["currentTier"] as? [String: Any], let name = JSONValue.string(currentTier["name"]) {
            return name
        }
        return nil
    }

    private static func bucketLabel(for entries: [BucketEntry]) -> String {
        let sorted = entries.sorted { $0.modelKey < $1.modelKey }
        let names = sorted.compactMap(\.displayName)
        if !names.isEmpty {
            let prefixWords = commonWordPrefix(names)
            if prefixWords.count >= 2 {
                return prefixWords.joined(separator: " ")
            }
            if prefixWords.count == 1, let word = prefixWords.first, !word.isEmpty {
                return word
            }
        }

        let haystack = sorted.map { ($0.displayName ?? $0.modelKey).lowercased() }
        if haystack.allSatisfy({ $0.contains("gemini") }) { return "Gemini" }
        if haystack.allSatisfy({ $0.contains("claude") }) { return "Claude" }
        if haystack.contains(where: { $0.contains("gemini") }) { return "Gemini" }
        if haystack.contains(where: { $0.contains("claude") }) { return "Claude" }

        return names.first ?? sorted.first?.modelKey ?? "Antigravity"
    }

    private static func commonWordPrefix(_ names: [String]) -> [String] {
        let tokenized = names.map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        guard let first = tokenized.first else { return [] }
        var prefix: [String] = []
        for index in first.indices {
            let word = first[index]
            if tokenized.allSatisfy({ $0.count > index && $0[index] == word }) {
                prefix.append(word)
            } else {
                break
            }
        }
        return prefix
    }
}
