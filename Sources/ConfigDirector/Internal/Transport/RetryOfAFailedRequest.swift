import Foundation

private let millisecondsPerSecond = 1000
private let millisecondsPerMinute = 60000
private let secondsPerMinute = 60
private let doublingRejectionStepsMinutes = [1, 2, 4, 8, 16, 32]
private let longestRejectionStepMinutes = 60
private let largestReconnectStepExponent = 9

enum RetryKind: Equatable {
    case rejectionReportedInFull
    case rejectionLoggedAsAWarning
    case anotherFailure
}

struct RetryOfAFailedRequest: Equatable {
    var kind: RetryKind
    var rejectionsInARow: Int
    var wait: TimeInterval

    static func afterAFailedRequest(
        requestRejected: Bool,
        rejectionsInARowBefore: Int,
        failedAttemptsInARow: Int,
        applicationAskedForTheRequest: Bool,
        randomFraction: Double
    ) -> RetryOfAFailedRequest {
        guard requestRejected else {
            return RetryOfAFailedRequest(
                kind: .anotherFailure,
                rejectionsInARow: rejectionsInARowBefore,
                wait: waitSpreadOverStep(
                    reconnectStepMilliseconds(failedAttemptsInARow: failedAttemptsInARow),
                    randomFraction: randomFraction
                )
            )
        }

        return afterARejectedRequest(
            rejectionsInARowBefore: rejectionsInARowBefore,
            applicationAskedForTheRequest: applicationAskedForTheRequest,
            randomFraction: randomFraction
        )
    }

    static func afterAFailedPoll(
        pollRejected: Bool,
        rejectionsInARowBefore: Int,
        applicationAskedForThePoll: Bool,
        randomFraction: Double,
        pollingInterval: TimeInterval
    ) -> RetryOfAFailedRequest {
        guard pollRejected else {
            return RetryOfAFailedRequest(
                kind: .anotherFailure,
                rejectionsInARow: rejectionsInARowBefore,
                wait: pollingInterval
            )
        }

        var retry = afterARejectedRequest(
            rejectionsInARowBefore: rejectionsInARowBefore,
            applicationAskedForTheRequest: applicationAskedForThePoll,
            randomFraction: randomFraction
        )
        retry.wait = max(pollingInterval, retry.wait)
        return retry
    }

    private static func afterARejectedRequest(
        rejectionsInARowBefore: Int,
        applicationAskedForTheRequest: Bool,
        randomFraction: Double
    ) -> RetryOfAFailedRequest {
        let rejectionsInARow = rejectionsInARowBefore + 1
        let firstRejectionOfTheRun = rejectionsInARowBefore == 0
        let reportedInFull = firstRejectionOfTheRun || applicationAskedForTheRequest
        return RetryOfAFailedRequest(
            kind: reportedInFull ? .rejectionReportedInFull : .rejectionLoggedAsAWarning,
            rejectionsInARow: rejectionsInARow,
            wait: waitSpreadOverStep(
                rejectionStepMilliseconds(rejectionsInARow: rejectionsInARow),
                randomFraction: randomFraction
            )
        )
    }
}

struct TelemetryPause: Equatable {
    var rejectedReportsInARow: Int
    var duration: TimeInterval

    static func afterARejectedReport(
        rejectedReportsInARowBefore: Int,
        randomFraction: Double
    ) -> TelemetryPause {
        let rejectedReportsInARow = rejectedReportsInARowBefore + 1
        return TelemetryPause(
            rejectedReportsInARow: rejectedReportsInARow,
            duration: waitSpreadOverStep(
                rejectionStepMilliseconds(rejectionsInARow: rejectedReportsInARow),
                randomFraction: randomFraction
            )
        )
    }
}

extension Int {
    var isRejectionStatus: Bool {
        (400 ..< 500).contains(self) && self != 429
    }
}

func waitInWords(_ wait: TimeInterval) -> String {
    let wholeSeconds = Int(wait.rounded())
    if wholeSeconds < secondsPerMinute {
        return countInWords(wholeSeconds, unit: "second")
    }
    return countInWords(Int((wait / Double(secondsPerMinute)).rounded()), unit: "minute")
}

private func rejectionStepMilliseconds(rejectionsInARow: Int) -> Int {
    let stepIndex = rejectionsInARow - 1
    let stepMinutes = doublingRejectionStepsMinutes.indices.contains(stepIndex)
        ? doublingRejectionStepsMinutes[stepIndex]
        : longestRejectionStepMinutes
    return stepMinutes * millisecondsPerMinute
}

private func reconnectStepMilliseconds(failedAttemptsInARow: Int) -> Int {
    let exponent = min(failedAttemptsInARow, largestReconnectStepExponent)
    return (1 << exponent) * millisecondsPerSecond
}

private func waitSpreadOverStep(_ stepMilliseconds: Int, randomFraction: Double) -> TimeInterval {
    let fixedHalf = Double(stepMilliseconds) / 2
    let waitMilliseconds = (fixedHalf + randomFraction * fixedHalf).rounded(.down)
    return waitMilliseconds / Double(millisecondsPerSecond)
}

private func countInWords(_ count: Int, unit: String) -> String {
    count == 1 ? "\(count) \(unit)" : "\(count) \(unit)s"
}
