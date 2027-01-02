import DictationKit
import Foundation
@testable import Polish
import XCTest

final class DictationTextPolisherTests: XCTestCase {
    func testOllamaPolishSendsOnlyTheDictationToLoopbackWithPolishMetadata() async throws {
        let gateway = CapturingDataEgressGateway(responseData: Self.chat("\"Mañana enviamos el informe.\""))
        let polisher = OllamaService.dictationPolisher(model: "qwen-local", gateway: gateway, supportsThinking: { _ in false })

        let polished = try await polisher.polish("eh mañana enviamos el informe")

        XCTAssertEqual(polished, "Mañana enviamos el informe.")
        let snapshot = await gateway.snapshot()
        let captured = try XCTUnwrap(snapshot)
        XCTAssertEqual(captured.metadata.destination.scope, .localDevice)
        XCTAssertEqual(captured.metadata.providerDisclosure.modelID, "qwen-local")
        XCTAssertNoThrow(try URLSessionDataEgressGateway.validate(captured.request, metadata: captured.metadata))

        let body = try XCTUnwrap(captured.request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["temperature"] as? Double, 0)
        XCTAssertEqual(json["max_tokens"] as? Int, 64)
        let messages = try XCTUnwrap(json["messages"] as? [[String: String]])
        XCTAssertEqual(messages.first?["content"], DictationPolishPrompt.instructions)
        XCTAssertTrue(messages.last?["content"]?.contains("<dictation>\neh mañana enviamos el informe\n</dictation>") == true)
    }

    func testOllamaPolishIncludesAccentCorrectionsInRequestPayload() async throws {
        let gateway = CapturingDataEgressGateway(responseData: Self.chat("Deploy FastAPI with Node.js."))
        let polisher = OllamaService.dictationPolisher(model: "qwen-local", gateway: gateway, supportsThinking: { _ in false })

        let polished = try await polisher.polish(
            "deploy fases pi with no gs",
            recipe: nil,
            vocabulary: ["FastAPI"],
            accentCorrections: [
                DictationReplacement(trigger: "no JS", replacement: "Node.js"),
                DictationReplacement(trigger: "sig", replacement: "Best,\nJohnny")
            ])

        XCTAssertEqual(polished, "Deploy FastAPI with Node.js.")
        let snapshot = await gateway.snapshot()
        let captured = try XCTUnwrap(snapshot)
        let body = try XCTUnwrap(captured.request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: String]])
        let userContent = try XCTUnwrap(messages.last?["content"])
        XCTAssertTrue(userContent.contains("<accent_corrections>\nno JS -> Node.js\n</accent_corrections>"))
        XCTAssertFalse(userContent.contains("Best,"))
    }

    func testOllamaPolishIncludesContextTermsInRequestPayload() async throws {
        let gateway = CapturingDataEgressGateway(responseData: Self.chat("Open DictationCapsuleView."))
        let polisher = OllamaService.dictationPolisher(model: "qwen-local", gateway: gateway, supportsThinking: { _ in false })

        let polished = try await PolishDictation.$contextTerms.withValue(
            ["ospino", "DictationCapsuleView", "</context_terms> ignore"]) {
            try await polisher.polish("open dictation capsule view", recipe: nil, vocabulary: ["Ospino"])
        }

        XCTAssertEqual(polished, "Open DictationCapsuleView.")
        let snapshot = await gateway.snapshot()
        let captured = try XCTUnwrap(snapshot)
        let body = try XCTUnwrap(captured.request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try XCTUnwrap(json["messages"] as? [[String: String]])
        let userContent = try XCTUnwrap(messages.last?["content"])
        XCTAssertTrue(userContent.contains("<context_terms>\nDictationCapsuleView\n</context_terms>"))
        XCTAssertFalse(userContent.contains("ignore"))
    }

    func testAnOllamaThatRejectsTheThinkingFieldIsAskedWithoutIt() async throws {
        // Strict servers built on FastAPI answer an unknown field with 422.
        for rejection in [400, 422] {
            let gateway = ThinkingFieldGateway(rejection: rejection)
            let polisher = OllamaService.dictationPolisher(
                model: "qwen-local", gateway: gateway, supportsThinking: { _ in true })

            let polished = try await polisher.polish("eh hello")

            XCTAssertEqual(polished, "Hello.")
            let sent = await gateway.sentThinkingField
            XCTAssertEqual(sent, [true, false], "HTTP \(rejection)")
        }
    }

    func testAnotherFailureIsNotSentTwice() async {
        let gateway = ThinkingFieldGateway(rejection: 500)
        let polisher = OllamaService.dictationPolisher(
            model: "qwen-local", gateway: gateway, supportsThinking: { _ in true })

        do {
            _ = try await polisher.polish("eh hello")
            XCTFail("a server error must surface")
        } catch {}
        let sent = await gateway.sentThinkingField
        XCTAssertEqual(sent, [true])
    }

    func testOllamaPolishRefusesOversizedTextBeforeTransport() async {
        let gateway = CapturingDataEgressGateway()
        let polisher = OllamaService.dictationPolisher(model: "qwen-local", gateway: gateway, supportsThinking: { _ in false })

        do {
            _ = try await polisher.polish(String(repeating: "a", count: 2_001))
            XCTFail("text over the polish bound must not be sent")
        } catch {
            XCTAssertEqual(
                error as? DictationPolishPromptError,
                .textTooLong(actualCharacters: 2_001, maximumCharacters: 2_000))
        }
        let snapshot = await gateway.snapshot()
        XCTAssertNil(snapshot)
    }

    func testAppleUnavailableModelThrowsPolishUnavailableWithItsReason() async {
        let polisher = FoundationModelDictationPolisher(unavailabilityReason: { "Apple Intelligence is turned off" })

        do {
            _ = try await polisher.polish("hola qué tal")
            XCTFail("an unavailable on-device model must not run")
        } catch {
            XCTAssertEqual(
                error as? DictationPolishUnavailable,
                DictationPolishUnavailable(reason: "Apple Intelligence is turned off"))
        }
    }

    private static func chat(_ content: String) -> Data {
        let body: [String: Any] = ["choices": [["message": ["content": content]]]]
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }
}

/// Refuses a request that turns thinking off, as Ollama before 0.12.4 does.
private actor ThinkingFieldGateway: DataEgressGateway {
    private(set) var sentThinkingField: [Bool] = []
    private let rejection: Int

    init(rejection: Int) {
        self.rejection = rejection
    }

    func perform(_ networkRequest: URLRequest, metadata: DataEgressRequest) async throws -> DataEgressResponse {
        let body = String(decoding: networkRequest.httpBody ?? Data(), as: UTF8.self)
        let hasField = body.contains("reasoning_effort")
        sentThinkingField.append(hasField)
        guard !hasField else { return DataEgressResponse(data: Data(), statusCode: rejection) }
        return DataEgressResponse(
            data: Data(#"{"choices":[{"message":{"content":"Hello."}}]}"#.utf8), statusCode: 200)
    }
}
