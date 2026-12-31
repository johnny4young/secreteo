import DictationKit
import DictationStore
import Foundation
import SpeechCore
import SQLite3
import XCTest

@testable import DictationAgents

final class DictationMCPDoctorTests: XCTestCase {
    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func makeAppBundle(name: String, bundleIdentifier: String) throws -> URL {
        let app = try scratch().appendingPathComponent("\(name).app", isDirectory: true)
        let helpers = app.appendingPathComponent("Contents/Helpers", isDirectory: true)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": bundleIdentifier, "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        return helpers.appendingPathComponent("secreteo-mcp")
    }

    private func makeDatabase(
        at url: URL,
        isEnabled: Bool = true,
        exposesToAgents: Bool = true,
        text: String? = nil
    ) async throws {
        let store = try DictationStore(databaseURL: url)
        let policy = try await store.setDictationHistoryPolicy(
            isEnabled: isEnabled, keepsOriginal: false, retentionDays: 30, exposesToAgents: exposesToAgents)
        if let text {
            _ = try await store.recordDictation(
                DictationRecord(
                    id: DictationRecordID(), createdAt: Date(), duration: 1, text: text, originalText: nil,
                    mode: .literal, language: nil, engine: "parakeet", applicationName: "Mail",
                    applicationBundleID: nil, delivery: .verified),
                admittedGeneration: policy.generation)
        }
    }

    private func runSQL(_ sql: String, on databaseURL: URL) throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open_v2(databaseURL.path, &handle, SQLITE_OPEN_READWRITE, nil), SQLITE_OK)
        defer { sqlite3_close(handle) }
        var errorMessage: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
        if let errorMessage {
            let text = String(cString: errorMessage)
            sqlite3_free(errorMessage)
            XCTFail("SQLite error (\(code)): \(text)")
        }
        XCTAssertEqual(code, SQLITE_OK)
    }

    func testHealthyDatabaseReportsReadyAndOmitsDictatedText() async throws {
        let url = try scratch().appendingPathComponent(DictationStore.fileName)
        let sentinel = "SECRETEO_DOCTOR_SENTINEL_ALPHA_9182"
        try await makeDatabase(at: url, text: sentinel)
        let executable = try makeAppBundle(name: "Secreteo", bundleIdentifier: "com.johnny4young.secreteo")

        let report = await DictationMCPDoctor.inspect(
            databaseURL: url, executable: executable, embedding: StubEmbedding(ready: true))
        let rendered = report.rendered()

        XCTAssertTrue(report.isHealthy)
        XCTAssertEqual(report.schemaStatus, .ok)
        XCTAssertTrue(report.permissionsOK)
        XCTAssertTrue(report.hasWAL)
        XCTAssertTrue(report.hasSHM)
        XCTAssertEqual(report.embeddingStatus, .ready)
        XCTAssertTrue(rendered.contains("com.johnny4young.secreteo"), rendered)
        XCTAssertTrue(rendered.contains(url.path), rendered)
        XCTAssertTrue(rendered.contains("0600"), rendered)
        XCTAssertTrue(rendered.contains("wal=present"), rendered)
        XCTAssertTrue(rendered.contains("shm=present"), rendered)
        XCTAssertTrue(rendered.contains("schema: ok"), rendered)
        XCTAssertTrue(rendered.contains("history=enabled"), rendered)
        XCTAssertTrue(rendered.contains("agents=enabled"), rendered)
        XCTAssertTrue(rendered.contains("embedding: ready"), rendered)
        XCTAssertFalse(rendered.contains(sentinel), "doctor must never leak dictated text")

        let exitCode = await DictationMCPCommand.run(
            arguments: ["--doctor", "--db", url.path], executable: executable)
        XCTAssertEqual(exitCode, 0)
    }

    func testMissingDatabaseReportsNotCreatedWithoutCreatingIt() async throws {
        let url = try scratch().appendingPathComponent(DictationStore.fileName)
        let executable = URL(fileURLWithPath: "/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp")

        let report = await DictationMCPDoctor.inspect(databaseURL: url, executable: executable, embedding: nil)
        let rendered = report.rendered()

        XCTAssertFalse(report.isHealthy)
        XCTAssertEqual(report.schemaStatus, .notCreated)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(rendered.contains("notCreated"), rendered)
        XCTAssertTrue(rendered.contains("Open Secreteo"), rendered)

        let exitCode = await DictationMCPCommand.run(
            arguments: ["--doctor", "--db", url.path], executable: executable)
        XCTAssertEqual(exitCode, 1)
    }

    func testMissingSidecarsReportsNeedsReopenWithoutMutatingDatabase() async throws {
        let url = try scratch().appendingPathComponent(DictationStore.fileName)
        try await makeDatabase(at: url)
        try FileManager.default.removeItem(atPath: url.path + "-wal")
        try FileManager.default.removeItem(atPath: url.path + "-shm")
        let before = try Data(contentsOf: url)
        let executable = URL(fileURLWithPath: "/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp")

        let report = await DictationMCPDoctor.inspect(databaseURL: url, executable: executable, embedding: nil)
        let rendered = report.rendered()
        let after = try Data(contentsOf: url)

        XCTAssertFalse(report.isHealthy)
        XCTAssertEqual(report.schemaStatus, .needsReopen)
        XCTAssertFalse(report.hasWAL)
        XCTAssertFalse(report.hasSHM)
        XCTAssertTrue(rendered.contains("needsReopen"), rendered)
        XCTAssertTrue(rendered.contains("wal=missing"), rendered)
        XCTAssertTrue(rendered.contains("shm=missing"), rendered)
        XCTAssertTrue(rendered.contains("Open Secreteo"), rendered)
        XCTAssertEqual(before, after, "doctor must not mutate the database")

        let exitCode = await DictationMCPCommand.run(
            arguments: ["--doctor", "--db", url.path], executable: executable)
        XCTAssertEqual(exitCode, 1)
    }

    func testNewerSchemaReportsVersionMismatchWithoutMutatingDatabase() async throws {
        let url = try scratch().appendingPathComponent(DictationStore.fileName)
        try await makeDatabase(at: url)
        try runSQL("INSERT INTO grdb_migrations (identifier) VALUES ('v999');", on: url)
        let before = try Data(contentsOf: url)
        let executable = URL(fileURLWithPath: "/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp")

        let report = await DictationMCPDoctor.inspect(databaseURL: url, executable: executable, embedding: nil)
        let rendered = report.rendered()
        let after = try Data(contentsOf: url)

        XCTAssertFalse(report.isHealthy)
        XCTAssertEqual(report.schemaStatus, .versionMismatch(.newerSchema))
        XCTAssertTrue(rendered.contains("versionMismatch"), rendered)
        XCTAssertTrue(rendered.contains("newerSchema"), rendered)
        XCTAssertEqual(before, after, "doctor must not mutate a newer database")

        let exitCode = await DictationMCPCommand.run(
            arguments: ["--doctor", "--db", url.path], executable: executable)
        XCTAssertEqual(exitCode, 1)
    }

    func testNeedsUpgradeReportsVersionMismatch() async throws {
        let url = try scratch().appendingPathComponent(DictationStore.fileName)
        try await makeDatabase(at: url)
        try runSQL("DELETE FROM grdb_migrations WHERE identifier = 'v2';", on: url)
        let executable = URL(fileURLWithPath: "/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp")

        let report = await DictationMCPDoctor.inspect(databaseURL: url, executable: executable, embedding: nil)
        let rendered = report.rendered()

        XCTAssertFalse(report.isHealthy)
        XCTAssertEqual(report.schemaStatus, .versionMismatch(.needsUpgrade))
        XCTAssertTrue(rendered.contains("versionMismatch"), rendered)
        XCTAssertTrue(rendered.contains("needsUpgrade"), rendered)

        let exitCode = await DictationMCPCommand.run(
            arguments: ["--doctor", "--db", url.path], executable: executable)
        XCTAssertEqual(exitCode, 1)
    }

    func testDisabledHistoryAndAgentAccessReportExactSettingsPath() async throws {
        let executable = URL(fileURLWithPath: "/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp")

        let historyOff = try scratch().appendingPathComponent(DictationStore.fileName)
        try await makeDatabase(at: historyOff, isEnabled: false, exposesToAgents: false)
        let offReport = await DictationMCPDoctor.inspect(
            databaseURL: historyOff, executable: executable, embedding: nil)
        let offText = offReport.rendered()
        XCTAssertFalse(offReport.isHealthy)
        XCTAssertTrue(offText.contains("Settings → History"), offText)
        XCTAssertTrue(offText.contains("Save Dictation History"), offText)
        XCTAssertTrue(offText.contains("Let Agents and Shortcuts Read History"), offText)
        let offExit = await DictationMCPCommand.run(
            arguments: ["--doctor", "--db", historyOff.path], executable: executable)
        XCTAssertEqual(offExit, 1)

        let agentsOff = try scratch().appendingPathComponent(DictationStore.fileName)
        try await makeDatabase(at: agentsOff, isEnabled: true, exposesToAgents: false)
        let agentsReport = await DictationMCPDoctor.inspect(
            databaseURL: agentsOff, executable: executable, embedding: nil)
        let agentsText = agentsReport.rendered()
        XCTAssertFalse(agentsReport.isHealthy)
        XCTAssertTrue(agentsText.contains("Settings → History"), agentsText)
        XCTAssertTrue(agentsText.contains("Let Agents and Shortcuts Read History"), agentsText)
        let agentsExit = await DictationMCPCommand.run(
            arguments: ["--doctor", "--db", agentsOff.path], executable: executable)
        XCTAssertEqual(agentsExit, 1)
    }

    func testPermissiveFileModeAndSymlinkReportTargetPermissions() async throws {
        let dir = try scratch()
        let realURL = dir.appendingPathComponent("real dir/Dictations.sqlite")
        try await makeDatabase(at: realURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: realURL.path)
        let linkURL = dir.appendingPathComponent("link.sqlite")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: realURL)
        let executable = URL(fileURLWithPath: "/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp")

        let report = await DictationMCPDoctor.inspect(
            databaseURL: linkURL, executable: executable, embedding: nil)
        let rendered = report.rendered()

        XCTAssertFalse(report.permissionsOK)
        XCTAssertFalse(report.isHealthy)
        XCTAssertEqual(report.permissions, 0o644)
        XCTAssertTrue(report.hasWAL)
        XCTAssertTrue(report.hasSHM)
        XCTAssertTrue(rendered.contains(linkURL.path), "displays logical path")
        XCTAssertTrue(rendered.contains("wal=present"), rendered)
        XCTAssertTrue(rendered.contains("shm=present"), rendered)
        XCTAssertTrue(rendered.contains("0644"), rendered)
        XCTAssertTrue(rendered.contains("chmod 600 -- "), rendered)
        XCTAssertTrue(rendered.contains("'"), "quotes chmod path containing spaces")
    }

    func testCorruptFileReportsUnreadableWithoutEchoingContents() async throws {
        let url = try scratch().appendingPathComponent(DictationStore.fileName)
        let sentinel = "CORRUPT_FILE_SENTINEL_OMEGA_7741"
        try Data("not a sqlite database \(sentinel)".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let executable = URL(fileURLWithPath: "/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp")

        let report = await DictationMCPDoctor.inspect(databaseURL: url, executable: executable, embedding: nil)
        let rendered = report.rendered()

        XCTAssertFalse(report.isHealthy)
        XCTAssertEqual(report.schemaStatus, .unreadable)
        XCTAssertTrue(rendered.contains("unreadable"), rendered)
        XCTAssertFalse(rendered.contains(sentinel), "doctor must not echo corrupt file content")

        let exitCode = await DictationMCPCommand.run(
            arguments: ["--doctor", "--db", url.path], executable: executable)
        XCTAssertEqual(exitCode, 1)
    }

    func testDirectoryAtDatabasePathReportsUnreadable() async throws {
        let dir = try scratch()
        let executable = URL(fileURLWithPath: "/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp")

        let report = await DictationMCPDoctor.inspect(databaseURL: dir, executable: executable, embedding: nil)
        let rendered = report.rendered()

        XCTAssertFalse(report.isHealthy)
        XCTAssertFalse(report.isRegularFile)
        XCTAssertEqual(report.schemaStatus, .unreadable)
        XCTAssertTrue(rendered.contains("unreadable"), rendered)

        let exitCode = await DictationMCPCommand.run(
            arguments: ["--doctor", "--db", dir.path], executable: executable)
        XCTAssertEqual(exitCode, 1)
    }

    func testEmbeddingStatesAreAdvisoryAndDoNotFailHealthyDatabase() async throws {
        let url = try scratch().appendingPathComponent(DictationStore.fileName)
        try await makeDatabase(at: url)
        let executable = URL(fileURLWithPath: "/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp")

        let ready = await DictationMCPDoctor.inspect(
            databaseURL: url, executable: executable, embedding: StubEmbedding(ready: true))
        XCTAssertTrue(ready.isHealthy)
        XCTAssertEqual(ready.embeddingStatus, .ready)
        XCTAssertTrue(ready.rendered().contains("embedding: ready"))

        let notReady = await DictationMCPDoctor.inspect(
            databaseURL: url, executable: executable, embedding: StubEmbedding(ready: false))
        XCTAssertTrue(notReady.isHealthy)
        XCTAssertEqual(notReady.embeddingStatus, .notReady)
        XCTAssertTrue(notReady.rendered().contains("notReady"))
        XCTAssertTrue(notReady.rendered().contains("lexical-only"))

        let unavailable = await DictationMCPDoctor.inspect(
            databaseURL: url, executable: executable, embedding: nil)
        XCTAssertTrue(unavailable.isHealthy)
        XCTAssertEqual(unavailable.embeddingStatus, .unavailable)
        XCTAssertTrue(unavailable.rendered().contains("unavailable"))
        XCTAssertTrue(unavailable.rendered().contains("lexical-only"))
    }

    func testBundleIdentityResolutionCoversReleaseDevAndOutsideBundle() async throws {
        let release = try makeAppBundle(name: "Secreteo", bundleIdentifier: "com.johnny4young.secreteo")
        let dev = try makeAppBundle(name: "Secreteo Dev", bundleIdentifier: "com.johnny4young.secreteo.dev")
        let outside = URL(fileURLWithPath: "/usr/local/bin/secreteo-mcp")
        let missing = try scratch().appendingPathComponent(DictationStore.fileName)

        let releaseReport = await DictationMCPDoctor.inspect(
            databaseURL: missing, executable: release, embedding: nil)
        let devReport = await DictationMCPDoctor.inspect(
            databaseURL: missing, executable: dev, embedding: nil)
        let outsideReport = await DictationMCPDoctor.inspect(
            databaseURL: missing, executable: outside, embedding: nil)

        XCTAssertEqual(releaseReport.bundleIdentifier, "com.johnny4young.secreteo")
        XCTAssertEqual(devReport.bundleIdentifier, "com.johnny4young.secreteo.dev")
        XCTAssertEqual(outsideReport.bundleIdentifier, "com.johnny4young.secreteo")
    }

    func testPrintConfigRendersClaudeCodeCursorAndJSONWithoutWritingFiles() throws {
        let dir = try scratch()
        let release = URL(fileURLWithPath: "/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp")
        let dev = URL(fileURLWithPath: "/Applications/Secreteo Dev.app/Contents/Helpers/secreteo-mcp")
        let weirdDB = dir.appendingPathComponent("it's a \"test\"$(id)\nline.sqlite")

        let releaseClaude = try XCTUnwrap(
            DictationMCPConfigRenderer.render(client: .claudeCode, executable: release, databaseURL: nil))
        XCTAssertEqual(releaseClaude, "claude mcp add secreteo -- \(release.path)")

        let devClaude = try XCTUnwrap(
            DictationMCPConfigRenderer.render(client: .claudeCode, executable: dev, databaseURL: weirdDB))
        XCTAssertEqual(
            devClaude,
            "claude mcp add secreteo -- '\(dev.path)' --db \(DictationMCPConfigRenderer.shellQuote(weirdDB.path))")
        XCTAssertEqual(
            DictationMCPConfigRenderer.shellQuote("a'b"),
            "'a'\\''b'")
        XCTAssertEqual(DictationMCPConfigRenderer.shellQuote(""), "''")
        XCTAssertEqual(DictationMCPConfigRenderer.shellQuote("-flag"), "'-flag'")

        for client in [DictationMCPClient.cursor, .json] {
            let noDB = try XCTUnwrap(
                DictationMCPConfigRenderer.render(client: client, executable: release, databaseURL: nil))
            let noDBObject = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(noDB.utf8)) as? [String: Any])
            let noDBServer = try XCTUnwrap(
                (noDBObject["mcpServers"] as? [String: Any])?["secreteo"] as? [String: Any])
            XCTAssertEqual(noDBServer["command"] as? String, release.path)
            XCTAssertNil(noDBServer["args"])

            let withDB = try XCTUnwrap(
                DictationMCPConfigRenderer.render(client: client, executable: dev, databaseURL: weirdDB))
            let withDBObject = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(withDB.utf8)) as? [String: Any])
            let withDBServer = try XCTUnwrap(
                (withDBObject["mcpServers"] as? [String: Any])?["secreteo"] as? [String: Any])
            XCTAssertEqual(withDBServer["command"] as? String, dev.path)
            XCTAssertEqual(withDBServer["args"] as? [String], ["--db", weirdDB.path])
        }

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
    }

    func testPrintConfigNormalizesRelativeExecutablePath() throws {
        let relative = URL(fileURLWithPath: "./bin/secreteo-mcp")
        let rendered = try XCTUnwrap(
            DictationMCPConfigRenderer.render(client: .claudeCode, executable: relative, databaseURL: nil))
        XCTAssertEqual(rendered, "claude mcp add secreteo -- \(relative.standardizedFileURL.path)")

        let bare = URL(fileURLWithPath: "secreteo-mcp")
        let bareRendered = try XCTUnwrap(
            DictationMCPConfigRenderer.render(client: .claudeCode, executable: bare, databaseURL: nil))
        XCTAssertEqual(bareRendered, "claude mcp add secreteo -- secreteo-mcp")

        let bareJSON = try XCTUnwrap(
            DictationMCPConfigRenderer.render(client: .json, executable: bare, databaseURL: nil))
        let bareObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(bareJSON.utf8)) as? [String: Any])
        let bareServer = try XCTUnwrap(
            (bareObject["mcpServers"] as? [String: Any])?["secreteo"] as? [String: Any])
        XCTAssertEqual(bareServer["command"] as? String, "secreteo-mcp")
    }

    func testCLIArgumentErrorsReturnUsageExitCode() async {
        let executable = URL(fileURLWithPath: "/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp")
        let invalid: [[String]] = [
            ["--print-config"],
            ["--print-config", "unknown"],
            ["--doctor", "--print-config", "json"],
            ["--db"],
            ["--db", ""],
            ["--db", "/tmp/a.sqlite", "--db", "/tmp/b.sqlite"],
            ["--bogus"]
        ]
        for args in invalid {
            guard case .usage(let message) = DictationMCPCLI.parse(arguments: args, executable: executable) else {
                return XCTFail("expected .usage for \(args)")
            }
            XCTAssertTrue(message.contains("usage:"), "\(args) -> \(message)")
            let exitCode = await DictationMCPCommand.run(arguments: args, executable: executable)
            XCTAssertEqual(exitCode, 64, "args=\(args)")
        }
    }
}

private struct StubEmbedding: DictationTextEmbedding {
    let profile = "stub-v1"
    let ready: Bool

    func isReady() async -> Bool { ready }
    func embed(_ text: String) async throws -> [Float] { [] }
}
