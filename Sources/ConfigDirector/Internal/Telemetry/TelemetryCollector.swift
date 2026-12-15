import Foundation

typealias TelemetryFactory = @Sendable (
    any EventReporter,
    any ConfigDirectorLogger,
    TelemetryOptions
) -> any TelemetryClient

struct TelemetryOptions: Sendable {
    var flushInterval: TimeInterval = 30
    var initialFlushDelay: TimeInterval = 5
    var queueLimit = 1000
    var sleeper: any Sleeper = RealTimeSleeper()
    var randomFraction: @Sendable () -> Double = { Double.random(in: 0 ..< 1) }
}

/// Collects what the SDK reports back to ConfigDirector.
///
/// ``evaluatedConfig(_:)`` is called from the client's hot path, so implementations must return
/// without doing any appreciable work.
protocol TelemetryClient: Sendable {
    func evaluatedConfig(_ event: EvaluatedConfigEvent)

    func recordInvalidContextSubmission(contextKindSample: String)

    func recordInvalidContextSubmission(contextSizeLimit: ContextSizeLimit)

    func trackedEvent(_ admission: TrackedEventAdmission, context: ConfigDirectorContext?)

    /// Reports the events collected so far against the previous context, and attributes the ones
    /// collected from now on to `context`.
    func updateContext(_ context: ConfigDirectorContext?)

    /// Reports everything collected so far without waiting for the next flush.
    func flush() async

    /// Reports whatever is left and releases every resource held.
    func close()
}

/// The default ``TelemetryClient``: it queues evaluations as they happen and hands them to an
/// ``EventReporter`` on an interval.
///
/// Collecting an event only appends it to a bounded in-memory queue, which is what keeps evaluating
/// a config cheap. Everything expensive happens in the reporter, on the cooperative pool.
final class TelemetryEventCollector: TelemetryClient {
    private struct State {
        var context: ConfigDirectorContext?
        var timer: Task<Void, Never>?
        var isPausedAfterARejectedReport = false
        var rejectedReportsInARow = 0
        var isClosed = false

        var isCollecting: Bool {
            !isClosed && !isPausedAfterARejectedReport
        }
    }

    private enum FlushOutcome {
        case accepted
        case nothingToReport
        case anotherFailure
        case pausedAfterARejectedReport(status: Int, pause: TelemetryPause)
        case rejectedAfterClose(status: Int)
        case answeredAfterClose

        static func ofAReport(
            _ reportOutcome: ReportOutcome,
            isClosed: Bool,
            rejectedReportsInARowBefore: Int,
            randomFraction: Double
        ) -> FlushOutcome {
            switch (reportOutcome, isClosed) {
            case let (.rejected(status), true):
                .rejectedAfterClose(status: status)
            case (_, true):
                .answeredAfterClose
            case (.accepted, false):
                .accepted
            case (.nothingToReport, false):
                .nothingToReport
            case (.anotherFailure, false):
                .anotherFailure
            case let (.rejected(status), false):
                .pausedAfterARejectedReport(
                    status: status,
                    pause: TelemetryPause.afterARejectedReport(
                        rejectedReportsInARowBefore: rejectedReportsInARowBefore,
                        randomFraction: randomFraction
                    )
                )
            }
        }
    }

    private let reporter: any EventReporter
    private let logger: any ConfigDirectorLogger
    private let options: TelemetryOptions
    private let queue: EventQueue<EvaluatedConfigEvent>
    private let invalidContextSubmissions = InvalidContextSubmissions()
    private let trackedEvents = TrackedEventQueue()
    private let flushes = SerialAsyncQueue()
    private let state = Locked(State())

    init(
        reporter: any EventReporter,
        logger: any ConfigDirectorLogger,
        options: TelemetryOptions = TelemetryOptions()
    ) {
        self.reporter = reporter
        self.logger = logger
        self.options = options
        queue = EventQueue(limit: options.queueLimit)

        startTimer(after: options.initialFlushDelay)
    }

    var pendingEventCount: Int {
        queue.events.count
    }

    func evaluatedConfig(_ event: EvaluatedConfigEvent) {
        guard state.withLock({ $0.isCollecting }) else { return }
        queue.push(event)
    }

    func recordInvalidContextSubmission(contextKindSample: String) {
        guard state.withLock({ $0.isCollecting }) else { return }
        invalidContextSubmissions.record(contextKindSample: contextKindSample)
    }

    func recordInvalidContextSubmission(contextSizeLimit: ContextSizeLimit) {
        guard state.withLock({ $0.isCollecting }) else { return }
        invalidContextSubmissions.record(contextSizeLimit: contextSizeLimit)
    }

    func trackedEvent(_ admission: TrackedEventAdmission, context _: ConfigDirectorContext?) {
        guard state.withLock({ $0.isCollecting }) else { return }

        for warning in trackedEvents.add(admission) {
            logger.warn("""
            \(warning.message) Further tracked events like it are not logged until the next telemetry \
            batch is sent.
            """)
        }
    }

    func updateContext(_ context: ConfigDirectorContext?) {
        guard !state.withLock({ $0.isClosed }) else { return }

        let pending = takeReport()
        state.withLock { $0.context = context }
        Task { [self] in await enqueueReport(pending) }

        startTimer(after: options.flushInterval)
    }

    func flush() async {
        guard state.withLock({ $0.isCollecting }) else { return }

        await enqueueReport(takeReport())
        startTimer(after: options.flushInterval)
    }

    func close() {
        let timer = state.withLock { state -> Task<Void, Never>? in
            guard !state.isClosed else { return nil }
            state.isClosed = true
            let running = state.timer
            state.timer = nil
            return running
        }
        timer?.cancel()

        let pending = takeReport()
        Task { [self] in
            await enqueueReport(pending)
            reporter.close()
            discardCollectedEvents()
        }
    }

    private func takeReport() -> EventReport? {
        let report = EventReport(
            snapshot: queue.takeSnapshot(),
            invalidContextSubmissions: invalidContextSubmissions.takeAggregated(),
            trackedEvents: trackedEvents.takeBatch(),
            context: state.withLock { $0.context }
        )
        return report.isEmpty ? nil : report
    }

    /// Sends `report` after whatever is already in flight, so batches reach the server in the order
    /// they were collected.
    private func enqueueReport(_ report: EventReport?) async {
        guard let report else { return }

        await flushes.enqueue { [self] in await send(report) }
    }

    private func send(_ report: EventReport) async {
        guard !state.withLock({ $0.isPausedAfterARejectedReport }) else { return }

        let reportOutcome = await reporter.report(report)
        let randomFraction = options.randomFraction()
        let (flushOutcome, timerToCancel) = state.withLock { state -> (FlushOutcome, Task<Void, Never>?) in
            let flushOutcome = FlushOutcome.ofAReport(
                reportOutcome,
                isClosed: state.isClosed,
                rejectedReportsInARowBefore: state.rejectedReportsInARow,
                randomFraction: randomFraction
            )
            switch flushOutcome {
            case .accepted:
                state.rejectedReportsInARow = 0
                return (flushOutcome, nil)
            case let .pausedAfterARejectedReport(_, pause):
                state.rejectedReportsInARow = pause.rejectedReportsInARow
                state.isPausedAfterARejectedReport = true
                let running = state.timer
                state.timer = nil
                return (flushOutcome, running)
            case .nothingToReport, .anotherFailure, .rejectedAfterClose, .answeredAfterClose:
                return (flushOutcome, nil)
            }
        }
        timerToCancel?.cancel()

        switch flushOutcome {
        case .accepted, .nothingToReport, .anotherFailure, .answeredAfterClose:
            break
        case let .pausedAfterARejectedReport(status, pause):
            discardCollectedEvents()
            logger.warn("""
            [TelemetryEventCollector] A telemetry report was rejected with status \(status). Telemetry is \
            paused for \(waitInWords(pause.duration)).
            """)
            collectAgain(after: pause.duration)
        case let .rejectedAfterClose(status):
            logger.warn("[TelemetryEventCollector] A telemetry report was rejected with status \(status).")
        }
    }

    private func collectAgain(after pause: TimeInterval) {
        let sleeper = options.sleeper
        let collectingAgain = Task { [weak self] in
            guard await (try? sleeper.sleep(seconds: pause)) != nil, let self else { return }

            let isCollectingAgain = state.withLock { state -> Bool in
                guard !state.isClosed else { return false }
                state.isPausedAfterARejectedReport = false
                return true
            }
            guard isCollectingAgain else { return }

            discardCollectedEvents()
            startTimer(after: options.flushInterval)
        }

        let timerToCancel = state.withLock { state -> Task<Void, Never>? in
            guard !state.isClosed else { return collectingAgain }
            let running = state.timer
            state.timer = collectingAgain
            return running
        }
        timerToCancel?.cancel()
    }

    private func discardCollectedEvents() {
        queue.clear()
        invalidContextSubmissions.clear()
        trackedEvents.clear()
    }

    private func startTimer(after delay: TimeInterval) {
        let sleeper = options.sleeper
        let timer = Task { [weak self] in
            var next = delay
            while !Task.isCancelled {
                guard await (try? sleeper.sleep(seconds: next)) != nil, let self else { return }

                await enqueueReport(takeReport())
                next = options.flushInterval
            }
        }

        let timerToCancel = state.withLock { state -> Task<Void, Never>? in
            guard state.isCollecting else { return timer }
            let running = state.timer
            state.timer = timer
            return running
        }
        timerToCancel?.cancel()
    }
}
