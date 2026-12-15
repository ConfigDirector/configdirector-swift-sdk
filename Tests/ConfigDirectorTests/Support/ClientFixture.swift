@_spi(ConfigDirectorWrapper) @testable import ConfigDirector
import Foundation

/// One client under test against a stubbed ConfigDirector server on a base URL of its own, so the
/// stub keeps it apart from every other test.
final class ClientFixture: Sendable {
    let baseURL: URL
    let streamURL: URL
    let pollURL: URL
    let telemetryURL: URL

    private let session = StubURLProtocol.makeSession()
    private let notifications = NotificationCenter()

    /// `basePath` is appended to the base URL without a trailing slash, the way an application
    /// routing through a proxy is likely to write it.
    init(telemetryStatus: Int? = 202, basePath: String? = nil) {
        let root = "https://example.test/\(UUID().uuidString)" + (basePath ?? "")
        baseURL = URL(string: basePath == nil ? root + "/" : root)!
        streamURL = URL(string: root + "/client/sse/v1")!
        pollURL = URL(string: root + "/client/polling/v1")!
        telemetryURL = URL(string: root + "/client/telemetry/v1")!

        // Telemetry goes out on its own schedule in every test, so the endpoint always answers.
        // A nil status leaves it unresponsive, which is how a test proves nothing waits on it.
        if let telemetryStatus {
            StubURLProtocol.enqueue(
                Array(repeating: .json("{}", statusCode: telemetryStatus), count: 20),
                for: telemetryURL
            )
        }
    }

    func makeClient(
        clientSDKKey: String = "sdk-key",
        mode: ConnectionMode = .streaming,
        values: [String: ServedValue]? = nil,
        timeout: TimeInterval = 1,
        pollingInterval: TimeInterval? = nil,
        baseURL: URL? = nil,
        pausesWhileBackgrounded: Bool = true,
        caching: CachingOptions = CachingOptions(enabled: false),
        lifecycle: (any AppLifecycleObserver)? = nil,
        telemetryFlushInterval: TimeInterval = 0.05,
        telemetrySleeper: any Sleeper = RealTimeSleeper(),
        logger: any ConfigDirectorLogger = ConsoleLogger(level: .off),
        identity: SDKIdentity = .swiftClientSDK,
        makeClientSession: ()
            -> ClientSession = { ClientSession(instanceID: "instance-1", ephemeral: false) },
        makeTelemetry: @escaping TelemetryFactory = ConfigDirectorClient.makeTelemetry,
        makeTransport: @escaping TransportFactory = ConfigDirectorClient.makeTransport
    ) throws -> ConfigDirectorClient {
        var connection = ConnectionOptions(
            mode: mode,
            values: values,
            timeout: timeout,
            baseURL: baseURL ?? self.baseURL,
            pausesWhileBackgrounded: pausesWhileBackgrounded
        )
        if let pollingInterval {
            connection.pollingInterval = pollingInterval
        }

        return try ConfigDirectorClient(
            clientSDKKey: clientSDKKey,
            options: ConfigDirectorClientOptions(
                metadata: ConfigDirectorMetaContext(appName: "test-app", appVersion: "2.3.4"),
                connection: connection,
                caching: caching,
                logger: logger
            ),
            identity: identity,
            makeClientSession: makeClientSession,
            session: session,
            lifecycle: lifecycle ?? NotificationCenterLifecycleObserver(
                center: notifications,
                backgroundNotification: .testDidEnterBackground,
                foregroundNotification: .testWillEnterForeground
            ),
            telemetryOptions: TelemetryOptions(
                flushInterval: telemetryFlushInterval,
                initialFlushDelay: telemetryFlushInterval,
                sleeper: telemetrySleeper,
                randomFraction: { randomFractionOfTheShortestWait }
            ),
            makeTelemetry: makeTelemetry,
            makeTransport: makeTransport
        )
    }

    func enterBackground() {
        notifications.post(name: .testDidEnterBackground, object: nil)
    }

    func returnToForeground() {
        notifications.post(name: .testWillEnterForeground, object: nil)
    }

    /// Opens a server-sent events stream that sends `configSets` and then stays connected.
    func serveStream(_ configSets: String...) {
        StubURLProtocol.enqueue(
            [.init(chunks: configSets.map(sseEvent), endsStream: false)],
            for: streamURL
        )
    }

    func rejectStream(statusCode: Int) {
        StubURLProtocol.enqueue([.init(statusCode: statusCode)], for: streamURL)
    }

    /// Sends another config set down the open stream, the way the server pushes an update.
    func pushToStream(_ configSet: String) {
        StubURLProtocol.push(sseEvent(configSet), to: streamURL)
    }

    func servePolling(_ configSets: String...) {
        StubURLProtocol.enqueue(configSets.map { .json($0) }, for: pollURL)
    }

    func servePollingWhenReleased(_ configSet: String) {
        StubURLProtocol.enqueue([.json(configSet).heldUntilReleased], for: pollURL)
    }

    func releaseHeldPollingResponses() {
        StubURLProtocol.releaseHeldResponses(for: pollURL)
    }

    func answerTimestampedPollsWithNoChange() {
        StubURLProtocol.answerTimestampedRequestsWithNoChange(for: pollURL)
    }

    var streamRequests: [StubURLProtocol.RecordedRequest] {
        StubURLProtocol.recorded(for: streamURL)
    }

    var pollRequests: [StubURLProtocol.RecordedRequest] {
        StubURLProtocol.recorded(for: pollURL)
    }

    var streamDisconnections: Int {
        StubURLProtocol.cancelled(for: streamURL)
    }

    var telemetryRequests: [StubURLProtocol.RecordedRequest] {
        StubURLProtocol.recorded(for: telemetryURL)
    }

    func telemetryReports() -> [TelemetryReport] {
        telemetryRequests.compactMap { request in
            request.body.flatMap { try? JSONDecoder().decode(TelemetryReport.self, from: Data($0.utf8)) }
        }
    }

    func trackedEvents() -> [TelemetryReport.ReportedTrackedEvent] {
        telemetryReports().flatMap(\.discreteEvents.trackedEvents)
    }

    func telemetryBodies() -> [String] {
        telemetryRequests.compactMap(\.body)
    }
}

/// Reports whether the client is observing the app lifecycle, which no notification can show: the
/// client ignores what it receives after being closed whether or not it stopped observing.
final class RecordingLifecycleObserver: AppLifecycleObserver {
    private let observing = Locked(false)

    var isObserving: Bool {
        observing.withLock { $0 }
    }

    func start(onChange _: @escaping @Sendable (AppLifecyclePhase) -> Void) {
        observing.withLock { $0 = true }
    }

    func stop() {
        observing.withLock { $0 = false }
    }
}

extension Notification.Name {
    static let testDidEnterBackground = Notification.Name("test.didEnterBackground")
    static let testWillEnterForeground = Notification.Name("test.willEnterForeground")
}

/// The config set the stubbed server serves, covering every config type the SDK evaluates.
let servedConfigSet = configSetJSON([
    ServedConfig("dark-mode", "boolean", "true", valueID: "on"),
    ServedConfig("welcome-message", "string", "Hello"),
    ServedConfig("max-retries", "integer", "3"),
    ServedConfig("discount-rate", "float", "0.15"),
    ServedConfig("theme", "json", #"{"primaryColor":"blue","cornerRadius":8}"#),
])

let contextWithAnInvalidContextKind = ConfigDirectorContext(
    id: "device-42",
    kind: "Device",
    name: "Kitchen tablet",
    traits: ["model": "t-1000"]
)

extension StreamReader<ClientEvent> {
    func contextOfNextContextUpdate() async -> ConfigDirectorContext?? {
        let event = await next {
            if case .contextUpdated = $0 {
                true
            } else {
                false
            }
        }
        guard case let .contextUpdated(context) = event else { return nil }
        return .some(context)
    }
}

/// A config set carrying only the configs that changed.
func deltaConfigSet(_ configs: [ServedConfig]) -> String {
    configSetJSON(configs, kind: "delta")
}

/// Keeps what the SDK logged, so a test can assert on a warning an application would see.
final class RecordingLogger: ConfigDirectorLogger {
    private struct Entry {
        var level: ConfigDirectorLogLevel
        var message: String
        var errorDescription: String?
    }

    let level = ConfigDirectorLogLevel.debug

    private let entries = Locked<[Entry]>([])

    var messages: [String] {
        entries.withLock { $0.map(\.message) }
    }

    var warnings: [String] {
        entries.withLock { $0.filter { $0.level == .warn }.map(\.message) }
    }

    var errors: [String] {
        entries.withLock { $0.filter { $0.level == .error }.map(\.message) }
    }

    var errorLines: [String] {
        entries.withLock { entries in
            entries.filter { $0.level == .error }.map { entry in
                entry.errorDescription.map { "\(entry.message): \($0)" } ?? entry.message
            }
        }
    }

    func log(_ level: ConfigDirectorLogLevel, message: String, error: (any Error)?) {
        entries.withLock {
            $0.append(Entry(level: level, message: message, errorDescription: error?.localizedDescription))
        }
    }
}

func transportPolling(every interval: TimeInterval) -> TransportFactory {
    { mode, options, onConfigSet in
        var options = options
        options.pollingInterval = interval
        return ConfigDirectorClient.makeTransport(mode: mode, options: options, onConfigSet: onConfigSet)
    }
}

func transportWaiting(
    on sleeper: any Sleeper,
    pollingEvery interval: TimeInterval? = nil
) -> TransportFactory {
    { mode, options, onConfigSet in
        var options = options
        options.sleeper = sleeper
        options.randomFraction = { randomFractionOfTheShortestWait }
        if let interval {
            options.pollingInterval = interval
        }
        return ConfigDirectorClient.makeTransport(mode: mode, options: options, onConfigSet: onConfigSet)
    }
}

extension ConfigDirectorClientOptions {
    static func test(timeout: TimeInterval = 1) -> ConfigDirectorClientOptions {
        ConfigDirectorClientOptions(
            connection: ConnectionOptions(timeout: timeout),
            logger: ConsoleLogger(level: .off)
        )
    }
}

struct Theme: Codable, Equatable {
    var primaryColor: String
    var cornerRadius: Int
}

/// A telemetry report, read back from the request the SDK posted.
struct TelemetryReport: Decodable, Sendable {
    struct AggregatedEvaluation: Decodable, Sendable {
        var startTime: String
        var endTime: String
        var count: Int
        var event: ReportedEvaluation
    }

    struct ReportedValue: Decodable, Sendable {
        var value: String?
        var valueId: String?
        var type: String?
    }

    struct ReportedEvaluation: Decodable, Sendable {
        var contextId: String?
        var key: String
        var type: String?
        var defaultValue: ReportedValue
        var requestedType: String
        var evaluatedValue: ReportedValue
        var evaluatedValueId: String?
        var usedDefault: Bool
        var evaluationReason: String
        var ruleId: String?
        var shareId: String?
        var variationId: String?
    }

    struct AggregatedInvalidContextSubmission: Decodable, Sendable {
        var startTime: String
        var endTime: String
        var count: Int
        var event: ReportedInvalidContextSubmission
    }

    struct ReportedInvalidContextSubmission: Decodable, Sendable {
        var reason: String
        var kindSample: String?
    }

    struct AggregatedEvents: Decodable, Sendable {
        var evaluatedConfig: [AggregatedEvaluation]
        var invalidContext: [AggregatedInvalidContextSubmission]
    }

    struct DroppedEvents: Decodable, Sendable {
        var evaluatedConfig: Int
    }

    struct Meta: Decodable, Sendable {
        var sdkName: String
        var sdkVersion: String
        var appName: String?
        var appVersion: String?
    }

    struct ReportedDetailValue: Decodable, Sendable {
        init(from _: any Decoder) throws {}
    }

    struct ReportedTrackedEvent: Decodable, Sendable {
        var name: String
        var contextKind: String?
        var contextIdentifier: String?
        var value: Double?
        var details: [String: ReportedDetailValue]?
        var happenedAt: String
    }

    struct DiscreteEvents: Decodable, Sendable {
        var trackedEvents: [ReportedTrackedEvent]
    }

    var clientSdkKey: String
    var instanceId: String
    var metaContext: Meta
    var context: SentPayload.Context?
    var discreteEvents: DiscreteEvents
    var aggregatedEvents: AggregatedEvents
    var droppedEvents: DroppedEvents

    /// The reported evaluations, keyed by config, so a test can assert on one without depending on
    /// the order the others happen to come back in.
    func evaluations(of key: String) -> [AggregatedEvaluation] {
        aggregatedEvents.evaluatedConfig.filter { $0.event.key == key }
    }
}
