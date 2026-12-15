@testable import ConfigDirector
import Foundation
import Testing

struct TelemetryPauseAfterARejectedReportTests {
    private let sleeper = ManualSleeper()
    private let logger = RecordingLogger()

    private func makeEvent(key: String) -> EvaluatedConfigEvent {
        EvaluatedConfigEvent(
            key: key,
            defaultValue: TelemetryValue(value: "false"),
            requestedType: "Bool",
            evaluatedValue: TelemetryValue(value: "true"),
            usedDefault: false,
            evaluationReason: .foundMatch
        )
    }

    private func makeCollector(_ reporter: RecordingReporter) -> TelemetryEventCollector {
        TelemetryEventCollector(
            reporter: reporter,
            logger: logger,
            options: TelemetryOptions(
                flushInterval: 20,
                initialFlushDelay: 5,
                sleeper: sleeper,
                randomFraction: { randomFractionOfTheShortestWait }
            )
        )
    }

    private func sendARejectedReport(
        _ collector: TelemetryEventCollector,
        _ reporter: RecordingReporter
    ) async {
        reporter.reject(status: 401)
        collector.evaluatedConfig(makeEvent(key: "rejected"))
        #expect(await sleeper.letTheNextPendingWaitElapse())
        #expect(await waitUntil { logger.warnings.count == 1 })
    }

    private func reportedKeys(_ report: EventReport?) -> [String] {
        report?.snapshot.events.map(\.key) ?? []
    }

    @Test func warnsNamingTheStatusAndThePause() async {
        let reporter = RecordingReporter()
        let collector = makeCollector(reporter)
        defer { collector.close() }

        await sendARejectedReport(collector, reporter)

        #expect(logger.warnings == [
            """
            [TelemetryEventCollector] A telemetry report was rejected with status 401. Telemetry is paused \
            for 30 seconds.
            """,
        ])
    }

    @Test func pausesForTheFirstStepOfTheRejectionSchedule() async {
        let reporter = RecordingReporter()
        let collector = makeCollector(reporter)
        defer { collector.close() }

        await sendARejectedReport(collector, reporter)

        #expect(await sleeper.waitForRequestedWaits(2))
        #expect(sleeper.requestedWaits == [5, 30])
    }

    @Test func reportsOneFlushIntervalAfterThePauseEnds() async {
        let reporter = RecordingReporter()
        let collector = makeCollector(reporter)
        defer { collector.close() }
        await sendARejectedReport(collector, reporter)
        reporter.accept()

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await sleeper.waitForRequestedWaits(3))
        #expect(sleeper.requestedWaits == [5, 30, 20])
    }

    @Test func reportsWhatIsCollectedAfterThePause() async {
        let reporter = RecordingReporter()
        let collector = makeCollector(reporter)
        defer { collector.close() }
        await sendARejectedReport(collector, reporter)
        reporter.accept()
        #expect(await sleeper.letTheNextPendingWaitElapse())
        #expect(await sleeper.waitForRequestedWaits(3))

        collector.evaluatedConfig(makeEvent(key: "after-the-pause"))
        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await waitUntil { reporter.reports.count == 2 })
        #expect(reportedKeys(reporter.reports.last) == ["after-the-pause"])
    }

    @Test func discardsWhatWasCollectedWhileTheRejectedReportWasOnItsWay() async {
        let waitsBeforeAnswers = ManualSleeper()
        let reporter = RecordingReporter(waitingBeforeEachAnswerOn: waitsBeforeAnswers)
        let collector = makeCollector(reporter)
        defer { collector.close() }
        reporter.reject(status: 401)
        collector.evaluatedConfig(makeEvent(key: "rejected"))
        #expect(await sleeper.letTheNextPendingWaitElapse())
        #expect(await waitsBeforeAnswers.waitForRequestedWaits(1))
        collector.evaluatedConfig(makeEvent(key: "collected-while-the-report-was-on-its-way"))

        #expect(await waitsBeforeAnswers.letTheNextPendingWaitElapse())

        #expect(await waitUntil { logger.warnings.count == 1 })
        #expect(collector.pendingEventCount == 0)
    }

    @Test func sendsNoReportQueuedBehindTheRejectedOne() async {
        let waitsBeforeAnswers = ManualSleeper()
        let reporter = RecordingReporter(waitingBeforeEachAnswerOn: waitsBeforeAnswers)
        let collector = makeCollector(reporter)
        defer { collector.close() }
        reporter.reject(status: 401)
        collector.evaluatedConfig(makeEvent(key: "rejected"))
        #expect(await sleeper.letTheNextPendingWaitElapse())
        #expect(await waitsBeforeAnswers.waitForRequestedWaits(1))
        collector.evaluatedConfig(makeEvent(key: "queued-behind-the-rejected-report"))
        collector.updateContext(ConfigDirectorContext(id: "user-2"))

        #expect(await waitsBeforeAnswers.letTheNextPendingWaitElapse())

        #expect(await waitUntil { logger.warnings.count == 1 })
        await settle(0.1)
        #expect(reporter.reports.map(reportedKeys) == [["rejected"]])
    }

    @Test func doublesThePauseAfterASecondRejectedReportInARow() async {
        let reporter = RecordingReporter()
        let collector = makeCollector(reporter)
        defer { collector.close() }
        await sendARejectedReport(collector, reporter)
        #expect(await sleeper.letTheNextPendingWaitElapse())
        #expect(await sleeper.waitForRequestedWaits(3))
        collector.evaluatedConfig(makeEvent(key: "rejected-again"))

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await sleeper.waitForRequestedWaits(4))
        #expect(sleeper.requestedWaits == [5, 30, 20, 60])
    }

    @Test func startsTheScheduleOverAfterAnAcceptedReport() async {
        let reporter = RecordingReporter()
        let collector = makeCollector(reporter)
        defer { collector.close() }
        await sendARejectedReport(collector, reporter)
        reporter.accept()
        #expect(await sleeper.letTheNextPendingWaitElapse())
        #expect(await sleeper.waitForRequestedWaits(3))
        collector.evaluatedConfig(makeEvent(key: "accepted"))
        #expect(await sleeper.letTheNextPendingWaitElapse())
        #expect(await waitUntil { reporter.reports.count == 2 })
        #expect(await sleeper.waitForRequestedWaits(4))
        reporter.reject(status: 401)
        collector.evaluatedConfig(makeEvent(key: "rejected-after-an-accepted-report"))

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await sleeper.waitForRequestedWaits(5))
        #expect(sleeper.requestedWaits == [5, 30, 20, 20, 30])
    }

    @Test func reportsTheContextUpdatedDuringThePauseAfterThePause() async {
        let reporter = RecordingReporter()
        let collector = makeCollector(reporter)
        defer { collector.close() }
        await sendARejectedReport(collector, reporter)
        reporter.accept()

        collector.updateContext(ConfigDirectorContext(id: "user-2"))
        #expect(await sleeper.letTheNextPendingWaitElapse())
        #expect(await sleeper.waitForRequestedWaits(3))
        collector.evaluatedConfig(makeEvent(key: "after-the-pause"))
        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await waitUntil { reporter.reports.count == 2 })
        #expect(reporter.reports.last?.context == ConfigDirectorContext(id: "user-2"))
    }

    @Test func warnsOnlyThatTheReportWasRejectedWhenClosedWhileItWasOnItsWay() async {
        let waitsBeforeAnswers = ManualSleeper()
        let reporter = RecordingReporter(waitingBeforeEachAnswerOn: waitsBeforeAnswers)
        let collector = makeCollector(reporter)
        reporter.reject(status: 401)
        collector.evaluatedConfig(makeEvent(key: "rejected"))
        #expect(await sleeper.letTheNextPendingWaitElapse())
        #expect(await waitsBeforeAnswers.waitForRequestedWaits(1))
        collector.close()

        #expect(await waitsBeforeAnswers.letTheNextPendingWaitElapse())

        #expect(await waitUntil { !logger.warnings.isEmpty })
        #expect(logger.warnings == [
            "[TelemetryEventCollector] A telemetry report was rejected with status 401.",
        ])
        #expect(sleeper.requestedWaits == [5])
    }
}
