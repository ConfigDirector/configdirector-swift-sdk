@testable import ConfigDirector
import Foundation
import Testing

private func rejection(_ rejectionsInARowBefore: Int, _ randomFraction: Double) -> RetryOfAFailedRequest {
    RetryOfAFailedRequest.afterAFailedRequest(
        requestRejected: true,
        rejectionsInARowBefore: rejectionsInARowBefore,
        failedAttemptsInARow: rejectionsInARowBefore + 1,
        applicationAskedForTheRequest: false,
        randomFraction: randomFraction
    )
}

private func anotherFailure(_ failedAttemptsInARow: Int, _ randomFraction: Double) -> RetryOfAFailedRequest {
    RetryOfAFailedRequest.afterAFailedRequest(
        requestRejected: false,
        rejectionsInARowBefore: 0,
        failedAttemptsInARow: failedAttemptsInARow,
        applicationAskedForTheRequest: false,
        randomFraction: randomFraction
    )
}

struct RejectionStatusTests {
    @Test func a400IsARejection() {
        #expect(400.isRejectionStatus)
    }

    @Test func a401IsARejection() {
        #expect(401.isRejectionStatus)
    }

    @Test func a404IsARejection() {
        #expect(404.isRejectionStatus)
    }

    @Test func a499IsARejection() {
        #expect(499.isRejectionStatus)
    }

    @Test func a429IsNotARejection() {
        #expect(429.isRejectionStatus == false)
    }

    @Test func a500IsNotARejection() {
        #expect(500.isRejectionStatus == false)
    }

    @Test func a200IsNotARejection() {
        #expect(200.isRejectionStatus == false)
    }
}

struct WaitAfterARejectedRequestTests {
    @Test func isAtLeast30SecondsAfterTheFirstRejection() {
        #expect(rejection(0, randomFractionOfTheShortestWait).wait == 30)
    }

    @Test func isUnder1MinuteAfterTheFirstRejection() {
        #expect(rejection(0, randomFractionOfTheLongestWait).wait == 59.999)
    }

    @Test func isAtLeast1MinuteAfterTheSecondRejectionInARow() {
        #expect(rejection(1, randomFractionOfTheShortestWait).wait == 60)
    }

    @Test func isUnder2MinutesAfterTheSecondRejectionInARow() {
        #expect(rejection(1, randomFractionOfTheLongestWait).wait == 119.999)
    }

    @Test func isAtLeast2MinutesAfterTheThirdRejectionInARow() {
        #expect(rejection(2, randomFractionOfTheShortestWait).wait == 120)
    }

    @Test func isUnder4MinutesAfterTheThirdRejectionInARow() {
        #expect(rejection(2, randomFractionOfTheLongestWait).wait == 239.999)
    }

    @Test func isAtLeast4MinutesAfterTheFourthRejectionInARow() {
        #expect(rejection(3, randomFractionOfTheShortestWait).wait == 240)
    }

    @Test func isUnder8MinutesAfterTheFourthRejectionInARow() {
        #expect(rejection(3, randomFractionOfTheLongestWait).wait == 479.999)
    }

    @Test func isAtLeast8MinutesAfterTheFifthRejectionInARow() {
        #expect(rejection(4, randomFractionOfTheShortestWait).wait == 480)
    }

    @Test func isUnder16MinutesAfterTheFifthRejectionInARow() {
        #expect(rejection(4, randomFractionOfTheLongestWait).wait == 959.999)
    }

    @Test func isAtLeast16MinutesAfterTheSixthRejectionInARow() {
        #expect(rejection(5, randomFractionOfTheShortestWait).wait == 960)
    }

    @Test func isUnder32MinutesAfterTheSixthRejectionInARow() {
        #expect(rejection(5, randomFractionOfTheLongestWait).wait == 1919.999)
    }

    @Test func isAtLeast30MinutesAfterTheSeventhRejectionInARow() {
        #expect(rejection(6, randomFractionOfTheShortestWait).wait == 1800)
    }

    @Test func isUnder60MinutesAfterTheSeventhRejectionInARow() {
        #expect(rejection(6, randomFractionOfTheLongestWait).wait == 3599.999)
    }

    @Test func isAtLeast30MinutesAfterTheTwentiethRejectionInARow() {
        #expect(rejection(19, randomFractionOfTheShortestWait).wait == 1800)
    }

    @Test func isUnder60MinutesAfterTheTwentiethRejectionInARow() {
        #expect(rejection(19, randomFractionOfTheLongestWait).wait == 3599.999)
    }

    @Test func countsTheRejectionInTheRun() {
        #expect(rejection(3, randomFractionOfTheShortestWait).rejectionsInARow == 4)
    }
}

struct ReportOfARejectedRequestTests {
    @Test func theFirstRejectionOfARunIsReportedInFull() {
        #expect(rejection(0, randomFractionOfTheShortestWait) == RetryOfAFailedRequest(
            kind: .rejectionReportedInFull,
            rejectionsInARow: 1,
            wait: 30
        ))
    }

    @Test func aLaterRejectionOfARunIsLoggedAsAWarning() {
        #expect(rejection(1, randomFractionOfTheShortestWait) == RetryOfAFailedRequest(
            kind: .rejectionLoggedAsAWarning,
            rejectionsInARow: 2,
            wait: 60
        ))
    }

    @Test func aLaterRejectionOfARequestTheApplicationAskedForIsReportedInFull() {
        let retry = RetryOfAFailedRequest.afterAFailedRequest(
            requestRejected: true,
            rejectionsInARowBefore: 2,
            failedAttemptsInARow: 1,
            applicationAskedForTheRequest: true,
            randomFraction: randomFractionOfTheShortestWait
        )

        #expect(retry == RetryOfAFailedRequest(
            kind: .rejectionReportedInFull,
            rejectionsInARow: 3,
            wait: 120
        ))
    }
}

struct WaitAfterAnotherFailureTests {
    @Test func isAtLeast1SecondAfterTheFirstFailedAttempt() {
        #expect(anotherFailure(1, randomFractionOfTheShortestWait).wait == 1)
    }

    @Test func isUnder2SecondsAfterTheFirstFailedAttempt() {
        #expect(anotherFailure(1, randomFractionOfTheLongestWait).wait == 1.999)
    }

    @Test func isAtLeast4SecondsAfterTheThirdFailedAttemptInARow() {
        #expect(anotherFailure(3, randomFractionOfTheShortestWait).wait == 4)
    }

    @Test func isUnder8SecondsAfterTheThirdFailedAttemptInARow() {
        #expect(anotherFailure(3, randomFractionOfTheLongestWait).wait == 7.999)
    }

    @Test func isAtLeast256SecondsAfterTheNinthFailedAttemptInARow() {
        #expect(anotherFailure(9, randomFractionOfTheShortestWait).wait == 256)
    }

    @Test func isUnder512SecondsAfterTheNinthFailedAttemptInARow() {
        #expect(anotherFailure(9, randomFractionOfTheLongestWait).wait == 511.999)
    }

    @Test func isAtLeast256SecondsAfterTheThirtiethFailedAttemptInARow() {
        #expect(anotherFailure(30, randomFractionOfTheShortestWait).wait == 256)
    }

    @Test func isUnder512SecondsAfterTheThirtiethFailedAttemptInARow() {
        #expect(anotherFailure(30, randomFractionOfTheLongestWait).wait == 511.999)
    }

    @Test func isNotARejection() {
        let retry = anotherFailure(1, randomFractionOfTheShortestWait)

        #expect(retry == RetryOfAFailedRequest(kind: .anotherFailure, rejectionsInARow: 0, wait: 1))
    }

    @Test func leavesTheCountOfRejectionsInARowAsItWas() {
        let retry = RetryOfAFailedRequest.afterAFailedRequest(
            requestRejected: false,
            rejectionsInARowBefore: 3,
            failedAttemptsInARow: 4,
            applicationAskedForTheRequest: false,
            randomFraction: randomFractionOfTheShortestWait
        )

        #expect(retry.rejectionsInARow == 3)
    }
}
