import Foundation

/// Whether an outbound destination is provably loopback or may leave the Mac.
/// Unknown and private-network hosts are conservatively remote.
public enum DataEgressDestinationScope: String, Codable, Sendable {
    case localDevice = "local-device"
    case remote
}

public struct DataEgressDestination: Equatable, Sendable {
    public let url: URL
    public let scope: DataEgressDestinationScope

    public init(url: URL) {
        self.url = url
        scope = url.host.map(Self.scope(forHost:)) ?? .remote
    }

    /// Shared conservative host classifier for request validation.
    /// Unknown and private-network hosts remain remote. The host is compared
    /// as text, so a name is never resolved before the loopback check.
    public static func scope(forHost rawHost: String) -> DataEgressDestinationScope {
        let lower = rawHost.lowercased()
        if lower == "::1" || lower == "[::1]" { return .localDevice }
        if isLoopbackDomain(lower) || isLoopbackIPv4(lower) { return .localDevice }
        return .remote
    }

    private static func isLoopbackDomain(_ host: String) -> Bool {
        var labels = host.split(separator: ".", omittingEmptySubsequences: false)
        if labels.last?.isEmpty == true { labels.removeLast() }
        return labels.last == "localhost" && labels.allSatisfy(isDomainLabel)
    }

    private static func isDomainLabel(_ label: Substring) -> Bool {
        (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
            && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }

    /// Canonical decimal octets only: resolvers read `010` as octal and other spellings as names.
    private static func isLoopbackIPv4(_ host: String) -> Bool {
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.first == "127"
            && octets.allSatisfy { octet in UInt8(octet).map { String($0) == octet } == true }
    }
}

public struct DataEgressProviderDisclosure: Equatable, Sendable {
    public let providerID: String
    public let modelID: String?

    public init(providerID: String, modelID: String? = nil) {
        self.providerID = providerID
        self.modelID = modelID
    }
}

/// Content-free policy metadata for one Polish request. The dictated text travels only
/// in the request body.
public struct DataEgressRequest: Equatable, Sendable {
    public let destination: DataEgressDestination
    public let providerDisclosure: DataEgressProviderDisclosure

    public init(destination: DataEgressDestination, providerDisclosure: DataEgressProviderDisclosure) {
        self.destination = destination
        self.providerDisclosure = providerDisclosure
    }
}

public struct DataEgressResponse: Sendable {
    public let data: Data
    public let statusCode: Int

    public init(data: Data, statusCode: Int) {
        self.data = data
        self.statusCode = statusCode
    }
}

public enum DataEgressGatewayError: Error, Equatable, Sendable {
    case invalidMetadata(String)
    case nonHTTPResponse
    case responseTooLarge(actualBytes: Int, maximumBytes: Int)
    case remoteModelRefused(String)
    case modelNotInstalled(String)
    case unreadableModelList
}

/// The only transport for dictated text leaving the process.
public protocol DataEgressGateway: Sendable {
    func perform(
        _ networkRequest: URLRequest,
        metadata: DataEgressRequest
    ) async throws -> DataEgressResponse
}
