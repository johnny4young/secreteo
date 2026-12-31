import Foundation
import os

/// Optional behavioral hints exposed to MCP clients (protocol revisions >= 2025-03-26).
public struct MCPToolAnnotations: Sendable, Equatable {
    public let title: String?
    public let readOnlyHint: Bool?
    public let destructiveHint: Bool?
    public let idempotentHint: Bool?
    public let openWorldHint: Bool?

    public init(
        title: String? = nil,
        readOnlyHint: Bool? = nil,
        destructiveHint: Bool? = nil,
        idempotentHint: Bool? = nil,
        openWorldHint: Bool? = nil
    ) {
        self.title = title
        self.readOnlyHint = readOnlyHint
        self.destructiveHint = destructiveHint
        self.idempotentHint = idempotentHint
        self.openWorldHint = openWorldHint
    }

    public static let readOnly = Self(
        readOnlyHint: true,
        destructiveHint: false,
        idempotentHint: true,
        openWorldHint: false
    )

    fileprivate var dictionary: [String: Any] {
        var result: [String: Any] = [:]
        if let title { result["title"] = title }
        if let readOnlyHint { result["readOnlyHint"] = readOnlyHint }
        if let destructiveHint { result["destructiveHint"] = destructiveHint }
        if let idempotentHint { result["idempotentHint"] = idempotentHint }
        if let openWorldHint { result["openWorldHint"] = openWorldHint }
        return result
    }
}

/// Output of one MCP tool invocation: the human-readable text block plus optional
/// JSON-encoded `structuredContent` for clients that negotiate modern protocol versions.
public struct MCPToolResult: Sendable, Equatable {
    public let text: String
    /// Raw JSON object data for `structuredContent` (must decode to a JSON object).
    public let structuredContentJSON: Data?
    /// Guidance the structured content cannot carry, sent as its own block beside the JSON.
    public let notice: String?

    public init(text: String, structuredContentJSON: Data? = nil, notice: String? = nil) {
        self.text = text
        self.structuredContentJSON = structuredContentJSON
        self.notice = notice
    }
}

/// One tool exposed over MCP. The handler receives the raw `arguments`
/// JSON and returns the result — tools decode their own arguments with
/// small Codable structs, keeping this layer free of any storage knowledge.
public struct MCPTool: Sendable {
    public let name: String
    public let title: String?
    public let description: String
    /// JSON Schema for the arguments, as a raw JSON string.
    public let inputSchema: String
    /// Optional JSON Schema for `structuredContent`, as a raw JSON string.
    public let outputSchema: String?
    public let annotations: MCPToolAnnotations?
    public let handler: @Sendable (Data) async throws -> String
    public let resultHandler: @Sendable (Data) async throws -> MCPToolResult

    public init(
        name: String,
        title: String? = nil,
        description: String,
        inputSchema: String,
        outputSchema: String? = nil,
        annotations: MCPToolAnnotations? = nil,
        handler: @escaping @Sendable (Data) async throws -> String
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.outputSchema = outputSchema
        self.annotations = annotations
        self.handler = handler
        self.resultHandler = { data in MCPToolResult(text: try await handler(data)) }
    }

    public static func structured(
        name: String,
        title: String? = nil,
        description: String,
        inputSchema: String,
        outputSchema: String? = nil,
        annotations: MCPToolAnnotations? = nil,
        handler: @escaping @Sendable (Data) async throws -> MCPToolResult
    ) -> MCPTool {
        MCPTool(
            name: name,
            title: title,
            description: description,
            inputSchema: inputSchema,
            outputSchema: outputSchema,
            annotations: annotations,
            resultHandler: handler)
    }

    private init(
        name: String,
        title: String?,
        description: String,
        inputSchema: String,
        outputSchema: String?,
        annotations: MCPToolAnnotations?,
        resultHandler: @escaping @Sendable (Data) async throws -> MCPToolResult
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.outputSchema = outputSchema
        self.annotations = annotations
        self.handler = { data in try await resultHandler(data).text }
        self.resultHandler = resultHandler
    }
}

/// Minimal MCP server over newline-delimited JSON-RPC 2.0 (the stdio
/// transport): `initialize`, `server/discover`, `ping`, `tools/list`,
/// `tools/call`. Local by construction — it only ever talks through the
/// pipes of the process that spawned it.
public final class MCPServer: Sendable {
    /// Supported protocol versions, newest first. 2025-03-26 is left out because it requires JSON-RPC batches.
    public static let supportedProtocolVersions = [
        "2026-07-28",
        "2025-11-25",
        "2025-06-18",
        "2024-11-05"
    ]
    /// The stateless revision: no `initialize`, and every request names its version and capabilities in `_meta`.
    public static let protocolVersion = supportedProtocolVersions[0]
    /// Versions an `initialize` handshake can select.
    static let legacyProtocolVersions = Array(supportedProtocolVersions.dropFirst())
    static let protocolVersionMetaKey = "io.modelcontextprotocol/protocolVersion"
    static let clientCapabilitiesMetaKey = "io.modelcontextprotocol/clientCapabilities"
    static let serverInfoMetaKey = "io.modelcontextprotocol/serverInfo"
    /// Maximum incoming JSON-RPC line size in UTF-8 bytes (1 MiB).
    public static let maxLineBytes = 1_048_576
    static let unsupportedProtocolVersionErrorCode = -32022
    /// The tool list never changes while the process runs, but it describes this user's own server.
    static func cacheableFields() -> [String: Any] { ["ttlMs": 3_600_000, "cacheScope": "private"] }

    private let serverName: String
    private let serverVersion: String
    /// Optional guidance surfaced to clients in `initialize` and `server/discover`.
    private let instructions: String?
    private let tools: [MCPTool]
    private let negotiatedVersion = OSAllocatedUnfairLock<String?>(initialState: nil)

    public init(
        serverName: String = "secreteo",
        serverVersion: String = "0.1.0",
        instructions: String? = nil,
        tools: [MCPTool]
    ) {
        self.serverName = serverName
        self.serverVersion = serverVersion
        self.instructions = instructions
        self.tools = tools
    }

    /// Handles one incoming line. Returns the response JSON line, or nil
    /// for notifications (and empty lines), which get no response.
    public func handleLine(_ line: String) async -> String? {
        guard line.utf8.count <= Self.maxLineBytes else {
            return encode(error: -32600, message: "request too large", id: NSNull())
        }
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        guard let parsed = try? JSONSerialization.jsonObject(
            with: Data(trimmed.utf8), options: [.fragmentsAllowed]
        ) else {
            return encode(error: -32700, message: "parse error", id: NSNull())
        }
        // Valid JSON that is not an object, such as a batch array, is a request this server does not take.
        guard let message = parsed as? [String: Any] else {
            return encode(error: -32600, message: "invalid request", id: NSNull())
        }

        let id = message["id"]
        // JSONSerialization raises, not throws, on an id it cannot write, such as -1e400 read as infinity.
        if let id, !JSONSerialization.isValidJSONObject([id]) {
            return encode(error: -32600, message: "invalid request", id: NSNull())
        }
        guard let method = message["method"] as? String else {
            return encode(error: -32600, message: "invalid request", id: id ?? NSNull())
        }
        // Notifications (no id) never get a response.
        guard let id else { return nil }

        let params = message["params"] as? [String: Any] ?? [:]
        return await dispatchRequest(method: method, params: params, id: id)
    }

    private func dispatchRequest(method: String, params: [String: Any], id: Any) async -> String {
        // The handshake selects a legacy version whatever _meta says.
        if method == "initialize" {
            return await dispatch(method: method, params: params, requestVersion: "", id: id)
        }
        switch resolveMetaProtocolVersion(from: params) {
        case .unsupported(let rawVersion):
            return encode(
                error: Self.unsupportedProtocolVersionErrorCode,
                message: "Unsupported protocol version",
                data: ["supported": Self.supportedProtocolVersions, "requested": rawVersion],
                id: id)
        case .supported(let version?):
            let meta = params["_meta"] as? [String: Any]
            if version == Self.protocolVersion, !(meta?[Self.clientCapabilitiesMetaKey] is [String: Any]) {
                return encode(error: -32602, message: "missing \(Self.clientCapabilitiesMetaKey)", id: id)
            }
            return await dispatch(method: method, params: params, requestVersion: version, id: id)
        case .supported(nil):
            if method == "server/discover" {
                return encode(error: -32602, message: "missing \(Self.protocolVersionMetaKey)", id: id)
            }
            // Without _meta the request is a legacy one: the handshake's version, or the oldest.
            let version = negotiatedVersion.withLock { $0 } ?? Self.legacyProtocolVersions.last ?? Self.protocolVersion
            return await dispatch(method: method, params: params, requestVersion: version, id: id)
        }
    }

    private func dispatch(
        method: String,
        params: [String: Any],
        requestVersion: String,
        id: Any
    ) async -> String {
        switch method {
        case "initialize":
            let chosen = negotiateVersion(requested: params["protocolVersion"] as? String)
            negotiatedVersion.withLock { $0 = chosen }
            return encode(result: initializeResult(protocolVersion: chosen), id: id)

        case "server/discover":
            return encode(result: discoverResult(), version: requestVersion, id: id)

        case "ping":
            return encode(result: [String: Any](), version: requestVersion, id: id)

        case "tools/list":
            return encode(result: toolsListResult(protocolVersion: requestVersion), version: requestVersion, id: id)

        case "tools/call":
            return await callTool(params: params, protocolVersion: requestVersion, id: id)

        default:
            return encode(error: -32601, message: "method not found: \(method)", id: id)
        }
    }

    private enum MetaProtocolVersion {
        case supported(String?)
        case unsupported(String)
    }

    private func resolveMetaProtocolVersion(from params: [String: Any]) -> MetaProtocolVersion {
        guard let meta = params["_meta"] as? [String: Any],
              let raw = meta[Self.protocolVersionMetaKey]
        else {
            return .supported(nil)
        }
        guard let version = raw as? String,
              Self.supportedProtocolVersions.contains(version)
        else {
            return .unsupported(String(describing: raw))
        }
        return .supported(version)
    }

    private func negotiateVersion(requested: String?) -> String {
        let legacy = Self.legacyProtocolVersions
        let newest = legacy.first ?? Self.protocolVersion
        guard let requested else { return newest }
        return legacy.first { $0 <= requested } ?? legacy.last ?? newest
    }

    private static func supportsToolAnnotations(_ version: String) -> Bool {
        version >= "2025-03-26"
    }

    private static func supportsRichToolMetadata(_ version: String) -> Bool {
        version >= "2025-06-18"
    }

    private func toolsListResult(protocolVersion: String) -> [String: Any] {
        let includeAnnotations = Self.supportsToolAnnotations(protocolVersion)
        let includeRichMetadata = Self.supportsRichToolMetadata(protocolVersion)
        let list = tools.map { tool -> [String: Any] in
            let schema =
                (try? JSONSerialization.jsonObject(with: Data(tool.inputSchema.utf8)))
                as? [String: Any] ?? ["type": "object"]
            var entry: [String: Any] = [
                "name": tool.name,
                "description": tool.description,
                "inputSchema": schema
            ]
            if includeAnnotations, let annotations = tool.annotations {
                let dict = annotations.dictionary
                if !dict.isEmpty { entry["annotations"] = dict }
            }
            if includeRichMetadata {
                if let title = tool.title {
                    entry["title"] = title
                }
                if let outputSchema = tool.outputSchema,
                   let parsed = (try? JSONSerialization.jsonObject(with: Data(outputSchema.utf8))) as? [String: Any] {
                    entry["outputSchema"] = parsed
                }
            }
            return entry
        }
        var result: [String: Any] = ["tools": list]
        if protocolVersion == Self.protocolVersion { result.merge(Self.cacheableFields()) { $1 } }
        return result
    }

    private func callTool(params: [String: Any], protocolVersion: String, id: Any) async -> String {
        guard
            let name = params["name"] as? String,
            let tool = tools.first(where: { $0.name == name })
        else {
            return encode(error: -32602, message: "unknown tool", id: id)
        }
        let rawArguments = params["arguments"]
        if let rawArguments,
           !(rawArguments is [String: Any]) || !JSONSerialization.isValidJSONObject(rawArguments) {
            return encode(error: -32602, message: "invalid arguments", id: id)
        }
        let arguments = rawArguments as? [String: Any] ?? [:]
        let argumentsData =
            (try? JSONSerialization.data(withJSONObject: arguments)) ?? Data("{}".utf8)
        do {
            let toolResult = try await tool.resultHandler(argumentsData)
            var payload: [String: Any] = [
                "content": [["type": "text", "text": toolResult.text]],
                "isError": false
            ]
            if Self.supportsRichToolMetadata(protocolVersion) {
                if let structuredData = toolResult.structuredContentJSON {
                    guard let structured = (try? JSONSerialization.jsonObject(with: structuredData))
                        as? [String: Any] else {
                        return toolErrorResult("invalid structured content", version: protocolVersion, id: id)
                    }
                    payload["structuredContent"] = structured
                    // Clients that read only text get the same JSON, as the spec recommends.
                    payload["content"] = [toolResult.notice, String(bytes: structuredData, encoding: .utf8)]
                        .compactMap { $0 }.map { ["type": "text", "text": $0] }
                } else if tool.outputSchema != nil {
                    return toolErrorResult("missing structured content", version: protocolVersion, id: id)
                }
            }
            return encode(result: payload, version: protocolVersion, id: id)
        } catch {
            return toolErrorResult("error: \(error.localizedDescription)", version: protocolVersion, id: id)
        }
    }

    private func toolErrorResult(_ message: String, version: String, id: Any) -> String {
        encode(result: [
            "content": [["type": "text", "text": message]],
            "isError": true
        ], version: version, id: id)
    }

    // MARK: - JSON-RPC envelopes

    private func initializeResult(protocolVersion: String) -> [String: Any] {
        var result: [String: Any] = [
            "protocolVersion": protocolVersion,
            "capabilities": ["tools": [String: Any]()],
            "serverInfo": ["name": serverName, "version": serverVersion]
        ]
        if let instructions {
            result["instructions"] = instructions
        }
        return result
    }

    private func discoverResult() -> [String: Any] {
        var result: [String: Any] = [
            "supportedVersions": Self.supportedProtocolVersions,
            "capabilities": ["tools": [String: Any]()],
            "_meta": [Self.serverInfoMetaKey: ["name": serverName, "version": serverVersion]]
        ]
        result.merge(Self.cacheableFields()) { $1 }
        if let instructions {
            result["instructions"] = instructions
        }
        return result
    }

    private func encode(result: [String: Any], id: Any) -> String {
        encodeEnvelope(["jsonrpc": "2.0", "id": id, "result": result])
    }

    /// Results served on the stateless revision must say they are complete.
    private func encode(result: [String: Any], version: String, id: Any) -> String {
        var result = result
        if version == Self.protocolVersion { result["resultType"] = "complete" }
        return encode(result: result, id: id)
    }

    private func encode(error code: Int, message: String, data: [String: Any]? = nil, id: Any) -> String {
        var errorPayload: [String: Any] = ["code": code, "message": message]
        if let data { errorPayload["data"] = data }
        return encodeEnvelope(["jsonrpc": "2.0", "id": id, "error": errorPayload])
    }

    private func encodeEnvelope(_ envelope: [String: Any]) -> String {
        guard
            let data = try? JSONSerialization.data(withJSONObject: envelope),
            let text = String(data: data, encoding: .utf8)
        else {
            return #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"internal error"}}"#
        }
        return text
    }

    func handleFrame(_ frame: MCPStdioLineReader.Line) async -> String? {
        switch frame {
        case .text(let line):
            return await handleLine(line)
        case .tooLarge:
            return encode(error: -32600, message: "request too large", id: NSNull())
        case .invalidUTF8:
            return encode(error: -32700, message: "parse error", id: NSNull())
        }
    }
}
