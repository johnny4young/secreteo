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
        var trimmed = Substring(host)
        if trimmed.last == "." { trimmed = trimmed.dropLast() }
        guard !trimmed.isEmpty, trimmed.utf8.count <= 253 else { return false }
        if trimmed == "localhost" { return true }
        let suffix = ".localhost"
        guard trimmed.hasSuffix(suffix) else { return false }
        let prefix = trimmed.dropLast(suffix.count)
        guard !prefix.isEmpty else { return false }
        return prefix.split(separator: ".", omittingEmptySubsequences: false).allSatisfy(isValidDomainLabel)
    }

    private static func isValidDomainLabel(_ label: Substring) -> Bool {
        let bytes = Array(label.utf8)
        guard !bytes.isEmpty, bytes.count <= 63 else { return false }
        let hyphen = UInt8(ascii: "-")
        guard bytes.first != hyphen, bytes.last != hyphen else { return false }
        return bytes.allSatisfy { byte in
            (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
                || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
                || byte == hyphen
        }
    }

    private static func isLoopbackIPv4(_ host: String) -> Bool {
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4, octets.first == "127" else { return false }
        return octets.allSatisfy(isStrictDecimalOctet)
    }

    private static func isStrictDecimalOctet(_ octet: Substring) -> Bool {
        let bytes = octet.utf8
        guard !bytes.isEmpty, bytes.count <= 3 else { return false }
        if bytes.count > 1, bytes.first == UInt8(ascii: "0") { return false }
        guard bytes.allSatisfy({ $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }),
              let value = Int(octet)
        else { return false }
        return value <= 255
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
