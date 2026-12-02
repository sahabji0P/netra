# Netra (नेत्र — "the eye")

macOS menu-bar app: a glanceable view of coding-agent token usage and estimated
cost across Claude Code, Codex, OpenCode, Gemini CLI, Copilot CLI, Pi, and
every other agent ccusage detects — plus provider limits and agent-aware
keep-awake.

**Requires:** Apple Silicon Mac, macOS 14 (Sonoma) or newer.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/sahabji0P/netra/master/install.sh | sh
```

The [installer](install.sh) checks that the Mac is supported (Apple Silicon,
macOS 14 or newer), downloads the latest release from GitHub, verifies its
SHA-256 against the checksum published with the release, quits a running
Netra, installs `Netra.app` into `/Applications` (or `~/Applications` when
`/Applications` isn't writable — it never uses `sudo`), and opens it. To
install a specific release, put `NETRA_VERSION=1.5.0` before `sh`. Feel free
to read the script before piping it to a shell.

**Why there's no "unidentified developer" prompt.** Netra isn't notarized by
Apple yet (that needs a paid Apple Developer membership). Gatekeeper only
checks files that carry the `com.apple.quarantine` flag, which browsers, Mail,
AirDrop, and Homebrew casks add to what they download. `curl` doesn't add it,
so the installed app opens without a dialog or "Open Anyway". The app is still
code-signed, and the installer refuses a download whose checksum or signature
doesn't verify — but the checksum comes from the same GitHub release as the
app, so you are trusting this repository's releases, as with any download.

### Homebrew (alternative)

```sh
brew tap sahabji0P/tap
brew trust sahabji0p/tap        # Homebrew 6+ asks once per third-party tap
brew install --cask netra
xattr -dr com.apple.quarantine /Applications/Netra.app   # until the app is notarized
open -a Netra
```

Run the `xattr` line **before** the first launch — Homebrew quarantines the
app on download. If a "Netra is damaged" dialog ever appears, click
**Cancel**, never "Move to Trash". To move from Homebrew to the installer, run
`brew uninstall --cask netra` first; otherwise the next `brew upgrade` replaces
the app and quarantines it again.

Look for the eye icon in your menu bar. Netra reads your local agent session
logs (`~/.claude`, `~/.codex`, …), so stats appear once you've run an agent at
least once on this machine. Click the usage summary or **Open Usage** for the
full dashboard; **Settings** opens in that same window.

The popover leads with your **subscription limits** — one section per
provider with one line per window: its bar, how much is used, and when it
resets. A pace line appears under a window only when it needs attention (the
limit is reached, or you would run out before the reset). Below that is the
period's API-equivalent cost and activity chart, then a single row of actions
(Keep Awake, dashboard, Settings, refresh, Lock & Sleep, quit).

Hover a provider's subscription card in the popover (Claude, Codex, Cursor)
and a side panel slides out beside it with that provider's cost for today,
this week, and this month, its token mix, and a per-model split (tokens and
cost) for the selected period; it hides when the pointer leaves. Clicking the
card toggles it.

The main window is its own app (built with GPUI) that opens from the popover
and shows in the Dock while it is open; closing it leaves Netra running in
the menu bar. Its sidebar has three overview pages and five settings pages.
**Usage** shows headline numbers with the change against the previous equal
period and sparklines, the stacked activity chart, each provider's share
(click one to filter), token composition, a model table, and a calendar of
the last 30 weeks shaded by cost. **Subscriptions** shows every provider's
limit windows, resets, pace, and provider-specific detail (Codex banked
resets, Claude extra usage). **Accounts** lists the Claude Code and Codex
accounts you manage, with each parked account's last-seen limits and a
switch button. These pages always cover **every** provider found in your logs.
Settings are grouped into **Menu Bar**, **Limits**, **Providers**,
**Notifications**, and **General** (which includes exporting and importing
your history, and the opt-in **Website** publishing described below). The
menu-bar popover is the curated view: **Providers** lets you toggle which
providers appear there (hidden providers are removed from the popover's
totals too, so its numbers stay consistent).

The window only displays and asks: every change is carried out by the
menu-bar app, which must be running for Settings and Accounts to work. A
nickname, the website endpoint, and its token are typed into a prompt the
menu-bar app shows.

**Limits** personalizes the limit cards, with a live preview: bars that show
used or remaining, countdown or date-and-time resets, the pace line, and the
order of provider cards.

**Menu Bar** builds the menu-bar label from parts, with a live preview on a
light and a dark menu bar:

- **Icon**: Netra's eye, two limit bars (short window and weekly), a gauge
  ring, or none.
- **Shows**: any of today's cost, today's tokens, this week's or month's
  cost, the tightest limit, the session or weekly limit, and the time to a
  reset, in the order you choose. The time to reset counts down to the limit
  item before it (the tightest window when none comes before it). The page
  previews the label and shows, row by row, what each item adds right now or
  why it adds nothing (for example, the provider closest to a limit has no
  session window).
- **Style**: plain text, a filled pill, or an outlined pill.
- **Color**: follow the menu bar, the provider's color, or green, amber, and
  red as a limit fills.
- **Limit source**: whichever provider is closest to a limit, or one you pick.
- **Compact**: smaller text for a crowded menu bar.

The limit percent follows the Limits page's used-or-left choice. A dot still
marks Keep Awake. The same page picks which popover sections
show and the period the popover opens on. The label you had before this
version carries over. One difference: if you used the highest-usage percent
together with bars that show what is left, the percent now also reads as
percent left.

**Claude** and **Codex** limits appear whenever a limit source is available.
If Claude was used this week but no limit source is available (Claude Code
hasn't cached limits on that Mac — older versions and API-key sign-ins don't
— or its cache is stale), the popover shows a Claude card saying why, with a
one-click **Use live limits from Anthropic** button. Netra looks for Claude
Code's cache in `$CLAUDE_CONFIG_DIR/.claude.json`, `~/.claude.json`, and
`~/.claude/.claude.json`, using the freshest.
Codex limits are live: Netra asks the Codex CLI's own app server
(`codex app-server`, `account/rateLimits/read`) — the CLI handles its login
and asks OpenAI directly, so the numbers are current even when no Codex
session ran recently (session logs go stale across resets, including redeemed
reset credits). Banked resets — Codex's free "Full reset (Weekly + 5 hr)"
credits — are shown with their count and each one's time to expiry in the
popover and on the Subscriptions page. Claude has no banked resets;
its card shows the status of your extra-usage credits instead (on with
spend vs cap, off, or used up). If
the CLI isn't installed or doesn't answer, Netra falls back to the newest
`rate_limits` snapshot in `~/.codex/sessions`. **Cursor** is opt-in. Turn on **Cursor usage** in Settings and
Netra uses the login Cursor already saved on this Mac to read, from Cursor's
own dashboard API:

- Limits: included / API / Auto / on-demand windows (checked at most every
  5 minutes). Grok Bot's weekly allowance gets its own **Grok Bot** card in
  the popover, Subscriptions, and the notch island, which you can reorder and
  hide on its own. It appears only when your plan includes Grok Bot.
- Per-request usage history (`get-filtered-usage-events`) — every Cursor
  surface (editor, CLI, background agents, Grok Bot) on every machine. It is
  backfilled once for the last 190 days, then synced incrementally every
  15 minutes, and kept in
  `~/Library/Application Support/Netra/cursor-events.json` (older days stay
  in Netra's usage history, below). Each request's
  cost is Cursor's own API-rate price for it, the same basis as the estimates
  for other agents, so Cursor sits in the day / week / month totals and charts.
  Grok Bot requests appear as their own **Cursor Grok Bot** line, so the
  Cursor line matches Cursor's own cycle figure (which excludes Grok Bot).
- The current cycle's tokens per model. The cycle dollar figure is usage
  priced at API rates — what your plan's included and bonus usage covers —
  not what you are billed; actual extra billing is the on-demand amount. That
  cycle figure excludes Grok Bot, which has its own weekly allowance.

The login is sent only to cursor.com; those dashboard endpoints are
undocumented and can change without notice. A rejected login backs off for
six hours; a failed sync keeps the last history. Turning the setting off
means Netra reads nothing from Cursor.

**Antigravity** usage from the `agy` CLI and T3 Code (`antigravity-acp`
conversations under `~/.t3/userdata/providers/antigravity` or `$T3CODE_HOME`)
is included in your usage totals automatically. **Antigravity limits** are on
by default (Settings turns them off): Netra reads the `agy` OAuth token from the
macOS Keychain (service `"gemini"`, account `"antigravity"`) via
`/usr/bin/security` and queries Google's Cloud Code internal API, which Google
does not document, for the 5-hour and weekly limit of each model group (`retrieveUserQuotaSummary`; groups you have not used yet stay hidden) and the tier. The token lasts about an hour and
only `agy` refreshes it, so when it has expired Netra runs `agy models` (found
in `~/.local/bin`, Homebrew paths, or `NETRA_AGY`; at most once every 10
minutes, 20 second timeout) to let agy refresh its own sign-in, then reads the
Keychain again. Netra never calls Google's token endpoint itself, and it hashes
the account email rather than storing it. If agy is missing or signed out,
limits keep their last reading. Turning the setting off means Netra reads
nothing from the Keychain or Google and never runs agy.

Subscriptions: Codex limits are provider-reported from local rollout data. Claude
limits are Anthropic's real percentages, read from the response Claude Code
itself caches in `~/.claude.json` — including the model-scoped weekly bucket
and your plan tier, with no Keychain access and no network. Turn on **Live
Claude limits** in Settings to fetch fresh numbers directly from Anthropic on
every refresh using the sign-in Claude Code already keeps in the Keychain.
Netra reads it the way Claude Code does, through macOS's own `security` tool,
which that item already trusts, so there is normally no password dialog at
all. Only if that read is not possible does Netra ask the Keychain itself;
then macOS asks once, when you turn the setting on or click **Allow Keychain
access** (choose "Always Allow"), and never from a background refresh. The
token is kept in memory only and is only ever sent to
api.anthropic.com. Only when neither source is available does Claude fall
back to a clearly-labelled local estimate (current 5-hour block versus your
own heaviest recent block, re-read every five minutes).

Settings also controls the menu-bar label, which sections appear in the
popover, and optional daily-token or usage-indicator alerts. macOS
notification permission is requested only after an alert is enabled.
Equivalent API cost is an estimate, not subscription spend. Models missing
from ccusage's offline price table, and Hermes sessions billed through OpenAI
(which ccusage has priced at the wrong rate), get LiteLLM list-price
overrides fetched once. Each refresh also compares every model-month against
tokens × list price (a weekly-refreshed LiteLLM snapshot) and logs any cost
more than 25% below or 2.5× above it under the `pricing` log category.

## Usage history

Coding agents do not keep their session logs: Claude Code deletes transcripts
after 30 days by default, Codex compresses and archives old sessions, and you
may clear them yourself to free space. Netra therefore keeps its own record
of what it has read: tokens and estimated cost per day, agent, and model, and
nothing else, in `~/Library/Application Support/Netra/usage-history.json`.

- Every total, chart, and the usage feed is built from this history, so a day
  stays in your numbers after its logs are gone. Once Netra has refreshed,
  old session logs can be deleted without losing their usage. Settings →
  General → **About your data** shows the first day on record.
- A day's figure for an agent is updated while its logs exist (growth, price
  corrections, parser fixes) and is never lowered: fewer tokens than were
  recorded means logs were removed, not that less was used.
- For usage totals, a refresh reads only the last three days of logs. Netra
  reads everything the agents still have on the first run, after a ccusage
  upgrade, when a missing price is filled in, and once a day. The local
  5-hour block estimate reads 60 days of Claude Code logs, at most every
  five minutes.
- History starts when Netra first reads a day. Usage whose logs were already
  deleted before that cannot be recovered. To make Claude Code keep its
  transcripts longer in the meantime, set `cleanupPeriodDays` in
  `~/.claude/settings.json`.
- **Moving Macs or keeping a backup**: Settings → General → **Export…** saves
  a copy of the history; **Import…** on another Mac (or after a reinstall)
  adds its days. A day you already have is only replaced by a fuller one, so
  importing the same file twice changes nothing and an old file can never
  lower a total. Usage from two Macs on the same day is not added together:
  the larger entry is kept. A file that cannot be read is refused.
- Days are keyed in this Mac's time zone. After a time-zone change, the few
  days being re-read may briefly count a few hours twice.

## Notch island

On a MacBook with a camera notch, Netra also lives beside the notch. At rest
it is one narrow wing on the left of the notch showing the provider closest
to its limit: its logo and how much of its main limit is used. Nothing is
drawn to the right of the notch, so your menu-bar items stay clear, and at
rest the wing lets clicks through to whatever is under it; only the notch
itself reacts.

Hover over the notch to open the island: one large tile with cost and tokens,
and a small tile per provider with its main limit, a thin bar, and the time
to its reset. The cost tile switches between today (**1D**), the last 7 days,
and the last 30 days, and shows the days as bars. It also shows the trend:
today against the average of the seven days before it, or a 7- or 30-day
total against the equal span before it. Click a bar to see that day's cost,
tokens, and trend; click it again to go back. Clicking the cost opens the
Usage page and clicking a provider opens Subscriptions, where every window,
account, and banked reset lives.

It grows for a few seconds when a limit runs hot (your provider-limit alert
threshold, 80% by default), is reached (with a live countdown to the reset),
or resets, and when you switch accounts or toggle Keep Awake. Every connected
display has its own island: screens without a notch, such as an external
monitor, get the same wing as a pill at the top center of their menu bar. The
pill hides while that screen's menu bar is hidden (auto-hide, a fullscreen
app, or a secondary display when displays don't have separate Spaces). The menu-bar icon
stays either way, and the island can be turned off in Settings. Claude Code,
Cursor, GitHub Copilot, and OpenCode show their official marks; Codex shows
the OpenAI mark (OpenAI publishes no separate Codex vector mark), and other
providers show their color dot.

## Multiple Claude Code and Codex accounts

Netra can switch Claude Code and Codex between your accounts with one click,
while everything else stays shared: MCP servers and their logins, settings,
plugins, skills, hooks, projects, and history. Only the sign-in changes.

- **Set up:** Settings → **Accounts** → **Save Current Account**, then
  **Add Account…**. Adding opens Terminal and runs `claude auth login` (or
  `codex login`) inside a private, temporary folder, so the account you are
  using is never signed out. Netra imports the new sign-in as soon as it
  lands and deletes the temporary copy.
- **Switch:** every parked account sits under its provider's limits in the
  popover with the room it had when last seen; click the switch button on its
  row. The same rows are in the open notch island, so a switch is a hover and
  one click from any app, and on the Subscriptions page. The face and name
  at the right of a provider's header show who is in use; clicking them
  opens the Accounts page. After a switch the island shows the hand-over:
  the old account, the new one, and the room the new one has. New sessions use
  the new account at once; sessions already running keep the previous one
  until they restart (the popover says how many are running).
- **See every account:** parked accounts show their 5-hour and weekly limits
  with how old the reading is, and "reset" once a window has rolled over.
  Parked Claude accounts are re-read only while their saved access token is
  still valid; parked Codex accounts are read through the Codex CLI in a
  private temporary `CODEX_HOME` every 15 minutes.

How it works: for Claude Code, Netra replaces only the account's part of the
`Claude Code-credentials` Keychain item (keeping MCP logins and plugin
secrets) and the `oauthAccount` profile in `~/.claude.json` (clearing Claude
Code's own account-scoped caches), while holding Claude Code's lock files so
it can never collide with a token refresh. For Codex it replaces
`~/.codex/auth.json` and restarts the shared `codex app-server daemon` only if
one is running. The displaced sign-in is always saved first. Saved sign-ins
are stored only in your login Keychain under **Netra Account Vault** — never
on disk, never sent anywhere. Netra never signs you out and never renews a
Claude sign-in itself, so switch to a parked Claude account every few weeks
(Claude Code sign-ins last about 30 days); Netra warns when one is close.
Codex accounts that keep credentials in the system keyring
(`cli_auth_credentials_store = "keyring"`) can't be switched.

**Lock & Sleep** locks the screen immediately and puts the Mac to sleep.
**Keep awake** blocks idle sleep only — the display still sleeps, and closing
the lid still sleeps the Mac.

## Usage feed and website publishing

After every successful refresh Netra writes a usage feed to
`~/Library/Application Support/Netra/usage-feed.json` (schema
`netra.usage-feed/1`). A failed refresh never replaces it. The feed holds
aggregates only: per day (in your Mac's time zone), per agent and per model,
the input, output, cache-read, and cache-write token counts, their total, and
the estimated API-equivalent cost, plus the time of the refresh and Netra's
version. It never contains project names, paths, prompts, account ids, or
tokens.

Netra can also push that feed to your own website. This is **off** by default.
To turn it on, open **Settings → General → Website**:

1. Enter the site's ingest **Endpoint**, e.g. `https://example.com/api/usage`.
   It must be `https://`; plain `http://` is accepted only for `localhost` and
   `127.0.0.1` while you develop the site.
2. Paste the shared secret into **Token** and click **Save**. It is stored in
   Netra's own Keychain item (`com.sahabji0P.netra.usage-feed`), never in
   preferences or logs, and only sent to that endpoint as
   `Authorization: Bearer <token>`. **Clear** deletes it.
3. Switch on **Publish usage to a website**.

Netra then POSTs the feed as JSON at most once every 5 minutes, and skips the
upload when the figures haven't changed since the last success unless that
was over an hour ago. Network errors, rate limits (429), and server errors
retry with a backoff from 30 seconds up to 30 minutes. A rejected token (401)
or a rejected feed (413/422) stops publishing until you change the settings
(or, for a rejected feed, update Netra); the status line under the settings
shows the last successful upload or the problem in plain words. **Publish
now** sends the current feed immediately. Publishing never delays or fails a
usage refresh.

## Upgrade

Re-run the install command; it replaces the app in place and keeps your
settings:

```sh
curl -fsSL https://raw.githubusercontent.com/sahabji0P/netra/master/install.sh | sh
```

With Homebrew instead:

```sh
brew update                      # refreshes the tap — required, upgrade won't see new versions without it
brew upgrade --cask netra
xattr -dr com.apple.quarantine /Applications/Netra.app
```

The app shows a quiet notice in its footer when a newer release exists.

### Upgrading from 1.x to 2.0

2.0 replaces the dashboard window with a new one that is its own app inside
`Netra.app`. Upgrade the usual way; nothing needs to be moved or converted.

- **Your data stays.** Saved limits, managed accounts, and Keychain items are
  read as they are. Versions before the recorded usage history (1.4.0 and
  earlier) get one on first launch: it starts from the days in the last
  saved snapshot, then a full read of the logs fills in and corrects the
  rest. All of this happens by itself when the new version first opens.
- **Your settings stay.** The old single menu-bar label choice becomes the
  matching new label (icon plus items); every other setting carries over.
  One difference: the highest-usage percent now follows the "bars show used
  or left" choice, so with bars showing what is left it reads as percent left.
- **The window appears in the Dock** while it is open, and closes when Netra
  quits. Settings and Accounts live only in that window now.
- **Going back to 1.4.0** works: download `Netra-1.4.0.zip` from the Releases
  page (the installer cannot fetch releases that old). 1.4.0 ignores the new
  label settings and the two new files (`dashboard-state.json`, `commands/`),
  which can be deleted.
- **Building from source needs Rust** (`cargo`) as well as Swift.

## Uninstall

Turn off **Launch at login** in Netra's Settings first (only the app itself
can remove that login item), then:

```sh
curl -fsSL https://raw.githubusercontent.com/sahabji0P/netra/master/install.sh | sh -s -- --uninstall
```

This quits Netra and removes `Netra.app` from `/Applications` and
`~/Applications`. Add `--purge` to also delete its settings, caches, and
`~/Library/Application Support/Netra`. That folder holds your recorded usage
history, which can't be rebuilt for days whose agent logs are already gone, so
only purge if you mean to lose it. Keychain items (**Netra Account Vault**,
the website publishing token) are never deleted by the script; remove them in
Keychain Access if you don't need them. If Netra still appears under System
Settings → General → Login Items, remove it there. Homebrew installs:
`brew uninstall --cask netra`.

## Troubleshooting

- **Brew keeps seeing an old version** → stale tap clone; re-clone it:
  `brew untap --force sahabji0p/tap && brew tap sahabji0P/tap && brew trust sahabji0p/tap && brew install --cask netra`
- **"App source '/Applications/Netra.app' is not there" during upgrade** → the
  app was deleted while brew still had it on record:
  `brew uninstall --cask --force netra && brew install --cask netra` (then the `xattr` line)
- **Installer says a release has no `Netra.zip.sha256`** → that release predates
  the installer (1.4.0 and earlier); install a newer one or use Homebrew.
- **App runs but no stats** → the menu's empty state says why (since v0.1.2).
  From a terminal:
  `/Applications/Netra.app/Contents/Resources/ccusage-bin daily --json --offline | head -c 300`
  and `log show --last 10m --predicate 'subsystem == "com.sahabji0P.netra"' --info`

## Develop

```sh
./run.sh          # build both halves + (re)start in the menu bar
pkill -f Netra    # stop
swift test        # contract tests against captured fixtures
(cd rust && cargo run -p netra-dashboard)   # the main window alone, over Netra's saved files
scripts/make-icon.sh                        # redraw packaging/AppIcon.icns
```

Building needs Rust as well as Swift: `scripts/build-app.sh` builds the GPUI
window with `cargo` and nests it in the app, and fails without it.
`NETRA_DASHBOARD_BIN=/path/to/netra-dashboard` points a `swift run` of the
menu-bar app at a window binary outside the bundle.

```sh
git config core.hooksPath scripts/git-hooks   # once per clone: check ccusage before pushing master
```

## Release (maintainer)

```sh
scripts/build-app.sh 0.1.2    # assemble + sign dist/Netra.app
scripts/release.sh 0.1.2      # zip → GitHub Release → bump Homebrew cask
```

Each release carries `Netra-<version>.zip` (the Homebrew cask's URL), the same
zip as `Netra.zip`, and `Netra.zip.sha256`; `install.sh` downloads the last two
and refuses to install without a matching checksum. `release.sh` stops if the
app's code signature doesn't verify (ad-hoc is enough on Apple Silicon).

`release.sh` notarizes when `NETRA_NOTARY_PROFILE` is set (paid Apple
Developer membership); otherwise it releases un-notarized. Installer users get
no prompt; Homebrew users must clear quarantine with the `xattr` command above.

`scripts/check-ccusage.sh` compares `ccusage-bin` with the latest
`@ccusage/ccusage-darwin-arm64` on npm and fails when it is behind. It runs
before every release and, through the `pre-push` hook, before every push to
`master`. To upgrade, review the ccusage changelog, replace the binary, and
run `swift test` (which runs the pinned binary against synthetic logs in
`PinnedCCUsageTests`), or set `NETRA_ALLOW_OLD_CCUSAGE=1` to proceed on the
pinned version deliberately.

## Layout

- `Sources/Netra/` — the app (SwiftUI `MenuBarExtra`, window-style popover)
  - `CCUsageClient.swift` — actor that runs the pinned native ccusage binary
  - `UsageStore.swift` — snapshot state machine (empty/refreshing/fresh/stale/failed) + last-success cache
  - `UsageLedger.swift` — the recorded per-day usage history and the rule for how much of the logs each refresh reads
  - `CursorUsageEvents.swift` — Cursor usage-event parsing, paged fetch, and the incremental on-disk store
  - `CursorUsageFetcher.swift` — Cursor cycle tokens, API-rate value, and quota windows
  - `AntigravityDataDirs.swift` / `AntigravityQuotaFetcher.swift` — Antigravity `agy` / T3 Code `antigravity-acp` log discovery and opt-in Cloud Code quota fetcher
  - `DashboardBridge.swift` / `DashboardState.swift` / `DashboardCommand.swift` / `DashboardLauncher.swift` — the bridge to the main window: the state file, the command inbox, and opening it
  - `MenuBarLabel.swift` — draws the customizable menu-bar label
  - `AppPreferences.swift` / `UsageAlerts.swift` — persisted display choices and threshold notifications
  - `AwakeController.swift` — IOKit sleep assertion (manual/timed), lock & sleep
  - `MenuView.swift` / `LimitsViews.swift` / `LimitSummary.swift` — the popover UI and limit/pace text rules
  - `Account*.swift`, `ClaudeAccountSession.swift`, `CodexAccountSession.swift` — multi-account roster, Keychain vault, and the Claude Code / Codex sign-in swap
  - `AccountsViews.swift` — account switcher in the popover
- `install.sh` — curl installer and `--uninstall` (served from `master` via raw.githubusercontent.com)
- `ccusage-bin` — pinned ccusage 20.0.51 native arm64 binary (from npm `@ccusage/ccusage-darwin-arm64`)
- `VERSION` — next app-bundle version used by local builds (publishing remains explicit)
- `fixtures/` — captured real JSON output + benchmark notes
- `rust/` — the main window: a Rust usage core and the GPUI app over it, nested in `Netra.app` by `scripts/build-app.sh` (see `rust/README.md`)
- `docs/dashboard-bridge.md` — how the window and the menu-bar app talk: a state file one way, command files the other
- `scripts/make-icon.swift` — draws the app icon

## Status

Phase A (engine spike) and Phase B (native shell + manual awake) done.
Next: Phase C — FSEvents-driven refresh + agent-activity awake lease.
