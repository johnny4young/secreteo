import DictationKit
import DictationStore
import Foundation

/// `secreteo-mcp [--db <path>] | --doctor [--db <path>] | --print-config <client> [--db <path>]`.
/// Register it with e.g.
///
///     claude mcp add secreteo -- /Applications/Secreteo.app/Contents/Helpers/secreteo-mcp
public enum DictationMCPCommand {
    public static func run(arguments: [String], executable: URL) async -> Int32 {
        switch DictationMCPCLI.parse(arguments: arguments, executable: executable) {
        case .usage(let message):
            print(message)
            return DictationMCPCLI.exitUsage
        case .doctor(let databaseURL):
            let report = await DictationMCPDoctor.inspect(
                databaseURL: databaseURL, executable: executable, embedding: SystemSentenceEmbedding())
            print(report.rendered())
            return report.isHealthy ? DictationMCPCLI.exitOK : DictationMCPCLI.exitUnhealthy
        case .printConfig(let client, let explicitDatabaseURL):
            guard let rendered = DictationMCPConfigRenderer.render(
                client: client, executable: executable, databaseURL: explicitDatabaseURL)
            else {
                print("Failed to render MCP configuration.")
                return DictationMCPCLI.exitUnhealthy
            }
            print(rendered)
            return DictationMCPCLI.exitOK
        case .serve(let databaseURL):
            let server = MCPServer(
                serverName: "secreteo", serverVersion: version(executable: executable),
                instructions: DictationToolbox.serverInstructions,
                tools: DictationToolbox.tools(reader: .opening(
                    databaseURL, embedding: SystemSentenceEmbedding())))
            var reader = MCPStdioLineReader(fileDescriptor: STDIN_FILENO)
            await serve(server: server, reader: &reader) { response in
                print(response)
                fflush(stdout)
            }
            return DictationMCPCLI.exitOK
        }
    }

    static func serve(
        server: MCPServer,
        reader: inout MCPStdioLineReader,
        writeLine: (String) -> Void
    ) async {
        while let frame = reader.nextLine() {
            if let response = await server.handleFrame(frame) {
                writeLine(response)
            }
        }
    }

    static func databaseURL(executable: URL) -> URL {
        DictationStore.defaultURL(bundleIdentifier: bundleIdentifier(executable: executable))
    }

    static func bundleIdentifier(executable: URL) -> String {
        appBundle(containing: executable)?.bundleIdentifier ?? "com.johnny4young.secreteo"
    }

    /// The helper lives inside the app, so the Dev identity reads its own database.
    static func appBundle(containing executable: URL) -> Bundle? {
        var url = executable.resolvingSymlinksInPath().deletingLastPathComponent()
        while url.path != "/" {
            if url.pathExtension == "app" { return Bundle(url: url) }
            url.deleteLastPathComponent()
        }
        return nil
    }

    private static func version(executable: URL) -> String {
        appBundle(containing: executable)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "0.0.0"
    }
}

extension DictationAgentReader {
    /// Opens the app's database on the first call that finds it, so a client set up
    /// before Secreteo first ran starts working without a restart.
    static func opening(_ url: URL, embedding: (any DictationTextEmbedding)?) -> Self {
        let opener = StoreOpener(url: url)
        return Self(
            page: { filter, offset, limit in
                try await ReadDictationsForAgents(store: try await opener.store()).execute(
                    .init(filter: filter, offset: offset, limit: limit))
            },
            record: { try await ReadDictationForAgents(store: try await opener.store()).execute($0) },
            search: { filter, offset, limit in
                try await SearchDictationsForAgents(store: try await opener.store(), embedding: embedding).execute(
                    .init(filter: filter, offset: offset, limit: limit))
            })
    }
}

private actor StoreOpener {
    let url: URL
    private var opened: DictationStore?

    init(url: URL) {
        self.url = url
    }

    func store() throws -> DictationStore {
        if let opened { return opened }
        do {
            let store = try DictationStore.openForReading(at: url)
            opened = store
            return store
        } catch DictationStoreError.notCreated {
            throw DictationMCPError.notCreated
        } catch DictationStoreError.needsUpgrade, DictationStoreError.newerSchema {
            throw DictationMCPError.versionMismatch
        } catch DictationStoreError.needsReopen {
            throw DictationMCPError.needsReopen
        } catch DictationStoreError.symbolicLink {
            throw DictationMCPError.symbolicLink
        }
    }
}

enum DictationMCPError: Error, Equatable, LocalizedError {
    case notCreated
    case versionMismatch
    case needsReopen
    case symbolicLink

    var errorDescription: String? {
        switch self {
        case .notCreated: "Secreteo has not created its dictation history yet. Open Secreteo once."
        case .versionMismatch: "This helper and the Secreteo that saved the history are different versions."
        case .needsReopen: "Open Secreteo once so agents can read its dictation history."
        case .symbolicLink: "Secreteo does not read a dictation history through a symbolic link."
        }
    }
}
