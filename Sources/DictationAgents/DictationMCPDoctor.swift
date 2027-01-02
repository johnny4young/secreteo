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
        guard arguments.contains("--doctor") || arguments.contains("--print-config") else {
            // Clients registered with arguments the server never read must keep starting. The path is taken
            // as given: falling back when it is empty would share the real history instead of failing.
            let path = arguments.firstIndex(of: "--db").flatMap { flag in
                arguments.indices.contains(flag + 1) ? arguments[flag + 1] : nil
            }
            return .serve(
                databaseURL: path.map { URL(fileURLWithPath: $0) }
                    ?? DictationMCPCommand.databaseURL(executable: executable))
        }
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
                guard explicitDatabasePath == nil, let path = databasePath(after: index, in: arguments)
                else { return .usage(message: usageLine) }
                explicitDatabasePath = path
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
            return .usage(message: usageLine)
        }
    }

    /// An empty shell variable leaves the next flag where the path should be.
    private static func databasePath(after flag: Int, in arguments: [String]) -> String? {
        guard arguments.indices.contains(flag + 1) else { return nil }
        let path = arguments[flag + 1]
        return path.isEmpty || path.hasPrefix("--") ? nil : path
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
        case symbolicLink
        case versionMismatch(VersionMismatchCause)
        case unreadable
        case inaccessible(folder: URL)
    }

    enum EmbeddingStatus: Equatable, Sendable {
        case ready
        case notReady
        case unavailable
    }

    enum File: Equatable, Sendable {
        case missing
        case inaccessible
        case present(mode: Int, isRegularFile: Bool)

        /// Follows symlinks, and tells a missing file from one in a folder this process cannot enter.
        init(path: String) {
            var info = stat()
            if stat(path, &info) == 0 {
                self = .present(mode: Int(info.st_mode & 0o7777), isRegularFile: info.st_mode & S_IFMT == S_IFREG)
            } else {
                self = errno == ENOENT || errno == ENOTDIR ? .missing : .inaccessible
            }
        }

        var isRegularFile: Bool {
            if case .present(_, true) = self { true } else { false }
        }

        var isExposed: Bool {
            if case .present(let mode, true) = self { mode != 0o600 } else { false }
        }

        var label: String {
            switch self {
            case .missing: "missing"
            case .inaccessible: "unknown"
            case .present(let mode, true): String(format: "%04o", mode)
            case .present(let mode, false): String(format: "%04o", mode) + " (not a regular file)"
            }
        }
    }

    /// The database and the SQLite files beside it, which hold dictated text too.
    struct Files: Equatable, Sendable {
        let resolvedURL: URL
        let database: File
        let wal: File
        let shm: File

        init(databaseURL: URL) {
            // SQLite puts the sidecars next to the backing file, not next to a symlink.
            resolvedURL = databaseURL.resolvingSymlinksInPath()
            database = File(path: resolvedURL.path)
            wal = File(path: resolvedURL.path + "-wal")
            shm = File(path: resolvedURL.path + "-shm")
        }

        var exposedPaths: [String] {
            [(database, ""), (wal, "-wal"), (shm, "-shm")]
                .filter { $0.0.isExposed }.map { resolvedURL.path + $0.1 }
        }
    }

    let appName: String
    let bundleIdentifier: String
    let databaseURL: URL
    let files: Files
    let schemaStatus: SchemaStatus
    let policy: DictationHistoryPolicy?
    let embeddingStatus: EmbeddingStatus

    var isHealthy: Bool {
        files.exposedPaths.isEmpty && schemaStatus == .ok && policy?.agentsCanRead == true
    }

    func rendered() -> String {
        var lines: [String] = [
            "status: \(isHealthy ? "ok" : "error")",
            "app: \(appName) (\(bundleIdentifier))",
            "database: \(databaseURL.path)",
            permissionsLine(),
            "sidecars: wal=\(files.wal.label) shm=\(files.shm.label)"
        ]
        lines.append(contentsOf: schemaLines())
        if let policy {
            lines.append(contentsOf: policyLines(policy))
        }
        lines.append(embeddingLine())
        return lines.joined(separator: "\n")
    }

    private func permissionsLine() -> String {
        let line = "permissions: \(files.database.label)"
        let exposed = files.exposedPaths
        if exposed.isEmpty { return line }
        // Resolved paths are absolute, and chmod on macOS reads "--" after the mode as a file.
        let targets = exposed.map(DictationMCPConfigRenderer.shellQuote).joined(separator: " ")
        return line + " (expected 0600; run: chmod 600 \(targets))"
    }

    private func schemaLines() -> [String] {
        switch schemaStatus {
        case .ok:
            return ["schema: ok"]
        case .notCreated:
            return [
                "schema: notCreated",
                "remediation: Open \(appName) once to create its dictation history."
            ]
        case .needsReopen:
            return [
                "schema: needsReopen",
                "remediation: Open \(appName) once so companion WAL files are ready for read-only access."
            ]
        case .symbolicLink:
            return [
                "schema: symbolicLink",
                "remediation: Replace the symbolic link with the folder or file it points to."
            ]
        case .versionMismatch(.needsUpgrade):
            return [
                "schema: versionMismatch (needsUpgrade)",
                "remediation: Open \(appName) to upgrade the dictation history schema."
            ]
        case .versionMismatch(.newerSchema):
            return [
                "schema: versionMismatch (newerSchema)",
                "remediation: Use the helper inside the newer \(appName) that saved this dictation history."
            ]
        case .unreadable:
            let detail = files.database.isRegularFile
                ? "file could not be opened as a readable Secreteo history"
                : "path is not a regular file"
            return [
                "schema: unreadable",
                "remediation: \(detail)."
            ]
        case .inaccessible(let folder):
            return [
                "schema: inaccessible",
                "remediation: Give this process access to the folder \(folder.path)."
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
            "remediation: Open \(appName) → Settings → History and turn on \(switches.joined(separator: " and "))."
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
    /// Opens the database read-only, as the server does, so SQLite may recreate a missing `-shm` file.
    static func inspect(
        databaseURL: URL,
        executable: URL,
        embedding: (any DictationTextEmbedding)?
    ) async -> DictationMCPDiagnosticReport {
        let app = DictationMCPCommand.appBundle(containing: executable)
        let files = DictationMCPDiagnosticReport.Files(databaseURL: databaseURL)
        let (schemaStatus, policy) = await inspectStore(databaseURL: databaseURL, files: files)
        return DictationMCPDiagnosticReport(
            appName: app?.bundleURL.deletingPathExtension().lastPathComponent ?? "Secreteo",
            bundleIdentifier: DictationMCPCommand.bundleIdentifier(executable: executable),
            databaseURL: databaseURL,
            files: files,
            schemaStatus: schemaStatus,
            policy: policy,
            embeddingStatus: await inspectEmbedding(embedding))
    }

    private static func inspectStore(
        databaseURL: URL,
        files: DictationMCPDiagnosticReport.Files
    ) async -> (DictationMCPDiagnosticReport.SchemaStatus, DictationHistoryPolicy?) {
        switch files.database {
        case .missing: break
        case .inaccessible: return (.inaccessible(folder: closedFolder(above: files.resolvedURL)), nil)
        case .present(_, let isRegularFile):
            guard isRegularFile else { return (.unreadable, nil) }
        }
        do {
            let store = try DictationStore.openForReading(at: databaseURL)
            return (.ok, try await store.dictationHistoryPolicy())
        } catch DictationStoreError.notCreated {
            return (.notCreated, nil)
        } catch DictationStoreError.needsReopen {
            return (.needsReopen, nil)
        } catch DictationStoreError.symbolicLink {
            return (.symbolicLink, nil)
        } catch DictationStoreError.needsUpgrade {
            return (.versionMismatch(.needsUpgrade), nil)
        } catch DictationStoreError.newerSchema {
            return (.versionMismatch(.newerSchema), nil)
        } catch {
            // Never surface raw SQLite or OS error text because paths or fragments may carry unexpected content.
            return (.unreadable, nil)
        }
    }

    /// The nearest folder that can be seen is the one that cannot be entered.
    private static func closedFolder(above url: URL) -> URL {
        var folder = url.deletingLastPathComponent()
        while folder.path != "/", DictationMCPDiagnosticReport.File(path: folder.path) == .inaccessible {
            folder.deleteLastPathComponent()
        }
        return folder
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
