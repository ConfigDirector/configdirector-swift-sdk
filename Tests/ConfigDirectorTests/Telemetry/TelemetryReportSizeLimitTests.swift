@testable import ConfigDirector
import Foundation
import Testing

private let startTime = Date(timeIntervalSince1970: 1_796_083_200)
private let endTime = Date(timeIntervalSince1970: 1_796_083_230)
private let largestInlineValue = String(repeating: "あ", count: 500)

private struct Fixture {
    let reporter: HTTPEventReporter
    let logger: RecordingLogger
    let url: URL

    var bodies: [String] {
        StubURLProtocol.recorded(for: url).compactMap(\.body)
    }

    init(appName: String = "") {
        let baseURL = URL(string: "https://example.test/\(UUID().uuidString)/")!
        url = URL(string: "client/telemetry/v1", relativeTo: baseURL)!.absoluteURL
        logger = RecordingLogger()
        reporter = HTTPEventReporter(
            clientSDKKey: "sdk-key",
            instanceID: "instance-1",
            baseURL: baseURL,
            metaContext: SDKMetaContext(sdkName: "swift-client-sdk", sdkVersion: "0.1.0", appName: appName),
            logger: logger,
            session: StubURLProtocol.makeSession()
        )
        StubURLProtocol.enqueue([.json("{}", statusCode: 202)], for: url)
    }

    func sentReport() throws -> TelemetryReport {
        let body = try #require(bodies.first)
        return try JSONDecoder().decode(TelemetryReport.self, from: Data(body.utf8))
    }
}

private func jsonObject(_ text: String) throws -> NSDictionary {
    try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
}

private func warningOf(_ evaluationsLeftOut: Int) -> String {
    """
    [EventReporter] The telemetry report reached the telemetry report size limit of 10485760 bytes. \
    \(evaluationsLeftOut) evaluations were not reported.
    """
}

private func largestEvaluation(_ key: String) -> EvaluatedConfigEvent {
    EvaluatedConfigEvent(
        contextID: "user-1",
        key: key,
        type: .string,
        defaultValue: TelemetryValue(value: largestInlineValue, type: .string),
        requestedType: "String",
        evaluatedValue: TelemetryValue(value: largestInlineValue, type: .string),
        usedDefault: false,
        evaluationReason: .foundMatch
    )
}

private func keyOf(_ index: Int) -> String {
    String(format: "config-%04d", index)
}

private func distinctLargestEvaluations(_ count: Int) -> [EvaluatedConfigEvent] {
    (0 ..< count).map { largestEvaluation(keyOf($0)) }
}

@Suite(.serialized)
enum TelemetryReportSizeLimitTests {}

extension TelemetryReportSizeLimitTests {
    struct Reporter {
        private static let invalidContextSubmission = AggregatedEvent(
            startTime: startTime,
            endTime: endTime,
            count: 3,
            event: InvalidContextSubmission.sampled(contextKindSample: "Tenant")
        )

        private static let trackedEvent = TrackedEventEntry(
            name: "checkout-completed",
            happenedAt: "2026-12-01T00:00:05.000Z"
        )

        private func reportOf(_ events: [EvaluatedConfigEvent], droppedCount: Int = 0) -> EventReport {
            EventReport(
                snapshot: EventQueueSnapshot(
                    startTime: startTime,
                    endTime: endTime,
                    events: events,
                    droppedCount: droppedCount
                ),
                invalidContextSubmissions: [Self.invalidContextSubmission],
                trackedEvents: [Self.trackedEvent],
                context: ConfigDirectorContext(id: "user-1")
            )
        }

        private func fixturePadding(to bodyBytes: Int, for report: EventReport) async throws -> Fixture {
            let unpadded = Fixture()
            _ = await unpadded.reporter.report(report)
            let unpaddedBytes = try #require(unpadded.bodies.first).utf8.count
            return Fixture(appName: String(repeating: "a", count: bodyBytes - unpaddedBytes))
        }

        private static let bodyOfTheSmallReport =
            #"{"clientSdkKey":"sdk-key","instanceId":"instance-1","# +
            #""metaContext":{"sdkName":"swift-client-sdk","sdkVersion":"0.1.0","appName":"Sample"},"# +
            #""context":{"id":"user-1","name":"Zoë","traits":{"plan":"pro"}},"# +
            #""discreteEvents":{"trackedEvents":["# +
            #"{"name":"checkout-completed","contextKind":"user","contextIdentifier":"user-1","# +
            #""value":49.9,"details":{"plan":"pro"},"happenedAt":"2026-12-01T00:00:05.000Z"},"# +
            #"{"name":"checkout-started","happenedAt":"2026-12-01T00:00:10.000Z"}]},"# +
            #""aggregatedEvents":{"evaluatedConfig":["# +
            #"{"startTime":"2026-12-01T00:00:00.000Z","endTime":"2026-12-01T00:00:30.000Z","count":2,"# +
            #""event":{"contextId":"user-1","key":"dark-mode","type":"boolean","# +
            #""defaultValue":{"value":"false"},"requestedType":"Bool","evaluatedValue":{"value":"true"},"# +
            #""evaluatedValueId":"v1","usedDefault":false,"evaluationReason":"found-match"}},"# +
            #"{"startTime":"2026-12-01T00:00:00.000Z","endTime":"2026-12-01T00:00:30.000Z","count":1,"# +
            #""event":{"contextId":"user-1","key":"banner","type":"string","# +
            #""defaultValue":{},"requestedType":"String","evaluatedValue":{"value":"Zoë/日本"},"# +
            #""usedDefault":false,"evaluationReason":"found-match","# +
            #""ruleId":"rule-1","shareId":"share-1","variationId":"variation-1"}}],"# +
            #""invalidContext":["# +
            #"{"startTime":"2026-12-01T00:00:00.000Z","endTime":"2026-12-01T00:00:30.000Z","count":3,"# +
            #""event":{"reason":"invalid-context-kind","kindSample":"Tenant"}}]},"# +
            #""droppedEvents":{"evaluatedConfig":7}}"#

        private func smallReport() -> EventReport {
            let darkMode = EvaluatedConfigEvent(
                contextID: "user-1",
                key: "dark-mode",
                type: .boolean,
                defaultValue: TelemetryValue(value: "false", type: .boolean),
                requestedType: "Bool",
                evaluatedValue: TelemetryValue(value: "true", type: .boolean),
                evaluatedValueID: "v1",
                usedDefault: false,
                evaluationReason: .foundMatch
            )
            let banner = EvaluatedConfigEvent(
                contextID: "user-1",
                key: "banner",
                type: .string,
                defaultValue: TelemetryValue(value: "", type: .string),
                requestedType: "String",
                evaluatedValue: TelemetryValue(value: "Zoë/日本", type: .string),
                usedDefault: false,
                evaluationReason: .foundMatch,
                ruleID: "rule-1",
                shareID: "share-1",
                variationID: "variation-1"
            )
            return EventReport(
                snapshot: EventQueueSnapshot(
                    startTime: startTime,
                    endTime: endTime,
                    events: [darkMode, banner, darkMode],
                    droppedCount: 7
                ),
                invalidContextSubmissions: [Self.invalidContextSubmission],
                trackedEvents: [
                    TrackedEventEntry(
                        name: "checkout-completed",
                        contextKind: "user",
                        contextIdentifier: "user-1",
                        value: 49.9,
                        details: ["plan": "pro"],
                        happenedAt: "2026-12-01T00:00:05.000Z"
                    ),
                    TrackedEventEntry(name: "checkout-started", happenedAt: "2026-12-01T00:00:10.000Z"),
                ],
                context: ConfigDirectorContext(id: "user-1", name: "Zoë", traits: ["plan": "pro"])
            )
        }

        @Test func sendsAReportUnderTheLimitUnchanged() async throws {
            let fixture = Fixture(appName: "Sample")

            _ = await fixture.reporter.report(smallReport())

            let body = try #require(fixture.bodies.first)
            #expect(fixture.bodies.count == 1)
            #expect(body.utf8.count == Self.bodyOfTheSmallReport.utf8.count)
            #expect(try jsonObject(body) == jsonObject(Self.bodyOfTheSmallReport))
            #expect(fixture.logger.warnings.isEmpty)
        }

        @Test func sendsAReportOfExactly10485760BytesWholeWithoutAWarning() async throws {
            let report = reportOf(distinctLargestEvaluations(2800))
            let fixture = try await fixturePadding(to: 10_485_760, for: report)

            _ = await fixture.reporter.report(report)

            let body = try #require(fixture.bodies.first)
            let sent = try fixture.sentReport()
            #expect(body.utf8.count == 10_485_760)
            #expect(sent.aggregatedEvents.evaluatedConfig.count == 2800)
            #expect(sent.droppedEvents.evaluatedConfig == 0)
            #expect(fixture.logger.warnings.isEmpty)
        }

        @Test func leavesTheLastEvaluationOutOfAReportOneByteOverAndCountsIt() async throws {
            let report = reportOf(distinctLargestEvaluations(2800), droppedCount: 7)
            let fixture = try await fixturePadding(to: 10_485_761, for: report)

            _ = await fixture.reporter.report(report)

            let body = try #require(fixture.bodies.first)
            let sent = try fixture.sentReport()
            let keys = sent.aggregatedEvents.evaluatedConfig.map(\.event.key)
            #expect(body.utf8.count <= 10_485_760)
            #expect(keys.count == 2799)
            #expect(keys == (0 ..< 2799).map(keyOf))
            #expect(sent.droppedEvents.evaluatedConfig == 8)
            #expect(fixture.logger.warnings == [warningOf(1)])
        }

        @Test func leavesASecondEvaluationOutWhenADigitMoreInTheDroppedCountPassesTheLimit() async throws {
            let evaluations = distinctLargestEvaluations(2800)
            let fixture = try await fixturePadding(to: 10_485_760, for: reportOf(evaluations))
            let lastConfigEvaluatedTenTimes = Array(repeating: largestEvaluation("config-last"), count: 10)

            _ = await fixture.reporter.report(reportOf(evaluations + lastConfigEvaluatedTenTimes))

            let body = try #require(fixture.bodies.first)
            let sent = try fixture.sentReport()
            let keys = sent.aggregatedEvents.evaluatedConfig.map(\.event.key)
            #expect(body.utf8.count <= 10_485_760)
            #expect(keys.count == 2799)
            #expect(keys == (0 ..< 2799).map(keyOf))
            #expect(sent.droppedEvents.evaluatedConfig == 11)
            #expect(fixture.logger.warnings == [warningOf(11)])
        }

        @Test func leavesOutEveryEvaluationAfterTheFirstThatDoesNotFit() async throws {
            let smallEvaluation = EvaluatedConfigEvent(
                contextID: "user-1",
                key: "config-small",
                defaultValue: TelemetryValue(value: "a"),
                requestedType: "String",
                evaluatedValue: TelemetryValue(value: "b"),
                usedDefault: false,
                evaluationReason: .foundMatch
            )
            let evaluations = distinctLargestEvaluations(2800)
            let fixture = try await fixturePadding(to: 10_485_761, for: reportOf(evaluations))

            _ = await fixture.reporter.report(reportOf(evaluations + [smallEvaluation]))

            let body = try #require(fixture.bodies.first)
            let sent = try fixture.sentReport()
            let keys = sent.aggregatedEvents.evaluatedConfig.map(\.event.key)
            #expect(body.utf8.count <= 10_485_760)
            #expect(keys.count == 2799)
            #expect(keys == (0 ..< 2799).map(keyOf))
            #expect(sent.droppedEvents.evaluatedConfig == 2)
            #expect(fixture.logger.warnings == [warningOf(2)])
        }

        @Test func leavesAnAggregatedEntryOutWholeAndCountsTheEvaluationsItStoodFor() async throws {
            let keptEvaluations = distinctLargestEvaluations(2800)
                + Array(repeating: largestEvaluation("config-0001"), count: 5)
            let lastConfigEvaluatedThreeTimes = Array(repeating: largestEvaluation("config-last"), count: 3)
            let report = reportOf(keptEvaluations + lastConfigEvaluatedThreeTimes, droppedCount: 7)
            let fixture = try await fixturePadding(
                to: 10_485_760,
                for: reportOf(keptEvaluations, droppedCount: 10)
            )

            _ = await fixture.reporter.report(report)

            let body = try #require(fixture.bodies.first)
            let sent = try fixture.sentReport()
            let entries = sent.aggregatedEvents.evaluatedConfig
            #expect(fixture.bodies.count == 1)
            #expect(body.utf8.count == 10_485_760)
            #expect(entries.map(\.event.key) == (0 ..< 2800).map(keyOf))
            #expect(entries.map(\.count) == [1, 6] + Array(repeating: 1, count: 2798))
            #expect(sent.droppedEvents.evaluatedConfig == 10)
            #expect(entries.last?.event.evaluatedValue.value == largestInlineValue)
            #expect(sent.discreteEvents.trackedEvents.map(\.name) == ["checkout-completed"])
            #expect(sent.aggregatedEvents.invalidContext.map(\.count) == [3])
            #expect(sent.context?.id == "user-1")
            #expect(fixture.logger.warnings == [warningOf(3)])
        }
    }

    struct Collector {
        private static let largestDetails: TrackedEventDetails = [
            "note": .string(String(repeating: "d", count: 1024 - #"{"note":""}"#.utf8.count)),
        ]

        @Test func sendsAtMost10485760BytesOfFullQueuesKeepingEveryTrackedEvent() async throws {
            let fixture = Fixture()
            let collector = TelemetryEventCollector(
                reporter: fixture.reporter,
                logger: fixture.logger,
                options: TelemetryOptions(flushInterval: 60, initialFlushDelay: 60, queueLimit: 100_000)
            )
            defer { collector.close() }
            for index in 0 ..< 1000 {
                collector.trackedEvent(
                    TrackedEventAdmission(
                        name: "checkout-\(index)",
                        context: nil,
                        options: TrackOptions(details: Self.largestDetails),
                        happenedAt: startTime
                    ),
                    context: nil
                )
            }
            for index in 0 ..< 100_000 {
                collector.evaluatedConfig(largestEvaluation("config-\(index)"))
            }

            await collector.flush()

            let body = try #require(fixture.bodies.first)
            let sent = try fixture.sentReport()
            let fields = try #require(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
            let discreteEvents = try #require(fields["discreteEvents"] as? [String: Any])
            let lastTrackedEvent = try #require((discreteEvents["trackedEvents"] as? [[String: Any]])?.last)
            let evaluationsSent = sent.aggregatedEvents.evaluatedConfig.count
            #expect(fixture.bodies.count == 1)
            #expect(body.utf8.count <= 10_485_760)
            #expect(body.utf8.count > 10_000_000)
            #expect(sent.discreteEvents.trackedEvents.count == 1000)
            let lastTrackedEventDetails = lastTrackedEvent["details"] as? [String: String]
            #expect(lastTrackedEventDetails == ["note": String(repeating: "d", count: 1013)])
            #expect(evaluationsSent > 0)
            #expect(sent.aggregatedEvents.evaluatedConfig.map(\.event.key).elementsEqual(
                (0 ..< evaluationsSent).map { "config-\($0)" }
            ))
            #expect(sent.droppedEvents.evaluatedConfig == 100_000 - evaluationsSent)
            #expect(fixture.logger.warnings == [warningOf(100_000 - evaluationsSent)])
        }
    }
}
