import Foundation

enum AntigravityQuotaError: Error, Equatable {
    case agyUnavailable
    case failed
    case decoding
}

/// Reads Antigravity limits from the agy CLI's own `agy usage --json` (agy
/// 1.5.22+), the documented quota check. Netra never reads agy's Keychain
/// item and never calls Google; agy refreshes its own sign-in.
enum AntigravityQuotaFetcher {
    static let timeout: TimeInterval = 30
    /// `--log-file` goes before the subcommand: without it every refresh
    /// would leave a log file in agy's own `~/.gemini/antigravity-cli/log`.
    static let arguments = ["--log-file", "/dev/null", "usage", "--json"]

    /// Runs `agy usage --json` and returns its stdout; throws on a missing
    /// binary, a non-zero exit or a timeout. Injectable so tests need no agy.
    typealias Runner = @Sendable () async throws -> Data

    static let liveRunner: Runner = {
        guard let binary = resolveBinary() else { throw AntigravityQuotaError.agyUnavailable }
        // Blocking work stays off the cooperative pool and the main actor.
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let result = try ProcessRunner.run(binary.path, arguments, timeout: timeout)
                    guard !result.timedOut, result.status == 0 else { throw AntigravityQuotaError.failed }
                    continuation.resume(returning: result.stdout)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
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

    /// One agy run per call; `UsageStore` serializes refreshes and reuses a
    /// reading younger than its live-quota age, so runs never overlap.
    static func fetch(now: Date = .now, run: Runner = liveRunner) async throws -> AntigravityQuota {
        let output = try await run()
        return try quota(fromUsageOutput: output, now: now)
    }

    /// Parses agy's JSON envelope; anything but `status == "SUCCESS"` with at
    /// least one bucket throws.
    static func quota(fromUsageOutput data: Data, now: Date = .now) throws -> AntigravityQuota {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              JSONValue.string(root["status"]) == "SUCCESS",
              let command = root["command"] as? [String: Any],
              let payload = command["data"] as? [String: Any],
              let groups = payload["groups"] as? [[String: Any]] else {
            throw AntigravityQuotaError.decoding
        }
        let windows = windows(fromGroups: groups)
        guard !windows.isEmpty else { throw AntigravityQuotaError.decoding }
        return AntigravityQuota(windows: windows, fetchedAt: now)
    }

    /// `agy usage --json` (`command.data.groups`): groups of models that share a 5-hour and a
    /// weekly limit. Groups come out Gemini first, then in response order;
    /// inside a group the short window comes first. A group whose buckets are
    /// all untouched (remaining fraction 1) is dropped so the card shows only
    /// real usage, unless every group is untouched, when the first one stays
    /// so the card is not empty. Unknown keys are ignored.
    /// Labels fit the popover's narrow label column: one group uses Claude's
    /// raw labels ("5h", "weekly"); several prefix the group's first word
    /// ("Gemini 5h", "Claude Wk").
    static func windows(fromGroups rawGroups: [[String: Any]]) -> [QuotaWindow] {

        struct Group { var name: String; var windows: [(kind: String?, window: QuotaWindow)]; var touched: Bool; var isGemini: Bool }
        var groups: [Group] = []
        for raw in rawGroups {
            let name = groupName(JSONValue.string(raw["name"]))
            var windows: [(kind: String?, window: QuotaWindow)] = []
            var touched = false
            for bucket in raw["buckets"] as? [[String: Any]] ?? [] {
                let reset = JSONValue.string(bucket["reset_time"]).flatMap(ISODate.parse)
                guard let remaining = JSONValue.number(bucket["remaining_fraction"])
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
}
