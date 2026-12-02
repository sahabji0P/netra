# Netra Agent Guide

## Project intent

Netra is a native macOS 14+ menu-bar app that gives a glanceable view of
coding-agent usage, estimated cost, provider limits, and keep-awake controls.
It is a Swift 6 executable package, not an iOS app or a reusable framework.

The user defines the product goal and scope. The agent is responsible for
understanding the Swift implementation, choosing sound technical details, and
explaining Swift or macOS concepts in plain language when they affect a
decision. Do not expect the user to supply framework-level implementation
instructions.

## Repository map

- `Package.swift` defines one executable target, `Netra`, and one XCTest target,
  `NetraTests`. The deployment floor is macOS 14.
- `Sources/Netra/NetraApp.swift` is the composition root and `MenuBarExtra`
  entry point.
- `Sources/Netra/MenuView.swift` owns the popover's main state and layout.
  `UsageChartView.swift` and `LimitsViews.swift` extend that view with focused
  UI sections; `AgentPalette.swift` centralizes provider presentation.
- `Sources/Netra/UsageStore.swift` is the `@MainActor` observable snapshot state
  machine. It coordinates refreshes, last-success fallback, and persistence.
- `Sources/Netra/CCUsageClient.swift` is an actor that serializes execution of
  the pinned `ccusage-bin` sidecar. It is the primary usage-data boundary.
- `Sources/Netra/Models.swift` contains external ccusage DTOs and the normalized,
  persisted domain models consumed by the UI.
- `Sources/Netra/UsageLedger.swift` is the recorded usage history: per-day,
  per-agent totals in `usage-history.json` that outlive the agents' session
  logs. `UsageHistory` holds the rule for what a new reading may change,
  `UsageScan` decides whether a refresh reads all logs or only recent days,
  and the `UsageLedger` actor persists it. Every snapshot is built from it.
- `ClaudeQuotaFetcher.swift`, `ClaudeCachedQuotaReader.swift`,
  `CodexQuotaReader.swift`, `CursorUsageFetcher.swift`,
  `CursorUsageEvents.swift`, `AntigravityDataDirs.swift`,
  `AntigravityQuotaFetcher.swift`, and `PricingOverrides.swift` adapt secondary or
  unstable external contracts. Codex limits come live from `codex app-server`
  (`account/rateLimits/read`) with session rollouts as the fallback. Cursor
  limits, cycle totals, and per-event history come from Cursor's undocumented
  dashboard API; events are synced incrementally into Netra's app-support
  folder. Antigravity log discovery combines `ccusage`'s default paths with T3
  Code's `antigravity-acp` directories via `ANTIGRAVITY_DATA_DIR`, and
  `AntigravityQuotaFetcher` reads the Keychain item with service `gemini` and
  account `antigravity` (`QuietSecurityRead`), and queries Google's Cloud Code
  internal API with it (`:retrieveUserQuotaSummary` gives each model group's 5-hour and weekly windows, with `:fetchAvailableModels` as the fallback). When the token is expired it runs the agy CLI's own
  `models` command (throttled to once per 10 minutes) so agy refreshes it. `JSONValue.swift` holds the shared
  lenient JSON/ISO-date readers.
- `LimitSummary.swift` normalizes every provider's limit windows (and the
  pace/reset text rules) for both the popover and the menu-bar icon.
- Multi-account switching for Claude Code and Codex lives in the `Account*`
  files: `AccountModels.swift` (roster and identities, no secrets),
  `AccountVault.swift` (Netra's own Keychain items via `/usr/bin/security`,
  `QuietSecurityRead`, plus the small `ProcessRunner`),
  `ClaudeAccountSession.swift` and `CodexAccountSession.swift` (each CLI's live
  sign-in, locks, and swap), `AccountSwitcher.swift` (the serialized actor that
  performs captures, switches, sign-ins, and parked-limit reads), and
  `AccountStore.swift` (the `@MainActor` facade the UI observes).
  `AccountsViews.swift` is the popover's switcher; the Accounts page is in
  the GPUI window (`rust/crates/netra-dashboard/src/pages/accounts.rs`).
- `AwakeController.swift`, `LaunchAtLogin.swift`, and `UpdateChecker.swift` wrap
  macOS or distribution services.
- `Tests/NetraTests/` contains XCTest contract tests and captured fixtures for
  external formats. `fixtures/` at the root contains exploratory captures and
  benchmark notes rather than test resources.
- `run.sh` builds, signs, and restarts a development build. `scripts/` assembles
  and publishes the distributable app, and holds the ccusage version check
  and the git hook that runs it. `packaging/` contains shipped assets.
- `rust/` is a Cargo workspace that holds Netra's main window:
  `netra-core` (no UI or macOS API) reads `usage-history.json`,
  `snapshot.json` and `dashboard-state.json` and ports the aggregation,
  limit, palette, and format rules; `netra-dashboard` is the GPUI app over
  it (Usage, Subscriptions, Accounts, and the settings pages).
  `scripts/build-app.sh` nests it in `Netra.app` as
  `Contents/Helpers/Netra Dashboard.app`. Swift stays the source of truth
  and the only writer. There is no SwiftUI dashboard any more: the Swift app
  is the menu bar, popover, island, and engine. See `rust/README.md`.
- `docs/dashboard-bridge.md` is the contract between the two processes:
  the state file the Swift app writes for the window, the command files the
  window drops for the Swift app, and the menu-bar label model.
- `scripts/make-icon.swift` draws the app icon; `scripts/make-icon.sh`
  regenerates `packaging/AppIcon.icns` from it.

## Architecture and implementation rules

- Keep SwiftUI-facing mutable state on `@MainActor`. Do not move blocking file,
  process, Keychain, or network work onto the main actor.
- Preserve actor isolation in `CCUsageClient`: process execution is serialized,
  both output pipes are drained concurrently, and the timeout must remain able
  to run while the child process is active.
- Treat the unified ccusage report as the primary refresh. Quota, block, update,
  and pricing enrichment are secondary: their failure must degrade gracefully
  and must not erase a valid usage snapshot.
- A failed refresh must never overwrite the last successful snapshot. Preserve
  freshness provenance (`fetchedAt`, observed timestamps, and stale UI labels)
  across fallbacks.
- The usage history is the only copy of usage whose logs are gone. A reading
  may raise or reprice a recorded day, never lower it or drop it; an
  unreadable history file is set aside, never overwritten. Days, weeks, and
  months shown anywhere are sums of the recorded days, not ccusage's own
  weekly or monthly sections, so a recent-days scan cannot shrink them.
- Keep transport DTOs separate from normalized UI/persistence models. When an
  external JSON or JSONL shape changes, update the adapter and add or update a
  captured fixture plus a contract test.
- Never log, fixture, or expose real OAuth tokens, Keychain payloads, personal
  session contents, or other secrets, and never write them to Netra's files.
  The one approved exception is the account vault: sign-ins of Claude Code and
  Codex accounts the user chose to manage are stored only in the macOS Keychain
  under Netra's own service (`AccountVault`), so a parked account can be
  switched back in. Test credentials must be unmistakably synthetic.
- Account switching keeps ONE shared configuration (MCP servers and their
  logins, settings, plugins, skills, projects, history) and swaps only the
  account-owned identity. Rules, verified against Claude Code 2.1.284 and Codex
  0.158 (see the research notes in the switcher files):
  - Never run `claude auth logout`, `/logout`, or `codex logout`: they revoke
    tokens server-side, and Claude's deletes the whole Keychain item including
    every MCP login. Add accounts by signing in under a private temporary
    `CLAUDE_CONFIG_DIR` / `CODEX_HOME`, importing, and deleting the temp copy.
  - Claude: replace only the account-owned keys of the `Claude Code-credentials`
    item (`claudeAiOauth`, `organizationUuid`, `trustedDeviceToken`,
    `designOauth`); keep everything else, such as `mcpOAuth` and
    `pluginSecrets`. In `~/.claude.json` set `oauthAccount` and remove Claude's
    own logout-list caches; never write a whole saved config back, and refuse to
    write over a file that does not parse. Hold Claude's lock directories
    (`.oauth_refresh.lock`, `~/.claude.lock`, `~/.claude.json.lock`) for the
    whole mutation, with no network work while they are held.
  - Write Keychain items through `/usr/bin/security` exactly as Claude Code
    does: the payload hex-encoded on a `security -i` stdin line when it fits
    Claude Code's 4032-byte limit, argv otherwise. Never write them through
    Security.framework (a framework write re-stamps the item's partition list
    and locks Claude Code out of its own sign-in).
  - Always capture the live sign-in into the vault immediately before switching
    away, and never install a vault copy over the account that is already live:
    refresh tokens rotate, and a stale copy is a dead sign-in.
  - Netra never calls Anthropic's OAuth token endpoint or Google's OAuth token
    endpoint (for Antigravity). Parked Claude accounts show their last known
    limits (a still-valid access token may be used for the usage endpoint only).
    An expired Antigravity token is refreshed only by running the agy CLI's own
    `models` command (at most once per 10 minutes, 20 second timeout, output
    discarded) and re-reading the Keychain; if agy is missing or still signed
    out, the fetch fails cleanly. Parked Codex
    accounts may be read by running the
    Codex CLI's own `codex app-server` in a private temporary `CODEX_HOME`;
    tokens it rotates go straight back into the vault.
  - Codex: `~/.codex/auth.json` is the whole identity. Write it with a temp file
    and `rename`, verify `tokens.account_id` afterwards, and restart the shared
    `codex app-server daemon` only when `daemon version` says it is running.
  - No automatic account rotation to get around limits.
- The GPUI window never writes Netra's data, preferences, or sign-ins, and
  no secret crosses the bridge. It asks through `commands/` and the Swift
  app validates and executes; text that could be a secret (a token) is typed
  into a prompt the Swift app shows. A change to either side of the bridge
  updates `docs/dashboard-bridge.md`, the Swift tests, and the Rust fixture
  (`rust/crates/netra-core/tests/fixtures/dashboard-state.json`) together.
- Keep `ccusage-bin` pinned and offline-first. Do not replace or upgrade the
  binary, change its license bundle, or alter pricing provenance without
  explicit approval and contract verification.
- Maintain the compact, glanceable menu-bar UI. Provider colors and display
  names belong in `AgentPalette`; avoid duplicating them in individual views.
- Prefer focused extensions or small types when a view or adapter gains a
  distinct responsibility. Do not perform unrelated repository-wide cleanup.
- Do not add a dependency when Foundation, SwiftUI, Charts, Observation, or a
  small local implementation already covers the need. Ask before adding any
  production dependency.
- User-facing behavior, installation steps, or release behavior changes require
  a matching `README.md` update.

## Working method

1. Inspect the relevant caller, state owner, adapter, and tests before editing.
2. State the behavioral contract being changed and identify failure/fallback
   behavior. Do not infer an external provider schema from a type name alone.
3. Make the smallest coherent change and preserve unrelated working-tree edits.
4. Add regression coverage for parsing, mapping, persistence, or state-machine
   behavior. Prefer fixtures over live provider, Keychain, or session data.
5. Run validation proportional to the change and report exactly what ran and
   what could not be verified.

Tests that need `UserDefaults` use a fixed suite name (`NetraTests.<Name>`),
cleared before and after use. A unique name per run leaves an empty plist in
`~/Library/Preferences` every time, because clearing a suite does not delete
its file.

Do not tag, release, push, modify the Homebrew tap, or commit changes unless the
user explicitly asks for that action. The release scripts mutate external state
and are not ordinary validation commands.

## Build and validation

Run commands from the repository root.

- `swift build` — compile the debug executable.
- `swift test` — run the full XCTest suite; required for source or test changes.
- `swift test --filter ContractTests` — focused external-contract tests.
- `swift test --filter PricingOverridesTests` — focused pricing tests.
- `zsh -n run.sh scripts/*.sh scripts/git-hooks/pre-push` — syntax-check shell
  scripts after editing them.
- `scripts/check-ccusage.sh` — fail when `ccusage-bin` is behind the latest
  ccusage on npm. The `pre-push` hook (`git config core.hooksPath
  scripts/git-hooks`) runs it for pushes to `master`; `release.sh` runs it too.
- `cd rust && cargo test --workspace && cargo clippy --workspace --all-targets`
  — the Rust core and GPUI dashboard, after editing `rust/`.
- `git diff --check` — check every change for whitespace errors.
- `NETRA_RENDER_DIR=/tmp/netra-previews swift test --filter AccountsRenderPreview`
  — render the popover's account switcher with
  synthetic accounts. `NETRA_ACCOUNTS_LIVE=1 swift test --filter
  AccountsLiveProbe` probes the real `security` tool on a throwaway item and
  reads (never writes) the live sign-ins. No test may write Claude Code's or
  Codex's real sign-in; switching tests use temp homes and in-memory stores.
- `./run.sh` — build, sign, and restart the live menu-bar app. Use it only when
  interactive UI verification is appropriate; it terminates any running Netra
  development process.
- `scripts/build-app.sh <version>` — verify app-bundle assembly only when
  packaging changed. It rewrites `dist/Netra.app` and performs code signing.

For a SwiftUI change, `swift build` proves compilation, not visual correctness.
Inspect the running popover when possible and explicitly say if visual QA was
not completed. Never use `scripts/release.sh` as a test.

## Commit message contract

When the user asks for a commit, use Conventional Commits and make the message
record both the completed task and its engineering rationale:

```text
<type>(<optional-scope>): <task or outcome>

<what changed, when the subject alone is not enough>
Why: <reason, constraint, or tradeoff that explains the chosen change>

Tests: <validation actually run, or "not run" with a reason>
```

Rules:

- Use `feat`, `fix`, `refactor`, `test`, `docs`, `build`, `perf`, or `chore`.
- Write the subject as a concrete, imperative outcome, for example
  `feat(usage): capture usage from additional coding agents`.
- Keep the subject to 72 characters when practical, with no trailing period.
- The body is required for every non-trivial commit. Explain the reviewable
  rationale and important tradeoffs, not a step-by-step internal thought
  process. A reader should understand why this implementation exists.
- Include only tests that actually ran. Never fabricate an issue reference,
  motivation, result, co-author, or validation claim.
- Keep one logical task per commit. If a change needs two unrelated subjects or
  two unrelated reasons, split it before committing.
- Use `BREAKING CHANGE: <impact and migration>` as a footer when applicable.

Examples:

```text
feat(usage): capture usage from additional coding agents

Add provider-specific adapters and normalize their totals into UsageSnapshot.
Why: keeping provider parsing outside the view preserves fallback behavior and
makes unstable log formats independently testable.

Tests: swift test
```

```text
fix(pricing): backfill models missing from the offline price table

Fetch and persist a targeted override before rescanning the unified report.
Why: online scans are too slow for the refresh loop, while accepting zero-cost
rows silently corrupts every aggregate shown to the user.

Tests: swift test --filter PricingOverridesTests
```
