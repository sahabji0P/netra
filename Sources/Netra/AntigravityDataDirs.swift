import Foundation

/// Resolves Antigravity data directories for ccusage, combining ccusage's
/// built-in candidate paths with T3 Code's per-provider ACP directories.
enum AntigravityDataDirs {
    /// Default candidate directories under `HOME` checked by ccusage 20.0.51.
    static let defaultRelativePaths: [String] = [
        ".gemini/antigravity",
        ".gemini/antigravity-cli",
        ".gemini/antigravity-ide",
        ".gemini/antigravity-backup",
        ".gemini/antigravity-acp",
        ".config/antigravity",
    ]

    /// Returns existing Antigravity data directories in deterministic order,
    /// deduplicated and excluding any path containing `,` (which `ccusage`
    /// treats as a separator in `ANTIGRAVITY_DATA_DIR`).
    static func resolve(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> [String] {
        let defaults = defaultRelativePaths.map { home.appendingPathComponent($0, isDirectory: true).path }
        let acp = t3AcpDirectories(home: home, environment: environment, fileManager: fileManager)
        return filterAndDeduplicate(defaults + acp, fileManager: fileManager)
    }

    /// Returns `["ANTIGRAVITY_DATA_DIR": ...]` when `ANTIGRAVITY_DATA_DIR` is
    /// not already set and at least one T3 Code ACP directory exists.
    static func environmentOverride(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> [String: String] {
        if let existing = environment["ANTIGRAVITY_DATA_DIR"], !existing.isEmpty {
            return [:]
        }
        let acp = filterAndDeduplicate(
            t3AcpDirectories(home: home, environment: environment, fileManager: fileManager),
            fileManager: fileManager
        )
        guard !acp.isEmpty else { return [:] }
        let dirs = resolve(home: home, environment: environment, fileManager: fileManager)
        guard !dirs.isEmpty else { return [:] }
        return ["ANTIGRAVITY_DATA_DIR": dirs.joined(separator: ",")]
    }

    private static func t3AcpDirectories(
        home: URL,
        environment: [String: String],
        fileManager: FileManager
    ) -> [String] {
        let t3Home = environment["T3CODE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".t3", isDirectory: true)
        let root = t3Home.appendingPathComponent("userdata/providers/antigravity", isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(atPath: root.path) else {
            return []
        }
        return entries
            .filter { !$0.hasPrefix(".") }
            .sorted()
            .map {
                root.appendingPathComponent($0, isDirectory: true)
                    .appendingPathComponent("antigravity-acp", isDirectory: true)
                    .path
            }
    }

    private static func filterAndDeduplicate(_ paths: [String], fileManager: FileManager) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for path in paths {
            guard !path.contains(",") else { continue }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }
            if seen.insert(path).inserted {
                result.append(path)
            }
        }
        return result
    }
}
