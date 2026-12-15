@testable import ConfigDirector
import Foundation
import Testing

struct ConfigDirectorClientRejectedPollTests {
    private let fixture = ClientFixture()
    private let sleeper = ManualSleeper()
    private let logger = RecordingLogger()

    private func makeClient(
        pollingInterval: TimeInterval,
        timeout: TimeInterval = 1
    ) throws -> ConfigDirectorClient {
        try fixture.makeClient(
            mode: .polling,
            timeout: timeout,
            logger: logger,
            makeTransport: transportWaiting(on: sleeper, pollingEvery: pollingInterval)
        )
    }

    private func rejectPoll(statusCode: Int, answer: String = "") {
        StubURLProtocol.enqueue([.json(answer, statusCode: statusCode)], for: fixture.pollURL)
    }

    @Test func servesTheNewValuesOnceAPollIsAcceptedAfterItWasRejected() async throws {
        rejectPoll(statusCode: 404)
        fixture.servePolling(servedConfigSet)
        let client = try makeClient(pollingInterval: 60)
        defer { client.close() }
        await client.initialize()
        #expect(client.isReady == false)

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await waitUntil { client.isReady })
        #expect(client.value(for: "dark-mode", default: false))
        #expect(sleeper.requestedWaits.first == 60)
    }

    @Test func pollsAgainAfterTheRejectionWaitWhenItIsLongerThanThePollingInterval() async throws {
        rejectPoll(statusCode: 404)
        let client = try makeClient(pollingInterval: 10)
        defer { client.close() }

        await client.initialize()

        #expect(await sleeper.waitForRequestedWaits(1))
        #expect(sleeper.requestedWaits == [30])
    }

    @Test func logsOneErrorNamingTheStatusTheAnswerAndTheNextWait() async throws {
        rejectPoll(statusCode: 404, answer: "not found")
        let client = try makeClient(pollingInterval: 10)
        defer { client.close() }

        await client.initialize()

        #expect(logger.errorLines == [
            """
            The connection was rejected: Connection failed with status: 404 (not found). The client will try \
            again in 30 seconds. (HTTP 404)
            """,
        ])
    }

    @Test func logsOneWarningNamingTheNextWaitForALaterRejectedPollOfTheRun() async throws {
        rejectPoll(statusCode: 404, answer: "not found")
        rejectPoll(statusCode: 404, answer: "not found")
        let client = try makeClient(pollingInterval: 10)
        defer { client.close() }
        await client.initialize()

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await waitUntil { !logger.warnings.isEmpty })
        #expect(logger.warnings == [
            """
            [PollingTransport] Connection failed with status: 404 (not found) again. The client will try \
            again in 1 minute.
            """,
        ])
        #expect(logger.errors.count == 1)
    }

    @Test func startsOverAndReportsInFullARejectionAfterAnAcceptedPoll() async throws {
        rejectPoll(statusCode: 404)
        fixture.servePolling(servedConfigSet)
        rejectPoll(statusCode: 404)
        let client = try makeClient(pollingInterval: 10)
        defer { client.close() }
        await client.initialize()
        #expect(await sleeper.letTheNextPendingWaitElapse())
        #expect(await waitUntil { client.isReady })

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await sleeper.waitForRequestedWaits(3))
        #expect(sleeper.requestedWaits == [30, 10, 30])
        #expect(await waitUntil { logger.errorLines.count == 2 })
        #expect(logger.errorLines.last == """
        The connection was rejected: Connection failed with status: 404. The client will try again in \
        30 seconds. (HTTP 404)
        """)
    }

    @Test func stopsInitializingWhenAScheduledPollIsRejectedAfterInitializeTimedOut() async throws {
        StubURLProtocol.enqueue([.json("", statusCode: 503)], for: fixture.pollURL)
        rejectPoll(statusCode: 404)
        let client = try makeClient(pollingInterval: 60, timeout: 0.1)
        defer { client.close() }
        await client.initialize()
        #expect(client.isInitializing)

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await waitUntil { !client.isInitializing })
    }

    @Test func reportsARejectedContextUpdateDuringTheWaitInFullAndCountsIt() async throws {
        rejectPoll(statusCode: 404)
        rejectPoll(statusCode: 404)
        let client = try makeClient(pollingInterval: 10)
        defer { client.close() }
        await client.initialize()

        await client.updateContext(ConfigDirectorContext(id: "user-2"))

        #expect(logger.errors == ["The connection was rejected", "The connection was rejected"])
        #expect(await sleeper.waitForRequestedWaits(2))
        #expect(sleeper.requestedWaits == [30, 60])
    }

    @Test func pollsOnItsIntervalAgainOnceAPollIsAccepted() async throws {
        rejectPoll(statusCode: 404)
        fixture.servePolling(servedConfigSet)
        let client = try makeClient(pollingInterval: 10)
        defer { client.close() }
        await client.initialize()

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await sleeper.waitForRequestedWaits(2))
        #expect(sleeper.requestedWaits == [30, 10])
    }

    @Test func sendsARequestAtOnceWhenTheContextIsUpdatedDuringTheWait() async throws {
        rejectPoll(statusCode: 404)
        fixture.servePolling(servedConfigSet)
        let client = try makeClient(pollingInterval: 60)
        defer { client.close() }
        await client.initialize()

        await client.updateContext(ConfigDirectorContext(id: "user-2"))

        #expect(client.isReady)
        #expect(fixture.pollRequests.count == 2)
    }

    @Test func sendsARequestAtOnceWhenInitializeIsCalledAgainDuringTheWait() async throws {
        rejectPoll(statusCode: 404)
        fixture.servePolling(servedConfigSet)
        let client = try makeClient(pollingInterval: 60)
        defer { client.close() }
        await client.initialize()

        await client.initialize()

        #expect(client.isReady)
        #expect(fixture.pollRequests.count == 2)
    }

    @Test func sendsARequestAtOnceWhenTheNetworkIsResumedDuringTheWait() async throws {
        rejectPoll(statusCode: 404)
        fixture.servePolling(servedConfigSet)
        let client = try makeClient(pollingInterval: 60)
        defer { client.close() }
        await client.initialize()
        client.pauseNetwork()

        await client.resumeNetwork()

        #expect(client.isReady)
        #expect(fixture.pollRequests.count == 2)
    }

    @Test func sendsNoPollOnceClosedDuringTheWait() async throws {
        rejectPoll(statusCode: 404)
        let client = try makeClient(pollingInterval: 60)
        await client.initialize()
        #expect(await sleeper.waitForRequestedWaits(1))

        client.close()

        #expect(await waitUntil { sleeper.pendingWaitCount == 0 })
        await settle(0.1)
        #expect(fixture.pollRequests.count == 1)
    }
}
