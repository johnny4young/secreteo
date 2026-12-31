import Foundation
import XCTest

@testable import DictationAgents

final class MCPServerTests: XCTestCase {
    private func makeServer() -> MCPServer {
        MCPServer(tools: [
            MCPTool(
                name: "echo",
                description: "Echoes the input back.",
                inputSchema: #"{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}"#
            ) { data in
                struct Args: Decodable { var text: String }
                return "echo: \(try JSONDecoder().decode(Args.self, from: data).text)"
            },
            MCPTool(
                name: "boom",
                description: "Always fails.",
                inputSchema: #"{"type":"object"}"#
            ) { _ in
                throw NSError(
                    domain: "test", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "se rompió"])
            },
        ])
    }

    private func send(_ line: String, to server: MCPServer? = nil) async -> [String: Any]? {
        guard let response = await (server ?? makeServer()).handleLine(line) else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any]
    }

    func testInitializeHandshake() async {
        let server = makeServer()
        let legacy = await send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{}}}"#, to: server)
        let legacyResult = legacy?["result"] as? [String: Any]
        XCTAssertEqual(legacyResult?["protocolVersion"] as? String, "2024-11-05")
        let info = legacyResult?["serverInfo"] as? [String: Any]
        XCTAssertEqual(info?["name"] as? String, "secreteo")
        XCTAssertNotNil((legacyResult?["capabilities"] as? [String: Any])?["tools"])

        // 2025-03-26 needs JSON-RPC batches, so it falls back to the version before it.
        let mid20250326 = await send(#"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{}}}"#, to: makeServer())
        XCTAssertEqual((mid20250326?["result"] as? [String: Any])?["protocolVersion"] as? String, "2024-11-05")

        let mid = await send(#"{"jsonrpc":"2.0","id":3,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{}}}"#, to: makeServer())
        XCTAssertEqual((mid?["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")

        let between = await send(#"{"jsonrpc":"2.0","id":4,"method":"initialize","params":{"protocolVersion":"2025-05-01","capabilities":{}}}"#, to: makeServer())
        XCTAssertEqual((between?["result"] as? [String: Any])?["protocolVersion"] as? String, "2024-11-05")

        // The stateless revision has no handshake, so a handshake never selects it.
        for requested in [MCPServer.protocolVersion, "2099-01-01"] {
            let line = #"{"jsonrpc":"2.0","id":5,"method":"initialize","params":{"protocolVersion":"\#(requested)"}}"#
            let unknown = await send(line, to: makeServer())
            XCTAssertEqual((unknown?["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25")
        }
    }

    func testServerDiscoverAndMetaProtocolVersionValidation() async {
        let server = MCPServer(instructions: "Read-only server.", tools: [
            MCPTool.structured(
                name: "echo",
                title: "Echo Text",
                description: "Echoes.",
                inputSchema: #"{"type":"object"}"#,
                outputSchema: #"{"type":"object","properties":{"ok":{"type":"boolean"}},"required":["ok"]}"#,
                annotations: .readOnly,
                handler: { _ in
                    let data = try JSONSerialization.data(withJSONObject: ["ok": true])
                    return MCPToolResult(text: "ok", structuredContentJSON: data)
                })
        ])
        let modernMeta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}"#
        let discovered = await send(#"{"jsonrpc":"2.0","id":10,"method":"server/discover","params":{\#(modernMeta)}}"#, to: server)
        let result = discovered?["result"] as? [String: Any]
        XCTAssertEqual(result?["supportedVersions"] as? [String], MCPServer.supportedProtocolVersions)
        XCTAssertEqual(result?["instructions"] as? String, "Read-only server.")
        XCTAssertEqual(result?["resultType"] as? String, "complete")
        XCTAssertEqual(result?["cacheScope"] as? String, "private")
        XCTAssertNotNil(result?["ttlMs"] as? Int)
        let serverInfo = (result?["_meta"] as? [String: Any])?["io.modelcontextprotocol/serverInfo"] as? [String: Any]
        XCTAssertEqual(serverInfo?["name"] as? String, "secreteo")

        // Discovery names its version too, and a modern request without capabilities is malformed.
        let unsupportedDiscover = await send(
            #"{"jsonrpc":"2.0","id":15,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2099-01-01"}}}"#,
            to: server)
        XCTAssertEqual((unsupportedDiscover?["error"] as? [String: Any])?["code"] as? Int, -32022)
        let bareDiscover = await send(#"{"jsonrpc":"2.0","id":16,"method":"server/discover"}"#, to: server)
        XCTAssertEqual((bareDiscover?["error"] as? [String: Any])?["code"] as? Int, -32602)
        let noCapabilities = await send(
            #"{"jsonrpc":"2.0","id":17,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}"#,
            to: server)
        XCTAssertEqual((noCapabilities?["error"] as? [String: Any])?["code"] as? Int, -32602)

        // Stateless results say they are complete; the list is cacheable.
        let modernList = (await send(#"{"jsonrpc":"2.0","id":18,"method":"tools/list","params":{\#(modernMeta)}}"#, to: server))?["result"] as? [String: Any]
        XCTAssertEqual(modernList?["resultType"] as? String, "complete")
        XCTAssertNotNil(modernList?["ttlMs"] as? Int)
        let modernCall = (await send(
            #"{"jsonrpc":"2.0","id":19,"method":"tools/call","params":{"name":"echo","arguments":{},\#(modernMeta)}}"#,
            to: server))?["result"] as? [String: Any]
        XCTAssertEqual(modernCall?["resultType"] as? String, "complete")
        XCTAssertEqual((modernCall?["structuredContent"] as? [String: Any])?["ok"] as? Bool, true)

        let handshakeWithFutureMeta = await send(
            #"{"jsonrpc":"2.0","id":11,"method":"initialize","params":{"protocolVersion":"2024-11-05","_meta":{"io.modelcontextprotocol/protocolVersion":"2099-01-01"}}}"#,
            to: server)
        XCTAssertEqual((handshakeWithFutureMeta?["result"] as? [String: Any])?["protocolVersion"] as? String, "2024-11-05")

        // Per-request _meta overrides the negotiated 2024-11-05 version for tools/list and tools/call.
        let metaList = ((await send(
            #"{"jsonrpc":"2.0","id":12,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2025-11-25"}}}"#,
            to: server))?["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        XCTAssertEqual(metaList?.first?["title"] as? String, "Echo Text")
        let legacyList = (await send(
            #"{"jsonrpc":"2.0","id":20,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2025-11-25"}}}"#,
            to: server))?["result"] as? [String: Any]
        XCTAssertNil(legacyList?["resultType"], "a legacy result keeps its shape")
        let metaCall = (await send(
            #"{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"echo","arguments":{},"_meta":{"io.modelcontextprotocol/protocolVersion":"2025-11-25"}}}"#,
            to: server))?["result"] as? [String: Any]
        XCTAssertEqual((metaCall?["structuredContent"] as? [String: Any])?["ok"] as? Bool, true)

        let unsupportedMeta = await send(
            #"{"jsonrpc":"2.0","id":14,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2099-01-01"}}}"#,
            to: server)
        let error = unsupportedMeta?["error"] as? [String: Any]
        XCTAssertEqual(error?["code"] as? Int, -32022)
        let errorData = error?["data"] as? [String: Any]
        XCTAssertEqual(errorData?["supported"] as? [String], MCPServer.supportedProtocolVersions)
        XCTAssertEqual(errorData?["requested"] as? String, "2099-01-01")
    }

    func testRichToolMetadataAndStructuredContentRespectNegotiatedVersion() async {
        let server = MCPServer(tools: [
            MCPTool.structured(
                name: "echo",
                title: "Echo Text",
                description: "Echoes the input back.",
                inputSchema: #"{"type":"object","properties":{"text":{"type":"string"}},"required":["text"]}"#,
                outputSchema: #"{"type":"object","properties":{"echoed":{"type":"string"}},"required":["echoed"]}"#,
                annotations: .readOnly,
                handler: { data in
                    struct Args: Decodable { var text: String }
                    let text = try JSONDecoder().decode(Args.self, from: data).text
                    let structured = try JSONSerialization.data(withJSONObject: ["echoed": text])
                    return MCPToolResult(text: "echo: \(text)", structuredContentJSON: structured)
                }),
            MCPTool(
                name: "broken_structured",
                title: "Broken",
                description: "Declares outputSchema but returns no structured content.",
                inputSchema: #"{"type":"object"}"#,
                outputSchema: #"{"type":"object"}"#,
                handler: { _ in "text only" })
        ])

        // 2024-11-05 omits annotations, title, outputSchema, and structuredContent.
        _ = await send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}"#, to: server)
        let legacyTools = ((await send(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#, to: server))?["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        XCTAssertNil(legacyTools?.first?["annotations"])
        XCTAssertNil(legacyTools?.first?["title"])
        XCTAssertNil(legacyTools?.first?["outputSchema"])
        let legacyCall = (await send(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi"}}}"#, to: server))?["result"] as? [String: Any]
        XCTAssertNil(legacyCall?["structuredContent"])

        // 2025-03-26 falls back to 2024-11-05, so it omits annotations too.
        _ = await send(#"{"jsonrpc":"2.0","id":4,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#, to: server)
        let marchTools = ((await send(#"{"jsonrpc":"2.0","id":5,"method":"tools/list"}"#, to: server))?["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        XCTAssertNil(marchTools?.first?["annotations"])
        XCTAssertNil(marchTools?.first?["title"])
        XCTAssertNil(marchTools?.first?["outputSchema"])
        let marchCall = (await send(#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi"}}}"#, to: server))?["result"] as? [String: Any]
        XCTAssertNil(marchCall?["structuredContent"])

        // 2025-06-18+ publishes annotations, title, outputSchema, and structuredContent alongside text.
        _ = await send(#"{"jsonrpc":"2.0","id":7,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#, to: server)
        let modernTools = ((await send(#"{"jsonrpc":"2.0","id":8,"method":"tools/list"}"#, to: server))?["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        let annotations = modernTools?.first?["annotations"] as? [String: Any]
        XCTAssertEqual(modernTools?.first?["title"] as? String, "Echo Text")
        XCTAssertEqual(annotations?["readOnlyHint"] as? Bool, true)
        XCTAssertEqual(annotations?["destructiveHint"] as? Bool, false)
        XCTAssertEqual(annotations?["idempotentHint"] as? Bool, true)
        XCTAssertEqual(annotations?["openWorldHint"] as? Bool, false)
        XCTAssertNotNil(modernTools?.first?["outputSchema"])
        let modernCall = (await send(#"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hi"}}}"#, to: server))?["result"] as? [String: Any]
        XCTAssertEqual((modernCall?["structuredContent"] as? [String: Any])?["echoed"] as? String, "hi")
        XCTAssertEqual((modernCall?["content"] as? [[String: String]])?.map { $0["text"] }, [#"{"echoed":"hi"}"#])
        XCTAssertEqual((legacyCall?["content"] as? [[String: String]])?.map { $0["text"] }, ["echo: hi"])

        // A tool declaring outputSchema that fails to return structuredContent surfaces isError on >= 2025-06-18.
        let brokenCall = (await send(#"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"broken_structured","arguments":{}}}"#, to: server))?["result"] as? [String: Any]
        XCTAssertEqual(brokenCall?["isError"] as? Bool, true)
    }

    func testInitializeCarriesInstructionsOnlyWhenProvided() async {
        let bare = await send(
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}"#)
        XCTAssertNil(
            (bare?["result"] as? [String: Any])?["instructions"],
            "a server without instructions must not emit an empty field")

        let guided = MCPServer(instructions: "Read-only server.", tools: [])
        let line = await guided.handleLine(
            #"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{}}"#)
        let decoded = line
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        XCTAssertEqual(
            ((decoded?["result"] as? [String: Any])?["instructions"]) as? String,
            "Read-only server.")
    }

    func testNotificationsGetNoResponse() async {
        let response = await makeServer().handleLine(
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertNil(response)
        let empty = await makeServer().handleLine("   ")
        XCTAssertNil(empty)
    }

    func testToolsListExposesSchemas() async {
        let response = await send(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#)
        let tools = (response?["result"] as? [String: Any])?["tools"] as? [[String: Any]]
        XCTAssertEqual(tools?.count, 2)
        let echo = tools?.first { ($0["name"] as? String) == "echo" }
        let schema = echo?["inputSchema"] as? [String: Any]
        XCTAssertEqual(schema?["type"] as? String, "object")
        XCTAssertEqual((schema?["required"] as? [String])?.first, "text")
    }

    func testToolCallRoundTrip() async {
        let response = await send(
            #"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"echo","arguments":{"text":"hola"}}}"#)
        let result = response?["result"] as? [String: Any]
        let content = (result?["content"] as? [[String: Any]])?.first
        XCTAssertEqual(content?["text"] as? String, "echo: hola")
        XCTAssertEqual(result?["isError"] as? Bool, false)
    }

    func testToolErrorsSurfaceAsToolResults() async {
        let response = await send(
            #"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"boom","arguments":{}}}"#)
        let result = response?["result"] as? [String: Any]
        XCTAssertEqual(result?["isError"] as? Bool, true)
        let text = ((result?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        XCTAssertTrue(text.contains("se rompió"))
    }

    func testProtocolErrors() async {
        let unknownMethod = await send(#"{"jsonrpc":"2.0","id":5,"method":"resources/list"}"#)
        XCTAssertEqual(
            ((unknownMethod?["error"] as? [String: Any])?["code"] as? Int), -32601)

        let unknownTool = await send(
            #"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"nope"}}"#)
        XCTAssertEqual(((unknownTool?["error"] as? [String: Any])?["code"] as? Int), -32602)

        let garbage = await send("{not json")
        XCTAssertEqual(((garbage?["error"] as? [String: Any])?["code"] as? Int), -32700)

        let batch = await send(#"[{"jsonrpc":"2.0","id":7,"method":"ping"}]"#)
        XCTAssertEqual(
            ((batch?["error"] as? [String: Any])?["code"] as? Int), -32600, "valid JSON that is not a request")

        for scalar in ["42", #""ping""#, "true", "null"] {
            let response = await send(scalar)
            XCTAssertEqual(
                ((response?["error"] as? [String: Any])?["code"] as? Int), -32600,
                "valid JSON scalar \(scalar) must be invalid request, not parse error")
        }

        for badArguments in [#""2""#, "[1, 2]", "123", "null"] {
            let response = await send(
                #"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"echo","arguments":\#(badArguments)}}"#)
            XCTAssertEqual(
                ((response?["error"] as? [String: Any])?["code"] as? Int), -32602,
                "non-object arguments \(badArguments) must be rejected")
        }

        // A number past Double's range can parse as infinity, which JSONSerialization cannot write back.
        let huge = await send(
            #"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"echo","arguments":{"offset":-1e400}}}"#)
        XCTAssertEqual((huge?["error"] as? [String: Any])?["code"] as? Int, -32602)
        let hugeID = await send(#"{"jsonrpc":"2.0","id":-1e400,"method":"ping"}"#)
        XCTAssertEqual((hugeID?["error"] as? [String: Any])?["code"] as? Int, -32600)
        XCTAssertTrue(hugeID?["id"] is NSNull)
    }

    func testHandleLineEnforcesMaxLineBytes() async {
        let server = makeServer()

        // Exact 1 MiB valid JSON request succeeds.
        let prefix = #"{"jsonrpc":"2.0","id":1,"method":"ping","params":{"pad":""#
        let suffix = #""}}"#
        let exactPadLength = MCPServer.maxLineBytes - prefix.utf8.count - suffix.utf8.count
        let exactValid = prefix + String(repeating: "a", count: exactPadLength) + suffix
        XCTAssertEqual(exactValid.utf8.count, MCPServer.maxLineBytes)
        let exactResponse = await send(exactValid, to: server)
        XCTAssertEqual(exactResponse?["id"] as? Int, 1)
        XCTAssertNil(exactResponse?["error"])
        XCTAssertNotNil(exactResponse?["result"])

        // Exact 1 MiB non-JSON reaches JSON parsing and returns -32700 parse error.
        let exactGarbage = "{" + String(repeating: "x", count: MCPServer.maxLineBytes - 1)
        XCTAssertEqual(exactGarbage.utf8.count, MCPServer.maxLineBytes)
        let exactGarbageResponse = await send(exactGarbage, to: server)
        XCTAssertEqual((exactGarbageResponse?["error"] as? [String: Any])?["code"] as? Int, -32700)

        // 1 MiB + 1 byte is rejected with -32600 "request too large" and null id.
        let oversizedValid = prefix + String(repeating: "a", count: exactPadLength + 1) + suffix
        XCTAssertEqual(oversizedValid.utf8.count, MCPServer.maxLineBytes + 1)
        let oversizedResponse = await send(oversizedValid, to: server)
        let oversizedError = oversizedResponse?["error"] as? [String: Any]
        XCTAssertEqual(oversizedError?["code"] as? Int, -32600)
        XCTAssertEqual(oversizedError?["message"] as? String, "request too large")
        XCTAssertTrue(oversizedResponse?["id"] is NSNull)

        // Byte cap applies to UTF-8 byte length, not character count.
        let multibyteCount = MCPServer.maxLineBytes / 2 + 1
        let multibyteLine = String(repeating: "é", count: multibyteCount)
        XCTAssertLessThan(multibyteLine.count, MCPServer.maxLineBytes)
        XCTAssertGreaterThan(multibyteLine.utf8.count, MCPServer.maxLineBytes)
        let multibyteResponse = await send(multibyteLine, to: server)
        XCTAssertEqual((multibyteResponse?["error"] as? [String: Any])?["code"] as? Int, -32600)
        XCTAssertEqual((multibyteResponse?["error"] as? [String: Any])?["message"] as? String, "request too large")

        // Oversized whitespace is rejected rather than trimmed into an ignored empty line.
        let oversizedSpaces = String(repeating: " ", count: MCPServer.maxLineBytes + 1)
        let spacesResponse = await send(oversizedSpaces, to: server)
        XCTAssertEqual((spacesResponse?["error"] as? [String: Any])?["code"] as? Int, -32600)

        // Subsequent normal request succeeds.
        let followUp = await send(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#, to: server)
        XCTAssertEqual(followUp?["id"] as? Int, 2)
        XCTAssertNil(followUp?["error"])
    }

    func testStdioLineReaderHandlesBoundariesChunkSplitsInvalidUTF8AndEOF() {
        // Multi-byte UTF-8 ("é" = 0xC3 0xA9) split across chunks, CRLF, and EOF without newline.
        let chunks: [[UInt8]] = [
            Array("caf".utf8) + [0xC3],
            [0xA9, 0x0D, 0x0A, 0xFF, 0xFE, 0x0A],
            Array("last-no-newline".utf8)
        ]
        var index = 0
        var reader = MCPStdioLineReader(maxLineBytes: 32) {
            guard index < chunks.count else { return nil }
            defer { index += 1 }
            return chunks[index]
        }

        XCTAssertEqual(reader.nextLine(), .text("café"))
        XCTAssertEqual(reader.nextLine(), .invalidUTF8)
        XCTAssertEqual(reader.nextLine(), .text("last-no-newline"))
        XCTAssertNil(reader.nextLine())

        // Oversized line spanning multiple chunks drains through '\n' and resumes cleanly.
        let drainChunks: [[UInt8]] = [
            Array("12345".utf8),
            Array("67890".utf8),
            Array("abcdef\nok\n123456789".utf8)
        ]
        var drainIndex = 0
        var drainReader = MCPStdioLineReader(maxLineBytes: 8) {
            guard drainIndex < drainChunks.count else { return nil }
            defer { drainIndex += 1 }
            return drainChunks[drainIndex]
        }

        XCTAssertEqual(drainReader.nextLine(), .tooLarge)
        XCTAssertEqual(drainReader.nextLine(), .text("ok"))
        // Oversized line ending at EOF with no trailing newline emits tooLarge then nil.
        XCTAssertEqual(drainReader.nextLine(), .tooLarge)
        XCTAssertNil(drainReader.nextLine())

        // Invalid UTF-8 at EOF with no trailing newline emits invalidUTF8 then nil.
        var sentInvalid = false
        var eofInvalidReader = MCPStdioLineReader(maxLineBytes: 8) {
            guard !sentInvalid else { return nil }
            sentInvalid = true
            return [0x80, 0xC0]
        }
        XCTAssertEqual(eofInvalidReader.nextLine(), .invalidUTF8)
        XCTAssertNil(eofInvalidReader.nextLine())
    }
}
