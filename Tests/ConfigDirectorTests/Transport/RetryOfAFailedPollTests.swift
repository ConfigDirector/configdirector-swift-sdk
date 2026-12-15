@testable import ConfigDirector
import Foundation
import Testing

struct WaitAfterAFailedPollTests {
    @Test func theSecondRejectedPollInARowWaitsOutTheRejectionWaitWhenItIsLongerThanThePollingInterval() {
        let retry = RetryOfAFailedRequest.afterAFailedPoll(
            pollRejected: true,
            rejectionsInARowBefore: 1,
            applicationAskedForThePoll: false,
            randomFraction: randomFractionOfTheShortestWait,
            pollingInterval: 30
        )

        #expect(retry == RetryOfAFailedRequest(
            kind: .rejectionLoggedAsAWarning,
            rejectionsInARow: 2,
            wait: 60
        ))
    }

    @Test func aRejectedPollWaitsOutThePollingIntervalWhenItIsLongerThanTheRejectionWait() {
        let retry = RetryOfAFailedRequest.afterAFailedPoll(
            pollRejected: true,
            rejectionsInARowBefore: 0,
            applicationAskedForThePoll: false,
            randomFraction: randomFractionOfTheLongestWait,
            pollingInterval: 300
        )

        #expect(retry == RetryOfAFailedRequest(
            kind: .rejectionReportedInFull,
            rejectionsInARow: 1,
            wait: 300
        ))
    }

    @Test func theSeventhRejectedPollInARowWaitsUpTo60Minutes() {
        let retry = RetryOfAFailedRequest.afterAFailedPoll(
            pollRejected: true,
            rejectionsInARowBefore: 6,
            applicationAskedForThePoll: false,
            randomFraction: randomFractionOfTheLongestWait,
            pollingInterval: 300
        )

        #expect(retry == RetryOfAFailedRequest(
            kind: .rejectionLoggedAsAWarning,
            rejectionsInARow: 7,
            wait: 3599.999
        ))
    }

    @Test func aRejectedPollAddsOneToTheRejectionsInARow() {
        let retry = RetryOfAFailedRequest.afterAFailedPoll(
            pollRejected: true,
            rejectionsInARowBefore: 2,
            applicationAskedForThePoll: false,
            randomFraction: randomFractionOfTheShortestWait,
            pollingInterval: 30
        )

        #expect(retry.rejectionsInARow == 3)
    }

    @Test func theFirstRejectedPollOfARunIsReportedInFull() {
        let retry = RetryOfAFailedRequest.afterAFailedPoll(
            pollRejected: true,
            rejectionsInARowBefore: 0,
            applicationAskedForThePoll: false,
            randomFraction: randomFractionOfTheShortestWait,
            pollingInterval: 30
        )

        #expect(retry == RetryOfAFailedRequest(kind: .rejectionReportedInFull, rejectionsInARow: 1, wait: 30))
    }

    @Test func aLaterRejectedPollOfARunIsLoggedAsAWarning() {
        let retry = RetryOfAFailedRequest.afterAFailedPoll(
            pollRejected: true,
            rejectionsInARowBefore: 1,
            applicationAskedForThePoll: false,
            randomFraction: randomFractionOfTheShortestWait,
            pollingInterval: 30
        )

        #expect(retry == RetryOfAFailedRequest(
            kind: .rejectionLoggedAsAWarning,
            rejectionsInARow: 2,
            wait: 60
        ))
    }

    @Test func aLaterRejectedPollTheApplicationAskedForIsReportedInFull() {
        let retry = RetryOfAFailedRequest.afterAFailedPoll(
            pollRejected: true,
            rejectionsInARowBefore: 1,
            applicationAskedForThePoll: true,
            randomFraction: randomFractionOfTheShortestWait,
            pollingInterval: 30
        )

        #expect(retry == RetryOfAFailedRequest(kind: .rejectionReportedInFull, rejectionsInARow: 2, wait: 60))
    }

    @Test func aPollThatFailedWithoutBeingRejectedIsRetriedOnThePollingInterval() {
        let retry = RetryOfAFailedRequest.afterAFailedPoll(
            pollRejected: false,
            rejectionsInARowBefore: 0,
            applicationAskedForThePoll: false,
            randomFraction: randomFractionOfTheShortestWait,
            pollingInterval: 30
        )

        #expect(retry == RetryOfAFailedRequest(kind: .anotherFailure, rejectionsInARow: 0, wait: 30))
    }

    @Test func aPollThatFailedWithoutBeingRejectedLeavesTheRejectionsInARowAsTheyWere() {
        let retry = RetryOfAFailedRequest.afterAFailedPoll(
            pollRejected: false,
            rejectionsInARowBefore: 3,
            applicationAskedForThePoll: false,
            randomFraction: randomFractionOfTheShortestWait,
            pollingInterval: 30
        )

        #expect(retry.rejectionsInARow == 3)
    }
}

struct TelemetryPauseTests {
    @Test func isAtLeast30SecondsAfterTheFirstRejectedReport() {
        let pause = TelemetryPause.afterARejectedReport(
            rejectedReportsInARowBefore: 0,
            randomFraction: randomFractionOfTheShortestWait
        )

        #expect(pause.duration == 30)
    }

    @Test func isUnder1MinuteAfterTheFirstRejectedReport() {
        let pause = TelemetryPause.afterARejectedReport(
            rejectedReportsInARowBefore: 0,
            randomFraction: randomFractionOfTheLongestWait
        )

        #expect(pause.duration == 59.999)
    }

    @Test func isAtLeast2MinutesAfterTheThirdRejectedReportInARow() {
        let pause = TelemetryPause.afterARejectedReport(
            rejectedReportsInARowBefore: 2,
            randomFraction: randomFractionOfTheShortestWait
        )

        #expect(pause.duration == 120)
    }

    @Test func isUnder60MinutesAfterTheTwentiethRejectedReportInARow() {
        let pause = TelemetryPause.afterARejectedReport(
            rejectedReportsInARowBefore: 19,
            randomFraction: randomFractionOfTheLongestWait
        )

        #expect(pause.duration == 3599.999)
    }

    @Test func countsTheRejectedReportInTheRun() {
        let pause = TelemetryPause.afterARejectedReport(
            rejectedReportsInARowBefore: 2,
            randomFraction: randomFractionOfTheShortestWait
        )

        #expect(pause.rejectedReportsInARow == 3)
    }
}

struct WaitInWordsTests {
    @Test func namesAWaitUnderAMinuteInWholeSeconds() {
        #expect(waitInWords(43.2) == "43 seconds")
    }

    @Test func namesAWaitOfOneSecondInTheSingular() {
        #expect(waitInWords(1) == "1 second")
    }

    @Test func namesAWaitThatRoundsUpToSixtySecondsAsAMinute() {
        #expect(waitInWords(59.999) == "1 minute")
    }

    @Test func namesAWaitOfAMinuteInTheSingular() {
        #expect(waitInWords(60) == "1 minute")
    }

    @Test func namesALongerWaitInWholeMinutes() {
        #expect(waitInWords(2700) == "45 minutes")
    }
}
