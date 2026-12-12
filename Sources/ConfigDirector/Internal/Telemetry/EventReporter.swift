import Foundation

struct EventReport: Sendable {
    var snapshot: EventQueueSnapshot<EvaluatedConfigEvent>
    var invalidContextSubmissions: [AggregatedEvent<InvalidContextSubmission>]
    var trackedEvents: [TrackedEventEntry]
    var context: ConfigDirectorContext?

    var isEmpty: Bool {
        snapshot.isEmpty && invalidContextSubmissions.isEmpty && trackedEvents.isEmpty
    }
}

enum ReportOutcome: Sendable, Equatable {
    case succeeded
    case failed

    /// The server rejected the report in a way retrying cannot fix, so nothing more should be sent.
    case failedFatally
}

/// Turns collected events into a report the ConfigDirector server accepts, and sends it.
protocol EventReporter: Sendable {
    func report(_ report: EventReport) async -> ReportOutcome
    func close()
}

/// The default ``EventReporter``.
///
/// Everything expensive — hashing large values, aggregating, encoding, and the request itself —
/// happens here rather than where events are collected, so none of it runs on the caller's thread.
final class HTTPEventReporter: EventReporter {
    private struct State {
        var isStopped = false
    }

    private static let reportTooLargeStatus = 413

    private let clientSDKKey: String
    private let instanceID: String
    private let url: URL
    private let metaContext: SDKMetaContext
    private let logger: any ConfigDirectorLogger
    private let session: URLSession
    private let timeout: TimeInterval
    private let state = Locked(State())

    init(
        clientSDKKey: String,
        instanceID: String,
        baseURL: URL,
        metaContext: SDKMetaContext,
        logger: any ConfigDirectorLogger,
        session: URLSession,
        timeout: TimeInterval = 5
    ) {
        self.clientSDKKey = clientSDKKey
        self.instanceID = instanceID
        url = baseURL.appendingPathComponent("client/telemetry/v1")
        self.metaContext = metaContext
        self.logger = logger
        self.session = session
        self.timeout = timeout
    }

    func report(_ report: EventReport) async -> ReportOutcome {
        guard !state.withLock({ $0.isStopped }) else { return .failedFatally }
        guard !report.isEmpty else { return .succeeded }

        let compactedEvaluations = EventQueueSnapshot(
            startTime: report.snapshot.startTime,
            endTime: report.snapshot.endTime,
            events: report.snapshot.events.map { $0.compacted() },
            droppedCount: report.snapshot.droppedCount
        )
        let aggregatedEvaluations = compactedEvaluations.aggregated()

        let body: Data
        do {
            body = try boundedBody(of: report, holding: aggregatedEvaluations)
        } catch {
            logger.warn("[EventReporter] Error encoding telemetry data", error: error)
            return .failed
        }

        let outcome = await send(body)
        if outcome == .failedFatally {
            state.withLock { $0.isStopped = true }
        }
        return outcome
    }

    func close() {
        state.withLock { $0.isStopped = true }
    }

    private func boundedBody(
        of report: EventReport,
        holding aggregatedEvaluations: [AggregatedEvent<EvaluatedConfigEvent>]
    ) throws -> Data {
        let boundedReport = try TelemetryReportSizeLimit.boundedReport(
            holding: aggregatedEvaluations,
            evaluationsDroppedByTheQueue: report.snapshot.droppedCount,
            writer: EventReportWriter(
                clientSDKKey: clientSDKKey,
                instanceID: instanceID,
                metaContext: metaContext,
                report: report
            )
        )

        switch boundedReport {
        case let .whole(body):
            return body
        case let .entriesLeftOut(body, evaluationsLeftOut):
            logger.warn("""
            [EventReporter] The telemetry report reached the telemetry report size limit of \
            \(TelemetryReportSizeLimit.bytes) bytes. \(evaluationsLeftOut) evaluations were not reported.
            """)
            return body
        }
    }

    private func send(_ body: Data) async -> ReportOutcome {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let response: URLResponse
        do {
            (_, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            logger.warn("[EventReporter] Timed out after \(timeout)s sending telemetry data.")
            return .failed
        } catch {
            logger.warn("[EventReporter] Error attempting to send telemetry data", error: error)
            return .failed
        }

        guard let status = (response as? HTTPURLResponse)?.statusCode else { return .failed }

        switch status {
        case 200 ..< 300:
            return .succeeded
        case Self.reportTooLargeStatus:
            logger.warn("""
            [EventReporter] The telemetry endpoint responded with status \(status). The events in \
            this report were discarded.
            """)
            return .failed
        case _ where status.isFatalHTTPStatus:
            logger.warn("""
            [EventReporter] Received a fatal status response (\(status)) from the telemetry endpoint. \
            No more telemetry data will be sent.
            """)
            return .failedFatally
        default:
            return .failed
        }
    }
}

private struct EventReportWriter: TelemetryReportWriter {
    let encoder = JSONEncoder.forTelemetryReports()
    let clientSDKKey: String
    let instanceID: String
    let metaContext: SDKMetaContext
    let report: EventReport

    func json(of evaluation: AggregatedEvent<EvaluatedConfigEvent>) throws -> Data {
        try encoder.encode(evaluation)
    }

    func body(
        holding evaluations: [AggregatedEvent<EvaluatedConfigEvent>],
        evaluationsDropped: Int
    ) throws -> Data {
        try encoder.encode(TelemetryPayload(
            clientSDKKey: clientSDKKey,
            instanceID: instanceID,
            metaContext: metaContext,
            context: report.context,
            discreteEvents: .init(trackedEvents: report.trackedEvents),
            aggregatedEvents: .init(
                evaluatedConfig: evaluations,
                invalidContext: report.invalidContextSubmissions
            ),
            droppedEvents: .init(evaluatedConfig: evaluationsDropped)
        ))
    }
}

private struct TelemetryPayload: Encodable {
    struct DiscreteEvents: Encodable {
        var trackedEvents: [TrackedEventEntry]
    }

    struct AggregatedEvents: Encodable {
        var evaluatedConfig: [AggregatedEvent<EvaluatedConfigEvent>]
        var invalidContext: [AggregatedEvent<InvalidContextSubmission>]
    }

    struct DroppedEvents: Encodable {
        var evaluatedConfig: Int
    }

    var clientSDKKey: String
    var instanceID: String
    var metaContext: SDKMetaContext
    var context: ConfigDirectorContext?
    var discreteEvents: DiscreteEvents
    var aggregatedEvents: AggregatedEvents
    var droppedEvents: DroppedEvents

    enum CodingKeys: String, CodingKey {
        case metaContext, context, discreteEvents, aggregatedEvents, droppedEvents
        case clientSDKKey = "clientSdkKey"
        case instanceID = "instanceId"
    }
}
