import Foundation

/// Sends one Polish request to a model on this Mac. Metadata is validated before
/// URLSession can observe the payload, and nothing is journaled.
public struct URLSessionDataEgressGateway: DataEgressGateway {
    static let maximumResponseBytes = 2 * 1_024 * 1_024
    let session: URLSession

    public init() {
        self.init(session: LoopbackURLSession.session)
    }

    init(session: URLSession) {
        self.session = session
    }

    public func perform(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) async throws -> DataEgressResponse {
        let (url, modelID) = try Self.validateRequest(networkRequest, metadata: metadata)
        try await enforceModelLocality(for: url, modelID: modelID)
        let (data, http) = try await LoopbackURLSession.perform(
            networkRequest, session: session, maximumBytes: Self.maximumResponseBytes)
        return DataEgressResponse(data: data, statusCode: http.statusCode)
    }

    static func validate(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) throws {
        _ = try validateRequest(networkRequest, metadata: metadata)
    }

    private static func validateRequest(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) throws -> (url: URL, modelID: String) {
        let url = try validateDestination(networkRequest, metadata: metadata)
        try validateProvider(metadata.providerDisclosure, for: url)
        let modelID = try validateDictationPolishRequest(networkRequest, metadata: metadata)
        return (url, modelID)
    }

    /// Refuses Ollama cloud/remote or missing models right before the POST body leaves the process.
    private func enforceModelLocality(for url: URL, modelID: String) async throws {
        let listed: [OllamaService.Model]
        if url.port == OllamaService.baseURL.port {
            guard let serviceBase = LocalOpenAIServerCatalog.ollamaServiceBaseURL(for: url) else {
                throw DataEgressGatewayError.unreadableModelList
            }
            do {
                listed = try await OllamaService.models(baseURL: serviceBase, session: session)
            } catch where error is URLError || error is CancellationError {
                throw error
            } catch {
                throw DataEgressGatewayError.unreadableModelList
            }
        } else {
            switch try await LocalOpenAIServerCatalog.probeOllamaTags(
                for: url, timeout: LocalOpenAIServerCatalog.ollamaTagsProbeTimeout, session: session) {
            case .notOllama:
                return
            case .ollamaModels(let models):
                listed = models
            }
        }
        guard let model = OllamaService.model(named: modelID, in: listed) else {
            throw DataEgressGatewayError.modelNotInstalled(modelID)
        }
        guard !model.isRemote else {
            throw DataEgressGatewayError.remoteModelRefused(modelID)
        }
    }

    private struct PostedModel: Decodable {
        let model: String
    }

    private static func validateDestination(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) throws -> URL {
        guard let url = networkRequest.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else {
            throw DataEgressGatewayError.invalidMetadata(
                "destination is not an HTTP endpoint")
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw DataEgressGatewayError.invalidMetadata("destination could not be parsed")
        }
        guard components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil
        else {
            throw DataEgressGatewayError.invalidMetadata(
                "destination must not contain credentials, query, or fragment")
        }
        guard metadata.destination == DataEgressDestination(url: url)
        else {
            throw DataEgressGatewayError.invalidMetadata(
                "destination does not match the network request")
        }
        return url
    }

    private static func validateProvider(
        _ disclosure: DataEgressProviderDisclosure,
        for url: URL
    ) throws {
        let providerID = disclosure.providerID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !providerID.isEmpty,
              providerID.caseInsensitiveCompare(url.host ?? "") == .orderedSame
        else {
            throw DataEgressGatewayError.invalidMetadata(
                "provider disclosure does not match the destination")
        }
    }

    private static func validateDictationPolishRequest(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) throws -> String {
        let modelID = metadata.providerDisclosure.modelID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard networkRequest.httpMethod == "POST",
              networkRequest.httpBody?.isEmpty == false,
              let modelID,
              !modelID.isEmpty
        else {
            throw DataEgressGatewayError.invalidMetadata(
                "Dictation polish egress requires a non-empty model POST")
        }
        guard metadata.destination.scope == .localDevice else {
            throw DataEgressGatewayError.invalidMetadata(
                "Dictation polish requires a loopback destination")
        }
        // Ollama runs the model named in the body, so it must be the one being checked.
        let body = networkRequest.httpBody.flatMap { try? JSONDecoder().decode(PostedModel.self, from: $0) }
        guard body?.model == modelID else {
            throw DataEgressGatewayError.invalidMetadata(
                "model disclosure does not match the request body")
        }
        guard !OllamaService.isRemoteModelName(modelID) else {
            throw DataEgressGatewayError.remoteModelRefused(modelID)
        }
        return modelID
    }
}

/// A validated endpoint cannot silently redirect dictated text to another
/// destination. A redirect is returned to the caller as the original 3xx response.
/// It stores nothing, so it is safe to share across threads.
final class DataEgressRedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
