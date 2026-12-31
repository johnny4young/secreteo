import DictationKit
import DictationStore
import Foundation

enum DictationMCPClient: String, Sendable {
    case claudeCode = "claude-code"
    case cursor
    case json
}

enum DictationMCPMode: Equatable, Sendable {
    case serve(databaseURL: URL)
    case doctor(databaseURL: URL)
    case printConfig(client: DictationMCPClient, explicitDatabaseURL: URL?)
    case usage(message: String)
}

enum DictationMCPCLI {
    static let exitOK: Int32 = 0
    static let exitUnhealthy: Int32 = 1
    static let exitUsage: Int32 = 64
    static let usageLine =
        "usage: secreteo-mcp [--db <path>] | --doctor [--db <path>] | "
        + "--print-config <claude-code|cursor|json> [--db <path>]"

    private enum RequestedMode: Equatable {
        case doctor
        case printConfig(DictationMCPClient)
    }

    static func parse(arguments: [String], executable: URL) -> DictationMCPMode {
        var requested: RequestedMode?
        var explicitDatabasePath: String?
        var index = 0

        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--doctor":
                if let requested, requested != .doctor {
                    return .usage(message: usageLine)
                }
                requested = .doctor
            case "--print-config":
                guard requested == nil, arguments.indices.contains(index + 1),
                    let client = DictationMCPClient(rawValue: arguments[index + 1])
                else { return .usage(message: usageLine) }
                requested = .printConfig(client)
                index += 1
            case "--db":
                guard explicitDatabasePath == nil, arguments.indices.contains(index + 1),
                    !arguments[index + 1].isEmpty
                else { return .usage(message: usageLine) }
                explicitDatabasePath = arguments[index + 1]
                index += 1
            default:
                return .usage(message: usageLine)
            }
            index += 1
        }

        let explicitURL = explicitDatabasePath.map { URL(fileURLWithPath: $0) }
        switch requested {
        case .doctor:
            return .doctor(databaseURL: explicitURL ?? DictationMCPCommand.databaseURL(executable: executable))
        case .printConfig(let client):
            return .printConfig(client: client, explicitDatabaseURL: explicitURL)
        case nil:
            return .serve(databaseURL: explicitURL ?? DictationMCPCommand.databaseURL(executable: executable))
        }
    }
}

struct DictationMCPDiagnosticReport: Equatable, Sendable {
    enum VersionMismatchCause: String, Equatable, Sendable {
        case needsUpgrade
        case newerSchema
    }

    enum SchemaStatus: Equatable, Sendable {
        case ok
        case notCreated
        case needsReopen
        case versionMismatch(VersionMismatchCause)
        case unreadable
    }

    enum EmbeddingStatus: Equatable, Sendable {
        case ready
        case notReady
        case unavailable
    }

    struct File: Equatable, Sendable {
        let resolvedURL: URL
        let exists: Bool
        let isRegularFile: Bool
        let permissions: Int?
        let hasWAL: Bool
        let hasSHM: Bool

        var isPrivate: Bool { isRegularFile && permissions == 0o600 }
    }

    let appName: String
    let bundleIdentifier: String
    let databaseURL: URL
    let file: File
    let schemaStatus: SchemaStatus
    let policy: DictationHistoryPolicy?
    let embeddingStatus: EmbeddingStatus

    var isHealthy: Bool {
        file.isPrivate && schemaStatus == .ok && policy?.agentsCanRead == true
    }

    func rendered() -> String {
        var lines: [String] = [
            "status: \(isHealthy ? "ok" : "error")",
            "app: \(appName) (\(bundleIdentifier))",
            "database: \(databaseURL.path)",
            permissionsLine(),
            "sidecars: wal=\(file.hasWAL ? "present" : "missing") shm=\(file.hasSHM ? "present" : "missing")"
        ]
        lines.append(contentsOf: schemaLines())
        if let policy {
            lines.append(contentsOf: policyLines(policy))
        }
        lines.append(embeddingLine())
        return lines.joined(separator: "\n")
    }

    private func permissionsLine() -> String {
        guard file.exists else { return "permissions: missing" }
        guard let permissions = file.permissions else { return "permissions: unknown" }
        let line = "permissions: " + String(format: "%04o", permissions)
        if file.isPrivate { return line }
        guard file.isRegularFile else { return line + " (not a regular file)" }
        let target = DictationMCPConfigRenderer.shellQuote(file.resolvedURL.path)
        return line + " (expected 0600; run: chmod 600 -- \(target))"
    }

    private func schemaLines() -> [String] {
        switch schemaStatus {
        case .ok:
            return ["schema: ok"]
        case .notCreated:
            return [
                "schema: notCreated",
                "remediation: Open Secreteo once to create its dictation history."
            ]
        case .needsReopen:
            return [
                "schema: needsReopen",
                "remediation: Open Secreteo once so companion WAL files are ready for read-only access."
            ]
        case .versionMismatch(.needsUpgrade):
            return [
                "schema: versionMismatch (needsUpgrade)",
                "remediation: Open Secreteo to upgrade the dictation history schema."
            ]
        case .versionMismatch(.newerSchema):
            return [
                "schema: versionMismatch (newerSchema)",
                "remediation: Use the newer Secreteo helper that matches this dictation history."
            ]
        case .unreadable:
            let detail = file.isRegularFile
                ? "file could not be opened as a readable Secreteo history"
                : "path is not a regular file"
            return [
                "schema: unreadable",
                "remediation: \(detail)."
            ]
        }
    }

    private func policyLines(_ policy: DictationHistoryPolicy) -> [String] {
        let header = "policy: history=\(policy.isEnabled ? "enabled" : "disabled") "
            + "agents=\(policy.exposesToAgents ? "enabled" : "disabled")"
        if policy.agentsCanRead { return [header] }
        let switches = (policy.isEnabled ? [] : ["\"Save Dictation History\""])
            + (policy.exposesToAgents ? [] : ["\"Let Agents and Shortcuts Read History\""])
        return [
            header,
            "remediation: Open Secreteo → Settings → History and turn on \(switches.joined(separator: " and "))."
        ]
    }

    private func embeddingLine() -> String {
        switch embeddingStatus {
        case .ready: "embedding: ready"
        case .notReady: "embedding: notReady (lexical-only search until assets are ready)"
        case .unavailable: "embedding: unavailable (lexical-only search)"
        }
    }
}

enum DictationMCPDoctor {
    /// Reads file metadata, schema status, history consent, and embedding readiness without mutating anything.
    static func inspect(
        databaseURL: URL,
        executable: URL,
        embedding: (any DictationTextEmbedding)?
    ) async -> DictationMCPDiagnosticReport {
        let app = DictationMCPCommand.appBundle(containing: executable)
        let file = inspectFile(at: databaseURL)
        let (schemaStatus, policy) = await inspectStore(databaseURL: databaseURL, file: file)
        return DictationMCPDiagnosticReport(
            appName: app?.bundleURL.deletingPathExtension().lastPathComponent ?? "Secreteo",
            bundleIdentifier: DictationMCPCommand.bundleIdentifier(executable: executable),
            databaseURL: databaseURL,
            file: file,
            schemaStatus: schemaStatus,
            policy: policy,
            embeddingStatus: await inspectEmbedding(embedding))
    }

    private static func inspectFile(at databaseURL: URL) -> DictationMCPDiagnosticReport.File {
        let manager = FileManager.default
        // SQLite puts the sidecars next to the backing file, not next to a symlink.
        let resolvedURL = databaseURL.resolvingSymlinksInPath()
        let attributes = try? manager.attributesOfItem(atPath: resolvedURL.path)
        return .init(
            resolvedURL: resolvedURL,
            exists: manager.fileExists(atPath: resolvedURL.path),
            isRegularFile: attributes?[.type] as? FileAttributeType == .typeRegular,
            permissions: (attributes?[.posixPermissions] as? NSNumber).map { $0.intValue & 0o7777 },
            hasWAL: manager.fileExists(atPath: resolvedURL.path + "-wal"),
            hasSHM: manager.fileExists(atPath: resolvedURL.path + "-shm"))
    }

    private static func inspectStore(
        databaseURL: URL,
        file: DictationMCPDiagnosticReport.File
    ) async -> (DictationMCPDiagnosticReport.SchemaStatus, DictationHistoryPolicy?) {
        guard file.exists else { return (.notCreated, nil) }
        guard file.isRegularFile else { return (.unreadable, nil) }
        do {
            let store = try DictationStore.openForReading(at: databaseURL)
            return (.ok, try await store.dictationHistoryPolicy())
        } catch DictationStoreError.notCreated {
            return (.notCreated, nil)
        } catch DictationStoreError.needsReopen {
            return (.needsReopen, nil)
        } catch DictationStoreError.needsUpgrade {
            return (.versionMismatch(.needsUpgrade), nil)
        } catch DictationStoreError.newerSchema {
            return (.versionMismatch(.newerSchema), nil)
        } catch {
            // Never surface raw SQLite or OS error text because paths or fragments may carry unexpected content.
            return (.unreadable, nil)
        }
    }

    private static func inspectEmbedding(
        _ embedding: (any DictationTextEmbedding)?
    ) async -> DictationMCPDiagnosticReport.EmbeddingStatus {
        guard let embedding else { return .unavailable }
        return await embedding.isReady() ? .ready : .notReady
    }
}

enum DictationMCPConfigRenderer {
    static func render(client: DictationMCPClient, executable: URL, databaseURL: URL?) -> String? {
        let commandPath = executable.standardizedFileURL.path
        let dbPath = databaseURL?.standardizedFileURL.path
        switch client {
        case .claudeCode:
            var parts = ["claude mcp add secreteo --", shellQuote(commandPath)]
            if let dbPath {
                parts.append("--db")
                parts.append(shellQuote(dbPath))
            }
            return parts.joined(separator: " ")
        case .cursor, .json:
            var serverEntry: [String: Any] = ["command": commandPath]
            if let dbPath {
                serverEntry["args"] = ["--db", dbPath]
            }
            let root: [String: Any] = ["mcpServers": ["secreteo": serverEntry]]
            guard let data = try? JSONSerialization.data(
                withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
