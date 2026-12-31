import DictationKit
import DictationStore
import Foundation
import SpeechCore
import XCTest

@testable import DictationAgents

/// A client's whole conversation, one JSON-RPC line at a time, against the
/// server the helper assembles and a store that lives only in memory.
final class DictationMCPEndToEndTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let toolNames = ["list_dictations", "search_dictations", "get_dictation"]

    func testTheHandshakeStatesTheContractAndListsTheTools() async throws {
        let server = makeServer(try await populatedStore(sharing: true))

        let hello = try await result(server, id: 1, method: "initialize", params: ["capabilities": [String: Any]()])
        XCTAssertEqual(hello["protocolVersion"] as? String, "2025-11-25", "a handshake selects a legacy version")
        XCTAssertEqual(hello["instructions"] as? String, DictationToolbox.serverInstructions)
        XCTAssertNotNil((hello["capabilities"] as? [String: Any])?["tools"])

        let listed = try await result(server, id: 2, method: "tools/list")
        let tools = try XCTUnwrap(listed["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, toolNames)
        for tool in tools {
            let schema = try XCTUnwrap(tool["inputSchema"] as? [String: Any])
            XCTAssertEqual(schema["type"] as? String, "object")
            XCTAssertNotNil(schema["properties"] as? [String: Any])
            XCTAssertFalse((tool["description"] as? String ?? "").isEmpty)
            let annotations = try XCTUnwrap(tool["annotations"] as? [String: Any])
            XCTAssertEqual(annotations["readOnlyHint"] as? Bool, true)
            XCTAssertEqual(annotations["destructiveHint"] as? Bool, false)
            XCTAssertNotNil(tool["outputSchema"] as? [String: Any])
        }
    }

    func testGetDictationReturnsStructuredContentAlongsideText() async throws {
        let store = try await populatedStore(sharing: true)
        let server = makeServer(store)
        _ = try await result(
            server, id: 1, method: "initialize", params: ["protocolVersion": "2025-11-25"])
        let notes = try await store.dictationRecords(matching: .init(query: "notas"), limit: 1)
        let record = try XCTUnwrap(notes.first)

        let callResult = try await result(
            server, id: 2, method: "tools/call",
            params: ["name": "get_dictation", "arguments": ["id": record.id.rawValue.uuidString]])
        let structured = try XCTUnwrap(callResult["structuredContent"] as? [String: Any])
        XCTAssertEqual(structured["allowed"] as? Bool, true)
        XCTAssertEqual(structured["found"] as? Bool, true)
        let dictation = try XCTUnwrap(structured["dictation"] as? [String: Any])
        XCTAssertEqual(dictation["id"] as? String, record.id.rawValue.uuidString)
        XCTAssertEqual(dictation["text"] as? String, record.text)
        XCTAssertEqual(dictation["originalText"] as? String, record.originalText)
        let content = try XCTUnwrap(callResult["content"] as? [[String: String]])
        XCTAssertEqual(content.count, 1)
        let decoded = try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(content.first?["text"]).utf8))
        XCTAssertEqual(decoded as? NSDictionary, structured as NSDictionary)
    }

    func testStructuredAnswersStillSayHowToTurnAccessOn() async throws {
        let server = makeServer(try await populatedStore(sharing: false))
        _ = try await result(server, id: 1, method: "initialize", params: ["protocolVersion": "2025-11-25"])
        let answer = try await result(
            server, id: 2, method: "tools/call",
            params: ["name": "list_dictations", "arguments": [String: Any]()])
        let content = try XCTUnwrap(answer["content"] as? [[String: String]])
        XCTAssertEqual(content.map { $0["text"] }, [DictationToolbox.notAllowed, #"{"allowed":false}"#])
    }

    func testListAndSearchAnswerWithTheSavedDictations() async throws {
        let server = makeServer(try await populatedStore(sharing: true))

        let page = try await call(server, "list_dictations", ["limit": 2])
        XCTAssertFalse(page.isError)
        XCTAssertEqual(page.text.split(separator: "\n").first, "secreteo-dictations/1 total=3 range=1-2 next_offset=2")
        XCTAssertTrue(page.text.contains("No borres estas notas."))
        XCTAssertFalse(page.text.contains("Revisa la acción pendiente."), "the third dictation is on the next page")

        let rest = try await call(server, "list_dictations", ["offset": 2])
        XCTAssertTrue(rest.text.hasPrefix("secreteo-dictations/1 total=3 range=3-3 next_offset=none"))
        XCTAssertTrue(rest.text.contains("Revisa la acción pendiente."))

        let found = try await call(server, "search_dictations", ["query": "accion"])
        XCTAssertFalse(found.isError)
        XCTAssertTrue(found.text.hasPrefix("secreteo-dictations/1 total=1 range=1-1 next_offset=none by_meaning=0"))
        XCTAssertTrue(found.text.contains("Revisa la acción pendiente."))

        let filtered = try await call(
            server, "search_dictations", ["query": "report", "application": "Slack", "only_not_delivered": true])
        XCTAssertTrue(filtered.text.hasPrefix("secreteo-dictations/1 total=1"))
        let nothing = try await call(server, "search_dictations", ["query": "report", "application": "Mail"])
        XCTAssertTrue(nothing.text.hasPrefix("secreteo-dictations/1 total=0"))
        XCTAssertFalse(nothing.isError)
    }

    func testGetDictationAnswersAKnownAnUnknownAndAMalformedID() async throws {
        let store = try await populatedStore(sharing: true)
        let server = makeServer(store)
        let notes = try await store.dictationRecords(matching: .init(query: "notas"), limit: 1)
        let record = try XCTUnwrap(notes.first)
        let original = try XCTUnwrap(record.originalText)

        let known = try await call(server, "get_dictation", ["id": record.id.rawValue.uuidString])
        XCTAssertFalse(known.isError)
        XCTAssertEqual(known.text, DictationToolbox.detail(record))
        XCTAssertTrue(known.text.contains(original))

        let lowercased = try await call(server, "get_dictation", ["id": record.id.rawValue.uuidString.lowercased()])
        XCTAssertEqual(lowercased.text, known.text)

        let unknown = try await call(server, "get_dictation", ["id": UUID().uuidString])
        XCTAssertFalse(unknown.isError, "a missing dictation is an answer, not a failure")
        XCTAssertTrue(unknown.text.hasSuffix("No such dictation."))

        let malformed = try await call(server, "get_dictation", ["id": "not-a-uuid"])
        XCTAssertTrue(malformed.isError)
        XCTAssertTrue(malformed.text.contains(DictationToolbox.ToolboxError.badDictationID.localizedDescription))
        XCTAssertFalse(malformed.text.contains(record.text))
    }

    func testWronglyTypedOrMissingArgumentsAreToolErrorsAndNeverAFirstPage() async throws {
        let server = makeServer(try await populatedStore(sharing: true))
        let wrong: [(String, [String: Any])] = [
            ("list_dictations", ["offset": "2"]),
            ("list_dictations", ["limit": true]),
            ("search_dictations", [:]),
            ("search_dictations", ["query": 7]),
            ("get_dictation", [:]),
            ("get_dictation", ["id": 7])
        ]
        for (name, arguments) in wrong {
            let answer = try await call(server, name, arguments)
            XCTAssertTrue(answer.isError, "\(name) \(arguments)")
            XCTAssertFalse(answer.text.contains("secreteo-dictations/1"), "\(name) \(arguments)")
        }
    }

    func testLinesThatNeedNoAnswerGetNone() async throws {
        let server = makeServer(try await populatedStore(sharing: true))

        let notification = try line(method: "notifications/initialized")
        for silent in ["", "   ", "\n", notification] {
            let response = await server.handleLine(silent)
            XCTAssertNil(response, silent)
        }
        let call = try line(method: "tools/call", params: ["name": "list_dictations", "arguments": [String: Any]()])
        let unanswered = await server.handleLine(call)
        XCTAssertNil(unanswered, "a call without an id is a notification")
    }

    func testEveryToolAnswersHowToTurnAccessOnWhileTheHistoryIsNotShared() async throws {
        let store = try await populatedStore(sharing: false)
        let server = makeServer(store)
        let newest = try await store.dictationRecords(limit: 1)
        let id = try XCTUnwrap(newest.first).id.rawValue.uuidString
        let calls: [(String, [String: Any])] = [
            ("list_dictations", [:]), ("search_dictations", ["query": "notas"]), ("get_dictation", ["id": id])
        ]

        for (name, arguments) in calls {
            let answer = try await call(server, name, arguments)
            XCTAssertEqual(answer.text, DictationToolbox.notAllowed, name)
            XCTAssertFalse(answer.isError, name)
        }
        let listed = try await result(server, id: 9, method: "tools/list")
        XCTAssertEqual((listed["tools"] as? [[String: Any]])?.count, toolNames.count, "the tools stay listed")
    }

    func testStdioServeCapsOversizedFramesAndContinuesServing() async throws {
        let server = makeServer(try await populatedStore(sharing: true))

        var fds: [Int32] = [0, 0]
        XCTAssertEqual(Darwin.pipe(&fds), 0)
        let readFD = fds[0]
        let writeFD = fds[1]
        defer { _ = Darwin.close(readFD) }

        let firstResponseReady = DispatchSemaphore(value: 0)
        let pingLine = try line(id: 1, method: "ping") + "\n"
        let prefix = #"{"jsonrpc":"2.0","id":2,"method":"ping","params":{"pad":""#
        let suffix = #""}}"# + "\n"
        let exactUnderLine = prefix
            + String(repeating: "a", count: MCPServer.maxLineBytes - prefix.utf8.count - suffix.utf8.count)
            + suffix
        XCTAssertEqual(exactUnderLine.utf8.count - 1, MCPServer.maxLineBytes - 1)
        let oversizedLine = Array(repeating: UInt8(ascii: "x"), count: MCPServer.maxLineBytes + 4096) + [0x0A]
        let invalidUTF8Line: [UInt8] = [0xFF, 0xFE, 0x0A]
        let toolsListNoNewline = try line(id: 3, method: "tools/list")

        let writerFinished = Task<Void, Never> {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    defer {
                        _ = Darwin.close(writeFD)
                        continuation.resume()
                    }
                    Self.writeAll(Array(pingLine.utf8), to: writeFD)
                    // Verify the first frame is answered interactively before the pipe closes.
                    guard firstResponseReady.wait(timeout: .now() + 5) == .success else { return }
                    Self.writeAll(Array(exactUnderLine.utf8), to: writeFD)
                    Self.writeAll(oversizedLine, to: writeFD)
                    Self.writeAll(invalidUTF8Line, to: writeFD)
                    Self.writeAll(Array(toolsListNoNewline.utf8), to: writeFD)
                }
            }
        }

        var reader = MCPStdioLineReader(fileDescriptor: readFD)
        var rawResponses: [String] = []
        await DictationMCPCommand.serve(server: server, reader: &reader) { response in
            rawResponses.append(response)
            if rawResponses.count == 1 {
                firstResponseReady.signal()
            }
        }
        await writerFinished.value

        let decoded = try rawResponses.map { response in
            try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any])
        }
        XCTAssertEqual(decoded.count, 5)

        // 1: Interactive ping succeeds.
        XCTAssertEqual(decoded[0]["id"] as? Int, 1)
        XCTAssertNil(decoded[0]["error"])

        // 2: Line just under 1 MiB succeeds.
        XCTAssertEqual(decoded[1]["id"] as? Int, 2)
        XCTAssertNil(decoded[1]["error"])

        // 3: Oversized line returns -32600 "request too large" with null id.
        let oversizedError = try XCTUnwrap(decoded[2]["error"] as? [String: Any])
        XCTAssertEqual(oversizedError["code"] as? Int, -32600)
        XCTAssertEqual(oversizedError["message"] as? String, "request too large")
        XCTAssertTrue(decoded[2]["id"] is NSNull)

        // 4: Invalid UTF-8 line returns -32700 parse error with null id.
        let utf8Error = try XCTUnwrap(decoded[3]["error"] as? [String: Any])
        XCTAssertEqual(utf8Error["code"] as? Int, -32700)
        XCTAssertTrue(decoded[3]["id"] is NSNull)

        // 5: Subsequent tools/list with EOF and no trailing newline succeeds.
        XCTAssertEqual(decoded[4]["id"] as? Int, 3)
        XCTAssertNil(decoded[4]["error"])
        let tools = ((decoded[4]["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
        XCTAssertEqual(tools.compactMap { $0["name"] as? String }, toolNames)
    }

    private static func writeAll(_ bytes: [UInt8], to fileDescriptor: Int32) {
        bytes.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let count = Darwin.write(fileDescriptor, baseAddress.advanced(by: written), rawBuffer.count - written)
                if count > 0 {
                    written += count
                } else if count < 0 && errno == EINTR {
                    continue
                } else {
                    return
                }
            }
        }
    }

    // MARK: - Client

    private func makeServer(_ store: DictationStore) -> MCPServer {
        MCPServer(
            instructions: DictationToolbox.serverInstructions,
            tools: DictationToolbox.tools(reader: .local(store: store)))
    }

    private func line(id: Int? = nil, method: String, params: [String: Any]? = nil) throws -> String {
        var message: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if let id { message["id"] = id }
        if let params { message["params"] = params }
        let data = try JSONSerialization.data(withJSONObject: message)
        return try XCTUnwrap(String(data: data, encoding: .utf8))
    }

    private func result(
        _ server: MCPServer, id: Int, method: String, params: [String: Any]? = nil,
        file: StaticString = #filePath, line sourceLine: UInt = #line
    ) async throws -> [String: Any] {
        let request = try self.line(id: id, method: method, params: params)
        let answer = await server.handleLine(request)
        let text = try XCTUnwrap(answer, "\(method) got no response", file: file, line: sourceLine)
        let response = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], file: file, line: sourceLine)
        XCTAssertEqual(response["jsonrpc"] as? String, "2.0", file: file, line: sourceLine)
        XCTAssertEqual(response["id"] as? Int, id, "the response answers its request", file: file, line: sourceLine)
        XCTAssertNil(response["error"], file: file, line: sourceLine)
        return try XCTUnwrap(response["result"] as? [String: Any], file: file, line: sourceLine)
    }

    private func call(
        _ server: MCPServer, _ name: String, _ arguments: [String: Any],
        file: StaticString = #filePath, line: UInt = #line
    ) async throws -> (text: String, isError: Bool) {
        let result = try await result(
            server, id: 7, method: "tools/call", params: ["name": name, "arguments": arguments],
            file: file, line: line)
        let content = try XCTUnwrap(result["content"] as? [[String: Any]], file: file, line: line)
        XCTAssertEqual(content.count, 1, file: file, line: line)
        XCTAssertEqual(content.first?["type"] as? String, "text", file: file, line: line)
        return (
            try XCTUnwrap(content.first?["text"] as? String, file: file, line: line),
            try XCTUnwrap(result["isError"] as? Bool, file: file, line: line)
        )
    }

    private func populatedStore(sharing: Bool) async throws -> DictationStore {
        let store = try DictationStore.inMemory()
        let policy = try await store.setDictationHistoryPolicy(
            isEnabled: true, keepsOriginal: true, retentionDays: 30, exposesToAgents: sharing, at: now)
        let samples = [
            Sample(text: "No borres estas notas.", original: "eh no borres estas notas", app: "Notes"),
            Sample(text: "Send the report on Friday.", app: "Slack", delivery: .notDelivered),
            Sample(text: "Revisa la acción pendiente.", app: "Mail")
        ]
        for (offset, sample) in samples.enumerated() {
            _ = try await store.recordDictation(
                DictationRecord(
                    id: DictationRecordID(), createdAt: now.addingTimeInterval(Double(-offset) * 60),
                    duration: 3, text: sample.text, originalText: sample.original,
                    mode: sample.original == nil ? .literal : .clean,
                    language: nil, engine: "parakeet", applicationName: sample.app, applicationBundleID: nil,
                    delivery: sample.delivery),
                admittedGeneration: policy.generation, at: now)
        }
        return store
    }

    private struct Sample {
        let text: String
        var original: String?
        let app: String
        var delivery = DictationRecordDelivery.verified
    }
}
