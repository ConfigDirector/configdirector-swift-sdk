import Foundation

protocol TelemetryReportWriter {
    func json(of evaluation: AggregatedEvent<EvaluatedConfigEvent>) throws -> Data

    func body(
        holding evaluations: [AggregatedEvent<EvaluatedConfigEvent>],
        evaluationsDropped: Int
    ) throws -> Data
}

enum BoundedTelemetryReport {
    case whole(body: Data)
    case entriesLeftOut(body: Data, evaluationsLeftOut: Int)
}

enum TelemetryReportSizeLimit {
    static let bytes = 10_485_760

    private static let entrySeparatorBytes = ",".utf8.count

    static func boundedReport(
        holding evaluations: [AggregatedEvent<EvaluatedConfigEvent>],
        evaluationsDroppedByTheQueue: Int,
        writer: some TelemetryReportWriter
    ) throws -> BoundedTelemetryReport {
        let bodyWithoutEvaluations = try writer.body(
            holding: [],
            evaluationsDropped: evaluationsDroppedByTheQueue
        )
        let bytesAroundTheCount = bodyWithoutEvaluations.count - digits(of: evaluationsDroppedByTheQueue)

        var fittingEntryCount = 0
        var fittingEntryBytes = 0
        var evaluationsLeftOut = evaluations.reduce(0) { $0 + $1.count }
        for evaluation in evaluations {
            let separatorBytes = fittingEntryCount == 0 ? 0 : entrySeparatorBytes
            let entryBytes = try separatorBytes + writer.json(of: evaluation).count
            let evaluationsLeftOutIfKept = evaluationsLeftOut - evaluation.count
            let reportBytesIfKept = bytesAroundTheCount
                + digits(of: evaluationsDroppedByTheQueue + evaluationsLeftOutIfKept)
                + fittingEntryBytes
                + entryBytes
            guard reportBytesIfKept <= bytes else { break }

            fittingEntryCount += 1
            fittingEntryBytes += entryBytes
            evaluationsLeftOut = evaluationsLeftOutIfKept
        }

        let everyEvaluationFits = evaluationsLeftOut == 0
        if everyEvaluationFits {
            return try .whole(body: writer.body(
                holding: evaluations,
                evaluationsDropped: evaluationsDroppedByTheQueue
            ))
        }

        return try .entriesLeftOut(
            body: writer.body(
                holding: Array(evaluations.prefix(fittingEntryCount)),
                evaluationsDropped: evaluationsDroppedByTheQueue + evaluationsLeftOut
            ),
            evaluationsLeftOut: evaluationsLeftOut
        )
    }

    private static func digits(of count: Int) -> Int {
        String(count).utf8.count
    }
}
