import Foundation

typealias ConfigSetHandler = @Sendable (ConfigSet) -> Void

typealias ConnectionRejectionHandler = @Sendable (ConfigDirectorError) -> Void

typealias TransportFactory = @Sendable (
    LiveConnectionMode,
    TransportOptions,
    @escaping ConfigSetHandler
) -> any Transport

struct TransportOptions: Sendable {
    var clientSDKKey: String
    var baseURL: URL
    var metaContext: SDKMetaContext
    var clientSession: ClientSession
    var logger: any ConfigDirectorLogger
    var pollingInterval: TimeInterval
    var session: URLSession = .shared
    var sleeper: any Sleeper = RealTimeSleeper()
    var randomFraction: @Sendable () -> Double = { Double.random(in: 0 ..< 1) }

    func endpoint(_ path: String) -> URL {
        baseURL.appendingPathComponent(path)
    }

    func payload(
        for context: ConfigDirectorContext,
        lastUpdateTimestamp: String? = nil
    ) throws -> Data {
        try JSONEncoder.forTransportPayloads().encode(TransportPayload(
            givenContext: context,
            metaContext: metaContext,
            clientSDKKey: clientSDKKey,
            instanceID: clientSession.instanceID,
            ephemeral: clientSession.ephemeral ? true : nil,
            lastUpdateTimestamp: lastUpdateTimestamp
        ))
    }
}

private struct TransportPayload: Encodable {
    var givenContext: ConfigDirectorContext
    var metaContext: SDKMetaContext
    var clientSDKKey: String
    var instanceID: String
    var ephemeral: Bool?
    var lastUpdateTimestamp: String?

    enum CodingKeys: String, CodingKey {
        case givenContext, metaContext, ephemeral, lastUpdateTimestamp
        case clientSDKKey = "clientSdkKey"
        case instanceID = "instanceId"
    }
}

extension JSONEncoder {
    static func forTransportPayloads() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return encoder
    }
}

/// Retrieves config state from the ConfigDirector server and hands each set it receives to the
/// handler it was created with.
protocol Transport: Sendable {
    func connect(context: ConfigDirectorContext, timeout: TimeInterval, reason: ConnectReason) async throws

    func reportConnectionRejections(to report: @escaping ConnectionRejectionHandler)

    /// Drops the connection without releasing the transport. It can be reconnected by calling
    /// ``connect(context:timeout:reason:)`` again.
    func disconnect()

    /// Drops the connection and releases every resource the transport holds.
    func close()
}

struct RetriedConnectionRejectionError: Error {}
