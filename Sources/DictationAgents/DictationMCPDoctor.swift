import DictationKit
import DictationStore
import Foundation

public enum DictationMCPClient: String, CaseIterable, Sendable {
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
            return .doctor(databaseURL: explicitURL ?? defaultDatabaseURL(executable: executable))
        case .printConfig(let client):
            return .printConfig(client: client, explicitDatabaseURL: explicitURL)
        case nil:
            return .serve(databaseURL: explicitURL ?? defaultDatabaseURL(executable: executable))
        }
    }

    static func defaultDatabaseURL(executable: URL) -> URL {
        let identifier = DictationMCPCommand.appBundle(containing: executable)?.bundleIdentifier
            ?? "com.johnny4young.secreteo"
        return DictationStore.defaultURL(bundleIdentifier: identifier)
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

    let appName: String
    let bundleIdentifier: String
    let databaseURL: URL
    let resolvedDatabaseURL: URL
    let fileExists: Bool
    let isRegularFile: Bool
    let permissions: Int?
    let permissionsOK: Bool
    let hasWAL: Bool
    let hasSHM: Bool
    let schemaStatus: SchemaStatus
    let historyEnabled: Bool?
    let agentsEnabled: Bool?
    let embeddingStatus: EmbeddingStatus

    var isHealthy: Bool {
        fileExists
            && isRegularFile
            && permissionsOK
            && schemaStatus == .ok
            && historyEnabled == true
            && agentsEnabled == true
    }

    func rendered() -> String {
        var lines: [String] = [
            "status: \(isHealthy ? "ok" : "error")",
            "app: \(appName) (\(bundleIdentifier))",
            "database: \(databaseURL.path)",
            permissionsLine(),
            "sidecars: wal=\(hasWAL ? "present" : "missing") shm=\(hasSHM ? "present" : "missing")"
        ]
        lines.append(contentsOf: schemaLines())
        if let historyEnabled, let agentsEnabled {
            lines.append(contentsOf: policyLines(historyEnabled: historyEnabled, agentsEnabled: agentsEnabled))
        }
        lines.append(embeddingLine())
        return lines.joined(separator: "\n")
    }

    private func permissionsLine() -> String {
        guard fileExists else { return "permissions: missing" }
        guard let permissions else { return "permissions: unknown" }
        let octal = String(format: "%04o", permissions)
        if !isRegularFile {
            return "permissions: \(octal) (not a regular file)"
        }
        if permissionsOK {
            return "permissions: \(octal)"
        }
        let target = DictationMCPConfigRenderer.shellQuote(resolvedDatabaseURL.path)
        return "permissions: \(octal) (expected 0600; run: chmod 600 -- \(target))"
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
            let detail = isRegularFile
                ? "file could not be opened as a readable Secreteo history"
                : "path is not a regular file"
            return [
                "schema: unreadable",
                "remediation: \(detail)."
            ]
        }
    }

    private func policyLines(historyEnabled: Bool, agentsEnabled: Bool) -> [String] {
        let header = "policy: history=\(historyEnabled ? "enabled" : "disabled") "
            + "agents=\(agentsEnabled ? "enabled" : "disabled")"
        if historyEnabled && agentsEnabled {
            return [header]
        }
        if !historyEnabled {
            return [
                header,
                "remediation: Open Secreteo → Settings → History and turn on "
                    + "\"Save Dictation History\" and \"Let Agents and Shortcuts Read History\"."
            ]
        }
        return [
            header,
            "remediation: Open Secreteo → Settings → History and turn on "
                + "\"Let Agents and Shortcuts Read History\"."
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
    private struct FileInspection {
        let resolvedURL: URL
        let exists: Bool
        let isRegularFile: Bool
        let permissions: Int?
        let hasWAL: Bool
        let hasSHM: Bool
        let statFailed: Bool
    }

    /// Reads file metadata, schema status, history consent, and embedding readiness without mutating anything.
    static func inspect(
        databaseURL: URL,
        executable: URL,
        embedding: (any DictationTextEmbedding)?
    ) async -> DictationMCPDiagnosticReport {
        let identity = appIdentity(executable: executable)
        let file = inspectFile(at: databaseURL)
        let embeddingStatus = await inspectEmbedding(embedding)
        let permissionsOK = file.isRegularFile && file.permissions == 0o600

        let (schemaStatus, historyEnabled, agentsEnabled) = await inspectStore(databaseURL: databaseURL, file: file)
        return DictationMCPDiagnosticReport(
            appName: identity.name,
            bundleIdentifier: identity.bundleIdentifier,
            databaseURL: databaseURL,
            resolvedDatabaseURL: file.resolvedURL,
            fileExists: file.exists,
            isRegularFile: file.isRegularFile,
            permissions: file.permissions,
            permissionsOK: permissionsOK,
            hasWAL: file.hasWAL,
            hasSHM: file.hasSHM,
            schemaStatus: schemaStatus,
            historyEnabled: historyEnabled,
            agentsEnabled: agentsEnabled,
            embeddingStatus: embeddingStatus)
    }

    private static func appIdentity(executable: URL) -> (name: String, bundleIdentifier: String) {
        guard let bundle = DictationMCPCommand.appBundle(containing: executable) else {
            return ("Secreteo", "com.johnny4young.secreteo")
        }
        let identifier = bundle.bundleIdentifier ?? "com.johnny4young.secreteo"
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? bundle.bundleURL.deletingPathExtension().lastPathComponent
        return (name, identifier)
    }

    private static func inspectFile(at databaseURL: URL) -> FileInspection {
        let manager = FileManager.default
        // Follow symlinks so permissions and sidecars reflect the backing file while output keeps the logical path.
        let resolvedURL = databaseURL.resolvingSymlinksInPath()
        let hasWAL = manager.fileExists(atPath: resolvedURL.path + "-wal")
        let hasSHM = manager.fileExists(atPath: resolvedURL.path + "-shm")
        guard manager.fileExists(atPath: resolvedURL.path) else {
            return FileInspection(
                resolvedURL: resolvedURL, exists: false, isRegularFile: false,
                permissions: nil, hasWAL: hasWAL, hasSHM: hasSHM, statFailed: false)
        }
        guard let attributes = try? manager.attributesOfItem(atPath: resolvedURL.path) else {
            return FileInspection(
                resolvedURL: resolvedURL, exists: true, isRegularFile: false,
                permissions: nil, hasWAL: hasWAL, hasSHM: hasSHM, statFailed: true)
        }
        let type = attributes[.type] as? FileAttributeType
        let rawMode = (attributes[.posixPermissions] as? NSNumber)?.intValue
        return FileInspection(
            resolvedURL: resolvedURL,
            exists: true,
            isRegularFile: type == .typeRegular,
            permissions: rawMode.map { $0 & 0o7777 },
            hasWAL: hasWAL,
            hasSHM: hasSHM,
            statFailed: false)
    }

    private static func inspectStore(
        databaseURL: URL,
        file: FileInspection
    ) async -> (DictationMCPDiagnosticReport.SchemaStatus, Bool?, Bool?) {
        guard file.exists else { return (.notCreated, nil, nil) }
        guard !file.statFailed, file.isRegularFile else { return (.unreadable, nil, nil) }
        do {
            let store = try DictationStore.openForReading(at: databaseURL)
            let policy = try await store.dictationHistoryPolicy()
            return (.ok, policy.isEnabled, policy.exposesToAgents)
        } catch DictationStoreError.notCreated {
            return (.notCreated, nil, nil)
        } catch DictationStoreError.needsReopen {
            return (.needsReopen, nil, nil)
        } catch DictationStoreError.needsUpgrade {
            return (.versionMismatch(.needsUpgrade), nil, nil)
        } catch DictationStoreError.newerSchema {
            return (.versionMismatch(.newerSchema), nil, nil)
        } catch {
            // Never surface raw SQLite or OS error text because paths or fragments may carry unexpected content.
            return (.unreadable, nil, nil)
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
    private static let safeShellScalars: Set<Unicode.Scalar> = {
        var chars = Set<Unicode.Scalar>()
        for range in [("A" as Unicode.Scalar)..."Z", "a"..."z", "0"..."9"] {
            for value in range.lowerBound.value...range.upperBound.value {
                if let scalar = Unicode.Scalar(value) { chars.insert(scalar) }
            }
        }
        for scalar in "_./:@%+=,-".unicodeScalars { chars.insert(scalar) }
        return chars
    }()

    static func render(client: DictationMCPClient, executable: URL, databaseURL: URL?) -> String? {
        let commandPath = commandPath(for: executable)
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

    private static func commandPath(for executable: URL) -> String {
        // Preserve bare executable names resolved through PATH instead of prefixing the current directory.
        if executable.baseURL != nil, !executable.relativePath.contains("/") {
            return executable.relativePath
        }
        return executable.standardizedFileURL.path
    }

    static func shellQuote(_ value: String) -> String {
        if !value.isEmpty, !value.hasPrefix("-"), value.unicodeScalars.allSatisfy({ safeShellScalars.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
