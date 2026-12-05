import Foundation
import XCTest
@testable import Netra

final class AntigravityDataDirsTests: XCTestCase {
    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("netra-antigravity-dirs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func testMissingDirectoriesReturnEmpty() throws {
        let home = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: home) }

        XCTAssertEqual(AntigravityDataDirs.resolve(home: home, environment: [:]), [])
        XCTAssertEqual(AntigravityDataDirs.environmentOverride(home: home, environment: [:]), [:])
    }

    func testOnlyDefaultDirectoriesDoNotSetEnvironmentOverride() throws {
        let home = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: home) }
        let cli = home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        try makeDirectory(cli)

        XCTAssertEqual(AntigravityDataDirs.resolve(home: home, environment: [:]), [cli.path])
        XCTAssertEqual(AntigravityDataDirs.environmentOverride(home: home, environment: [:]), [:])
    }

    func testCLIAndMultipleT3ACPHashes() throws {
        let home = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: home) }
        let cli = home.appendingPathComponent(".gemini/antigravity-cli", isDirectory: true)
        let acpB = home.appendingPathComponent(".t3/userdata/providers/antigravity/hash-b/antigravity-acp", isDirectory: true)
        let acpA = home.appendingPathComponent(".t3/userdata/providers/antigravity/hash-a/antigravity-acp", isDirectory: true)
        let otherHash = home.appendingPathComponent(".t3/userdata/providers/antigravity/hash-no-acp", isDirectory: true)
        try makeDirectory(cli)
        try makeDirectory(acpB)
        try makeDirectory(acpA)
        try makeDirectory(otherHash)

        let expected = [cli.path, acpA.path, acpB.path]
        XCTAssertEqual(AntigravityDataDirs.resolve(home: home, environment: [:]), expected)
        XCTAssertEqual(
            AntigravityDataDirs.environmentOverride(home: home, environment: [:]),
            ["ANTIGRAVITY_DATA_DIR": expected.joined(separator: ",")]
        )
    }

    func testT3CodeHomeOverride() throws {
        let root = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let customT3 = root.appendingPathComponent("custom-t3", isDirectory: true)
        try makeDirectory(home)

        let defaultAcp = home.appendingPathComponent(".t3/userdata/providers/antigravity/ignored/antigravity-acp", isDirectory: true)
        let overrideAcp = customT3.appendingPathComponent("userdata/providers/antigravity/hash-1/antigravity-acp", isDirectory: true)
        try makeDirectory(defaultAcp)
        try makeDirectory(overrideAcp)

        let env = ["T3CODE_HOME": customT3.path]
        XCTAssertEqual(AntigravityDataDirs.resolve(home: home, environment: env), [overrideAcp.path])
        XCTAssertEqual(
            AntigravityDataDirs.environmentOverride(home: home, environment: env),
            ["ANTIGRAVITY_DATA_DIR": overrideAcp.path]
        )
    }

    func testCommaContainingPathsAreSkipped() throws {
        let home = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: home) }
        let goodAcp = home.appendingPathComponent(".t3/userdata/providers/antigravity/good-hash/antigravity-acp", isDirectory: true)
        let badAcp = home.appendingPathComponent(".t3/userdata/providers/antigravity/bad,hash/antigravity-acp", isDirectory: true)
        try makeDirectory(goodAcp)
        try makeDirectory(badAcp)

        XCTAssertEqual(AntigravityDataDirs.resolve(home: home, environment: [:]), [goodAcp.path])
        XCTAssertEqual(
            AntigravityDataDirs.environmentOverride(home: home, environment: [:]),
            ["ANTIGRAVITY_DATA_DIR": goodAcp.path]
        )
    }

    func testUserSetAntigravityDataDirIsRespected() throws {
        let home = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: home) }
        let acp = home.appendingPathComponent(".t3/userdata/providers/antigravity/hash-1/antigravity-acp", isDirectory: true)
        try makeDirectory(acp)

        XCTAssertEqual(
            AntigravityDataDirs.environmentOverride(home: home, environment: ["ANTIGRAVITY_DATA_DIR": "/custom/dir"]),
            [:]
        )
        XCTAssertEqual(
            AntigravityDataDirs.environmentOverride(home: home, environment: ["ANTIGRAVITY_DATA_DIR": ""]),
            ["ANTIGRAVITY_DATA_DIR": acp.path]
        )
    }
}
