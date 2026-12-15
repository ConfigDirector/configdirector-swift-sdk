@testable import ConfigDirector
import Foundation

final class RecordingReporter: EventReporter, Sendable {
    private struct State {
        var reports: [EventReport] = []
        var sawMainThread = false
        var outcome = ReportOutcome.accepted
    }

    private let state = Locked(State())
    private let sleeperBeforeEachAnswer: (any Sleeper)?

    init(waitingBeforeEachAnswerOn sleeper: (any Sleeper)? = nil) {
        sleeperBeforeEachAnswer = sleeper
    }

    var reports: [EventReport] {
        state.withLock { $0.reports }
    }

    var sawMainThread: Bool {
        state.withLock { $0.sawMainThread }
    }

    func reject(status: Int) {
        state.withLock { $0.outcome = .rejected(status: status) }
    }

    func accept() {
        state.withLock { $0.outcome = .accepted }
    }

    func report(_ report: EventReport) async -> ReportOutcome {
        _ = report.snapshot.events.map { $0.compacted() }

        state.withLock { state in
            state.reports.append(report)
            state.sawMainThread = state.sawMainThread || Thread.isMainThread
        }
        try? await sleeperBeforeEachAnswer?.sleep(seconds: 0)
        return state.withLock { $0.outcome }
    }

    func close() {}
}
