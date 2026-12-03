import Foundation
import Observation

private actor UsageSnapshotCache {
    private let cacheURL: URL

    init(url: URL? = nil) {
        cacheURL = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Netra", isDirectory: true)
            .appendingPathComponent("snapshot.json")
    }

    func load() -> UsageSnapshot? {
        guard let data = try? Data(contentsOf: cacheURL) else { return nil }
        return try? JSONDecoder().decode(UsageSnapshot.self, from: data)
    }

    func save(_ snapshot: UsageSnapshot) {
        let directory = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }
}

@MainActor
@Observable
final class UsageStore {
    enum State: Equatable {
        case empty
        case refreshing
        case fresh
        case stale
        case failed(String)
    }

    private(set) var snapshot: UsageSnapshot?
    private(set) var state: State = .empty
    /// Live Claude limits are on, but macOS needs the user's consent before
    /// Netra may read Claude Code's Keychain item. Background refreshes never
    /// show that prompt; `authorizeClaudeKeychain()` does, once, on request.
    private(set) var claudeKeychainNeedsApproval = false
    private var claudeKeychainPromptRequested = false
    /// ccusage costs far from list price, from the latest refresh.
    private(set) var pricingFindings: [PricingAudit.Finding] = []
    /// Invoked (on the main actor) the moment a limit reset is detected, so the
    /// app can celebrate immediately — independent of whether the popover is
    /// open. Set by the composition root; nil in tests.
    var celebrationHandler: ((ResetCelebration) -> Void)?

    private let client = CCUsageClient()
    private let preferences: AppPreferences
    private let alerts: UsageAlertController
    private let cache: UsageSnapshotCache
    private let celebrations: ResetCelebrationStore
    private var refreshTask: Task<Void, Never>?
    private let staleAfter: TimeInterval = 60
    /// Cursor's dashboard API is undocumented and cookie-authenticated;
    /// three calls every minute invites throttling, so reuse a recent result.
    private let cursorQuotaMaxAge: TimeInterval = 5 * 60
    private let liveQuotaMaxAge: TimeInterval = 5 * 60
    /// The 5-hour block estimate reads every Claude Code log, so, like the
    /// other secondary readers, one reading serves a few minutes.
    private let blockMaxAge: TimeInterval = 5 * 60
    private var blockFetchedAt: Date?
    private var codexLiveAttemptedAt: Date?
    private var antigravityAttemptedAt: Date?
    private let cursorEventStore = CursorEventStore()
    private let ledger: UsageLedger
    private let feedFile: UsageFeedFile
    private let publisher: UsagePublisher
    /// Managed accounts, when multi-account switching is wired in. Limits are
    /// tagged with the signed-in account so one account's numbers are never
    /// shown as another's after a switch.
    private weak var accounts: AccountStore?
    /// Who each CLI was signed in as at the last refresh, and when that last
    /// changed — also when the change happened outside Netra (`/login`).
    private var lastIdentityKeys: [AccountProvider: String] = [:]
    private var identityChangedAt: [AccountProvider: Date] = [:]
    /// The feed from the latest successful refresh, for "Publish now".
    private var latestFeed: UsageFeed?
    /// Website publishing status for Settings (never contains the token).
    private(set) var publishState: UsagePublisherState?
    private(set) var isPublishing = false
    private(set) var websiteTokenSaved = false
    /// A Keychain save or clear that failed, in plain words.
    private(set) var websiteTokenError: String?

    /// The app's marketing version; "dev" for unbundled `swift run` builds.
    nonisolated static var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    init(
        preferences: AppPreferences = AppPreferences(),
        alerts: UsageAlertController? = nil,
        celebrations: ResetCelebrationStore = ResetCelebrationStore(),
        feedFile: UsageFeedFile = UsageFeedFile(),
        ledger: UsageLedger = UsageLedger(),
        publisher: UsagePublisher? = nil,
        accounts: AccountStore? = nil,
        snapshotCacheURL: URL? = nil,
        startsAutomatically: Bool = true
    ) {
        self.preferences = preferences
        self.cache = UsageSnapshotCache(url: snapshotCacheURL)
        self.feedFile = feedFile
        self.ledger = ledger
        self.accounts = accounts
        self.publisher = publisher ?? UsagePublisher(version: Self.appVersion)
        self.alerts = alerts ?? UsageAlertController()
        self.celebrations = celebrations
        guard startsAutomatically else { return }
        Task { [weak self] in
            guard let self else { return }
            if let cached = await cache.load() {
                // An upgrade from a version without the recorded history.
                await ledger.seedIfEmpty(from: cached.daily)
                if snapshot == nil {
                    snapshot = cached
                    if state != .refreshing {
                        state = .stale
                    }
                }
            }
            await refresh()
        }
        startSafetyTimer()
    }

    func refresh() async {
        guard refreshTask == nil else { return }
        state = .refreshing
        let task = Task {
            do {
                // Read the logs: everything on the first run, after a ccusage
                // upgrade and once a day; otherwise only the last few days.
                // The recorded history supplies every other day.
                let engine = await client.version()
                var scan = UsageScan.next(engine: engine, history: await ledger.current())
                var report = try await client.fetchReport(scan)
                // Models absent from ccusage's offline pricing table come back
                // costed $0, and Hermes' OpenAI sessions hit a mis-routed
                // price; pull real list pricing once and rescan everything,
                // so the corrected price reaches every day that still has logs.
                var overrideKeys = PricingAudit.hermesRoutingKeys(in: report)
                for model in PricingOverrides.unpricedModels(in: report) { overrideKeys[model] = model }
                if !overrideKeys.isEmpty, await PricingOverrides.ensure(keys: overrideKeys) {
                    scan = .complete
                    report = try await client.fetchReport(scan)
                }
                if scan.coversWholeMonths { auditPricing(of: report) }
                // Block and quota data are bonuses — their failure must not fail the refresh.
                // Keep the last observed values when a secondary reader fails;
                // a successful "no active block" result still clears that value.
                let previousSnapshot = snapshot
                // Who each CLI is signed in as, from its own files (no secrets).
                let live = await Task.detached {
                    (claude: ClaudeAccountSession.current().liveIdentity(),
                     codex: CodexAccountSession.current().liveIdentity())
                }.value
                let codexKey = live.codex?.key, claudeKey = live.claude?.key
                noteIdentities(claude: claudeKey, codex: codexKey)
                var block = previousSnapshot?.activeBlock
                if blockFetchedAt.map({ Date.now.timeIntervalSince($0) >= blockMaxAge }) ?? true {
                    do {
                        block = try await client.fetchActiveBlock()
                        blockFetchedAt = .now
                    } catch {
                        // Keep the last observed block and try again next refresh.
                    }
                }
                // Codex limits, best source first: the CLI's app server (live
                // from OpenAI, reused for a few minutes), then the newest
                // session-log snapshot, then the last observed value.
                // Attempts are spaced whether or not they succeed, so a Mac
                // without a signed-in Codex CLI never spawns it every tick.
                var codexQuota: CodexQuota?
                let liveDue = codexLiveAttemptedAt.map { Date.now.timeIntervalSince($0) >= liveQuotaMaxAge } ?? true
                // A previous reading is only reused for the same account.
                let previousCodex = previousSnapshot?.codexQuota.flatMap { Self.sameAccount($0.accountKey, codexKey) ? $0 : nil }
                if !liveDue, let previous = previousCodex, previous.source == .live {
                    codexQuota = previous
                } else {
                    var liveQuota: CodexQuota?
                    if liveDue {
                        codexLiveAttemptedAt = .now
                        liveQuota = await Task.detached { CodexLiveQuota.fetch() }.value
                        liveQuota?.accountKey = codexKey
                    }
                    if let liveQuota {
                        codexQuota = liveQuota
                    } else {
                        // Keep the newest observation: an earlier live read
                        // outranks an older session-log snapshot. Logs carry
                        // no account, so one written before Netra's last
                        // switch belongs to the previous account.
                        var logged = await Task.detached { CodexQuotaReader.read() }.value
                        let switched = [accounts?.roster.lastSwitch(.codex), identityChangedAt[.codex]]
                            .compactMap { $0 }.max()
                        if let switched, (logged?.observedAt ?? .distantPast) < switched {
                            logged = nil
                        }
                        logged?.accountKey = codexKey
                        codexQuota = [logged, previousCodex].compactMap { $0 }
                            .max { ($0.observedAt ?? .distantPast) < ($1.observedAt ?? .distantPast) }
                    }
                }
                if codexQuota == nil, let record = accounts?.lastKnownLimits(for: live.codex) {
                    codexQuota = CodexQuota(
                        windows: record.windows, planType: live.codex?.plan, observedAt: record.observedAt,
                        source: .lastSeen, accountKey: codexKey
                    )
                }
                // Real Claude limits, best source first:
                // 1. Live OAuth fetch — opt-in, because reading Claude Code's
                //    Keychain item needs macOS consent. Only a user action may
                //    show that prompt; timer refreshes read silently.
                // 2. Claude Code's own cached server response in ~/.claude.json
                //    — real Anthropic percentages, no Keychain, no network.
                // 3. The last observed quota (original fetchedAt preserved, so
                //    the UI shows honest freshness).
                var claudeQuota: ClaudeQuota?
                if preferences.claudeQuotaEnabled {
                    let allowingPrompt = claudeKeychainPromptRequested
                    claudeKeychainPromptRequested = false
                    do {
                        claudeQuota = try await ClaudeQuotaFetcher.fetch(allowingPrompt: allowingPrompt)
                        claudeKeychainNeedsApproval = false
                    } catch ClaudeQuotaError.keychainNeedsApproval {
                        claudeKeychainNeedsApproval = true
                    } catch {
                        // Network or token trouble is not a Keychain problem;
                        // leave the approval state as last observed.
                    }
                } else {
                    claudeKeychainNeedsApproval = false
                }
                if claudeQuota == nil {
                    claudeQuota = await Task.detached { ClaudeCachedQuotaReader.read() }.value
                }
                claudeQuota?.accountKey = claudeKey
                // Keep whichever observation is newest — an earlier live fetch
                // can outrank a stale Claude Code cache — for the same account.
                if let previous = previousSnapshot?.claudeQuota, Self.sameAccount(previous.accountKey, claudeKey),
                   previous.fetchedAt > (claudeQuota?.fetchedAt ?? .distantPast) {
                    claudeQuota = previous
                }
                if claudeQuota == nil, let record = accounts?.lastKnownLimits(for: live.claude) {
                    claudeQuota = ClaudeQuota(
                        windows: record.windows, subscriptionType: live.claude?.plan,
                        fetchedAt: record.observedAt, source: .lastSeen, accountKey: claudeKey
                    )
                }
                // Cursor usage is opt-in: it reads Cursor's saved login and
                // queries Cursor's undocumented dashboard API. Quota failure
                // keeps the last observed value; event-history failure keeps
                // the persisted history.
                var cursorQuota: CursorQuota?
                var cursorEvents: [CursorUsageEvent] = []
                if preferences.cursorUsageEnabled {
                    if let previous = previousSnapshot?.cursorQuota,
                       Date.now.timeIntervalSince(previous.fetchedAt) < cursorQuotaMaxAge {
                        cursorQuota = previous
                    } else {
                        cursorQuota = (try? await CursorUsageFetcher.fetch())
                            ?? previousSnapshot?.cursorQuota
                    }
                    let cookie = await Task.detached { CursorUsageFetcher.sessionCookie() }.value
                    cursorEvents = await cursorEventStore.refreshed { since, until in
                        guard let cookie else { throw CursorUsageFetcher.CursorUsageError.noCredentials }
                        return try await CursorUsageEventsFetcher.fetch(cookie: cookie, since: since, until: until)
                    }
                }
                let antigravityQuota = await fetchAntigravityQuota(previous: previousSnapshot?.antigravityQuota)
                let days = await ledger.record(
                    report, cursorEvents: cursorEvents, complete: scan == .complete, engine: engine
                )
                // Summing the history into weeks and months is not main-actor work.
                let fresh = await Task.detached {
                    UsageSnapshot(fetchedAt: .now, daily: days,
                                  activeBlock: block, codexQuota: codexQuota,
                                  claudeQuota: claudeQuota, cursorQuota: cursorQuota,
                                  antigravityQuota: antigravityQuota)
                }.value
                snapshot = fresh
                state = .fresh
                await cache.save(fresh)
                exportFeed(from: fresh)
                detectResetCelebration(in: fresh)
                if let accounts {
                    Task { await accounts.didRefresh(fresh) }
                }
                let alertConfiguration = preferences.alertConfiguration
                Task {
                    await alerts.processFreshSnapshot(
                        fresh,
                        configuration: alertConfiguration
                    )
                }
            } catch {
                // A failed refresh never overwrites a good snapshot.
                state = snapshot == nil ? .failed(error.localizedDescription) : .stale
            }
        }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    // MARK: History files

    /// Writes a copy of the recorded usage history to `url`.
    func exportHistory(to url: URL) async throws {
        try await ledger.export(to: url)
    }

    /// Merges a history file into the recorded history and, when a day
    /// changed, shows the new totals at once. The snapshot is rebuilt from
    /// the recorded days without scanning any logs; its freshness, limits
    /// and block stay as they were, and no alert or celebration fires.
    func importHistory(from url: URL) async throws -> UsageHistory.ImportSummary {
        // A refresh that already read the history would otherwise publish
        // the pre-import totals after this rebuild.
        await refreshTask?.value
        let (summary, days) = try await ledger.importHistory(from: url)
        guard summary.changedAnything, let current = snapshot else { return summary }
        let rebuilt = await Task.detached { current.replacingDays(days) }.value
        snapshot = rebuilt
        await cache.save(rebuilt)
        return summary
    }

    /// Writes the public usage feed for a successful snapshot and, when
    /// website publishing is on, offers it to the publisher (which applies
    /// its own throttling). Runs beside the refresh and never blocks or
    /// fails it; only successful refreshes reach here, so a failure never
    /// replaces the last good feed.
    private func exportFeed(from snapshot: UsageSnapshot) {
        let version = Self.appVersion
        Task { [feedFile] in
            let feed = await feedFile.write(snapshot, version: version)
            latestFeed = feed
            guard preferences.websitePublishEnabled, !isPublishing else { return }
            await publish(feed, force: false)
        }
    }

    private func publish(_ feed: UsageFeed, force: Bool) async {
        isPublishing = true
        await publisher.publish(feed, to: preferences.websiteEndpointURL, force: force)
        publishState = await publisher.state
        isPublishing = false
    }

    /// The user's "Publish now": sends the latest feed right away, bypassing
    /// the interval and backoff; may show a Keychain prompt.
    func publishNow() async {
        guard !isPublishing else { return }
        var feed = latestFeed
        if feed == nil, let snapshot {
            // Launched from the cached snapshot, before the first refresh.
            feed = await feedFile.write(snapshot, version: Self.appVersion)
            latestFeed = feed
        }
        guard let feed else { return }
        await publish(feed, force: true)
    }

    /// Enabled flag or endpoint changed: clear any stop or backoff.
    func websiteSettingsChanged() async {
        await publisher.settingsChanged()
        publishState = await publisher.state
    }

    /// Stores the token in Netra's own Keychain item (off the main actor).
    func saveWebsiteToken(_ token: String) async {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let saved = await Task.detached { (try? UsagePublishToken.save(trimmed)) != nil }.value
        websiteTokenError = saved ? nil : "Couldn't save the token to the Keychain."
        await websiteSettingsChanged()
        await loadWebsiteStatus()
        if saved, preferences.websitePublishEnabled { await publishNow() }
    }

    func clearWebsiteToken() async {
        let cleared = await Task.detached { (try? UsagePublishToken.delete()) != nil }.value
        websiteTokenError = cleared ? nil : "Couldn't remove the token from the Keychain."
        await websiteSettingsChanged()
        await loadWebsiteStatus()
    }

    /// Refreshes the Settings status line without reading the secret.
    func loadWebsiteStatus() async {
        websiteTokenSaved = await Task.detached { UsagePublishToken.exists() }.value
        publishState = await publisher.state
    }

    /// Detects a limit reset and celebrates it immediately. Seeding is silent
    /// (a window is never celebrated the first time it is seen), and each
    /// rollover fires once thanks to the persisted acknowledged boundaries.
    private func detectResetCelebration(in snapshot: UsageSnapshot) {
        let (celebration, acknowledged) = ResetCelebrationDetector.evaluate(
            windows: snapshot.celebratableWindows(),
            acknowledged: celebrations.acknowledged()
        )
        celebrations.setAcknowledged(acknowledged)
        guard let celebration else { return }
        celebrationHandler?(celebration)
    }

    /// Flags model-months whose cost is far from tokens × list price. Runs
    /// beside the refresh and never blocks or fails it; findings are logged
    /// once when they change.
    private func auditPricing(of report: CCUnifiedReport) {
        Task { [weak self] in
            let prices = await PricingAudit.referencePrices(for: report)
            let findings = PricingAudit.findings(in: report, prices: prices)
            guard let self, findings != pricingFindings else { return }
            PricingAudit.log(findings)
            pricingFindings = findings
        }
    }

    /// The user asked for live Claude limits: refresh with the Keychain
    /// prompt allowed, so macOS can ask for consent this one time.
    func authorizeClaudeKeychain() async {
        await refreshTask?.value
        claudeKeychainPromptRequested = true
        await refresh()
    }

    /// The user turned Antigravity limits on: run agy now rather than when
    /// the last attempt's spacing runs out.
    func refreshAntigravityQuota() async {
        await refreshTask?.value
        antigravityAttemptedAt = nil
        await refresh()
    }

    /// A reading saved before readings were tagged (nil) is taken as the
    /// current account's, once; a tagged one must match.
    private static func sameAccount(_ reading: String?, _ live: String?) -> Bool {
        reading == nil || reading == live
    }

    private func fetchAntigravityQuota(previous: AntigravityQuota?) async -> AntigravityQuota? {
        guard preferences.antigravityQuotaEnabled else { return nil }
        // Attempts are spaced whether or not they succeed, so a signed-out
        // or hung agy is not re-run (up to its timeout) on every refresh.
        if let attempted = antigravityAttemptedAt,
           Date.now.timeIntervalSince(attempted) < liveQuotaMaxAge {
            return previous
        }
        antigravityAttemptedAt = .now
        do {
            return try await AntigravityQuotaFetcher.fetch()
        } catch {
            return previous
        }
    }

    /// Notices a sign-in change made anywhere (Netra, `/login`, another
    /// switcher) and drops what belonged to the previous account: the cached
    /// Claude token and the spacing of live Codex reads.
    private func noteIdentities(claude: String?, codex: String?) {
        for (provider, key) in [(AccountProvider.claude, claude), (.codex, codex)] {
            defer { lastIdentityKeys[provider] = key }
            guard let previous = lastIdentityKeys[provider], previous != key else { continue }
            identityChangedAt[provider] = .now
            switch provider {
            case .claude: ClaudeQuotaFetcher.invalidateCachedCredentials()
            case .codex: codexLiveAttemptedAt = nil
            }
        }
    }

    /// Netra just switched `provider`'s account: forget the previous
    /// account's cached reads and refresh now instead of waiting for the timer.
    func accountDidSwitch(_ provider: AccountProvider) async {
        await refreshTask?.value
        if provider == .codex { codexLiveAttemptedAt = nil }
        await refresh()
    }

    /// Called when the popover opens: refresh only if the data has gone stale.
    func refreshIfStale() {
        guard let snapshot else {
            Task { await refresh() }
            return
        }
        if Date.now.timeIntervalSince(snapshot.fetchedAt) > staleAfter {
            Task { await refresh() }
        }
    }

    private func startSafetyTimer() {
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                await self?.refresh()
            }
        }
    }

}
