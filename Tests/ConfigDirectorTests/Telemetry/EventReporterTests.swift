@testable import ConfigDirector
import Foundation
import Testing

struct EventReporterTests {
    private struct Fixture {
        let reporter: HTTPEventReporter
        let url: URL

        var requests: [StubURLProtocol.RecordedRequest] {
            StubURLProtocol.recorded(for: url)
        }

        func enqueue(_ statusCodes: Int...) {
            StubURLProtocol.enqueue(statusCodes.map { .json("{}", statusCode: $0) }, for: url)
        }
    }

    private func makeFixture() -> Fixture {
        let baseURL = URL(string: "https://example.test/\(UUID().uuidString)/")!

        return Fixture(
            reporter: HTTPEventReporter(
                clientSDKKey: "sdk-key",
                instanceID: "instance-1",
                baseURL: baseURL,
                metaContext: SDKMetaContext(sdkName: "swift-client-sdk", sdkVersion: "0.1.0"),
                logger: ConsoleLogger(level: .off),
                session: StubURLProtocol.makeSession()
            ),
            url: URL(string: "client/telemetry/v1", relativeTo: baseURL)!.absoluteURL
        )
    }

    @Test func keepsTheBaseURLPathWhenItHasNoTrailingSlash() async throws {
        let root = "https://example.test/\(UUID().uuidString)/proxy"
        let url = try #require(URL(string: root + "/client/telemetry/v1"))
        StubURLProtocol.enqueue([.json("{}", statusCode: 202)], for: url)
        let reporter = try HTTPEventReporter(
            clientSDKKey: "sdk-key",
            instanceID: "instance-1",
            baseURL: #require(URL(string: root)),
            metaContext: SDKMetaContext(sdkName: "swift-client-sdk", sdkVersion: "0.1.0"),
            logger: ConsoleLogger(level: .off),
            session: StubURLProtocol.makeSession()
        )

        #expect(await reporter.report(makeReport()) == .accepted)
        #expect(StubURLProtocol.recorded(for: url).count == 1)
    }

    private func makeReport(
        events: Int = 1,
        droppedCount: Int = 0,
        invalidContextSubmissions: [AggregatedEvent<InvalidContextSubmission>] = []
    ) -> EventReport {
        let event = EvaluatedConfigEvent(
            contextID: "user-1",
            key: "dark-mode",
            type: .boolean,
            defaultValue: TelemetryValue(value: "false", type: .boolean),
            requestedType: "Bool",
            evaluatedValue: TelemetryValue(value: "true", type: .boolean),
            usedDefault: false,
            evaluationReason: .foundMatch
        )

        return EventReport(
            snapshot: EventQueueSnapshot(
                startTime: Date(timeIntervalSince1970: 0),
                endTime: Date(timeIntervalSince1970: 1),
                events: Array(repeating: event, count: events),
                droppedCount: droppedCount
            ),
            invalidContextSubmissions: invalidContextSubmissions,
            trackedEvents: [],
            context: ConfigDirectorContext(id: "user-1")
        )
    }

    @Test func postsTheAggregatedReportToTheTelemetryEndpoint() async throws {
        let fixture = makeFixture()
        fixture.enqueue(202)

        #expect(await fixture.reporter.report(makeReport(events: 3)) == .accepted)

        let request = try #require(fixture.requests.first)
        #expect(request.method == "POST")
        #expect(request.headers["Content-Type"] == "application/json")

        let body = try #require(request.body)
        let report = try JSONDecoder().decode(TelemetryReport.self, from: Data(body.utf8))
        #expect(report.clientSdkKey == "sdk-key")
        #expect(report.instanceId == "instance-1")
        #expect(report.metaContext.sdkName == "swift-client-sdk")
        #expect(report.context?.id == "user-1")
        #expect(report.aggregatedEvents.evaluatedConfig.count == 1)
        #expect(report.aggregatedEvents.evaluatedConfig.first?.count == 3)
        #expect(report.aggregatedEvents.evaluatedConfig.first?.startTime == "1970-01-01T00:00:00.000Z")
        #expect(report.aggregatedEvents.evaluatedConfig.first?.endTime == "1970-01-01T00:00:01.000Z")
        #expect(report.droppedEvents.evaluatedConfig == 0)
    }

    @Test func reportsHowManyEventsWereDropped() async throws {
        let fixture = makeFixture()
        fixture.enqueue(202)

        _ = await fixture.reporter.report(makeReport(events: 0, droppedCount: 7))

        let body = try #require(fixture.requests.first?.body)
        let report = try JSONDecoder().decode(TelemetryReport.self, from: Data(body.utf8))
        #expect(report.droppedEvents.evaluatedConfig == 7)
        #expect(report.aggregatedEvents.evaluatedConfig.isEmpty)
    }

    @Test func postsAReportHoldingOnlyInvalidContextSubmissions() async throws {
        let fixture = makeFixture()
        fixture.enqueue(202)
        let report = makeReport(events: 0, invalidContextSubmissions: [AggregatedEvent(
            startTime: Date(timeIntervalSince1970: 0),
            endTime: Date(timeIntervalSince1970: 1),
            count: 4,
            event: .sampled(contextKindSample: "Tenant")
        )])

        #expect(await fixture.reporter.report(report) == .accepted)

        let body = try #require(fixture.requests.first?.body)
        let sentReport = try JSONDecoder().decode(TelemetryReport.self, from: Data(body.utf8))
        let submission = try #require(sentReport.aggregatedEvents.invalidContext.first)
        #expect(sentReport.aggregatedEvents.invalidContext.count == 1)
        #expect(sentReport.aggregatedEvents.evaluatedConfig.isEmpty)
        #expect(submission.startTime == "1970-01-01T00:00:00.000Z")
        #expect(submission.endTime == "1970-01-01T00:00:01.000Z")
        #expect(submission.count == 4)
        #expect(submission.event.reason == "invalid-context-kind")
        #expect(submission.event.kindSample == "Tenant")
    }

    @Test func sendsSubmissionsBeyondTheSampleLimitWithoutAContextKindSample() async throws {
        let fixture = makeFixture()
        fixture.enqueue(202)
        let report = makeReport(events: 0, invalidContextSubmissions: [AggregatedEvent(
            startTime: Date(timeIntervalSince1970: 0),
            endTime: Date(timeIntervalSince1970: 1),
            count: 3,
            event: .beyondContextKindSampleLimit
        )])

        _ = await fixture.reporter.report(report)

        let body = try #require(fixture.requests.first?.body)
        let fields = try #require(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        let aggregatedEvents = try #require(fields["aggregatedEvents"] as? [String: Any])
        let submission = try #require((aggregatedEvents["invalidContext"] as? [[String: Any]])?.first)
        let event = try #require(submission["event"] as? [String: Any])
        #expect(submission["count"] as? Int == 3)
        #expect(Set(event.keys) == ["reason"])
    }

    @Test func sendsNothingWhenThereIsNothingToReport() async {
        let fixture = makeFixture()
        fixture.enqueue(202)

        #expect(await fixture.reporter.report(makeReport(events: 0)) == .nothingToReport)

        #expect(fixture.requests.isEmpty)
    }

    @Test func aReportAnswered500FailedAnotherWay() async {
        let fixture = makeFixture()
        fixture.enqueue(500)

        #expect(await fixture.reporter.report(makeReport()) == .anotherFailure)
    }

    @Test func aReportAnswered503FailedAnotherWay() async {
        let fixture = makeFixture()
        fixture.enqueue(503)

        #expect(await fixture.reporter.report(makeReport()) == .anotherFailure)
    }

    @Test func aReportAnswered429FailedAnotherWay() async {
        let fixture = makeFixture()
        fixture.enqueue(429)

        #expect(await fixture.reporter.report(makeReport()) == .anotherFailure)
    }

    @Test func aReportAnswered413FailedAnotherWay() async {
        let fixture = makeFixture()
        fixture.enqueue(413)

        #expect(await fixture.reporter.report(makeReport()) == .anotherFailure)
    }

    @Test func aReportAnswered400IsRejectedNamingTheStatus() async {
        let fixture = makeFixture()
        fixture.enqueue(400)

        #expect(await fixture.reporter.report(makeReport()) == .rejected(status: 400))
    }

    @Test func aReportAnswered401IsRejectedNamingTheStatus() async {
        let fixture = makeFixture()
        fixture.enqueue(401)

        #expect(await fixture.reporter.report(makeReport()) == .rejected(status: 401))
    }

    @Test func aReportAnswered404IsRejectedNamingTheStatus() async {
        let fixture = makeFixture()
        fixture.enqueue(404)

        #expect(await fixture.reporter.report(makeReport()) == .rejected(status: 404))
    }

    @Test func aReportAnswered204IsAccepted() async {
        let fixture = makeFixture()
        fixture.enqueue(204)

        #expect(await fixture.reporter.report(makeReport()) == .accepted)
    }

    @Test func sendsTheNextReportAfterARejectedOne() async {
        let fixture = makeFixture()
        fixture.enqueue(401, 202)

        #expect(await fixture.reporter.report(makeReport()) == .rejected(status: 401))
        #expect(await fixture.reporter.report(makeReport()) == .accepted)
        #expect(fixture.requests.count == 2)
    }

    @Test func sendsNothingOnceClosed() async {
        let fixture = makeFixture()
        fixture.enqueue(202)

        fixture.reporter.close()

        #expect(await fixture.reporter.report(makeReport()) == .anotherFailure)
        #expect(fixture.requests.isEmpty)
    }
}
