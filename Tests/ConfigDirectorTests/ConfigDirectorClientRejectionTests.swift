@testable import ConfigDirector
import Foundation
import Testing

struct ConfigDirectorClientRejectionTests {
    private let fixture = ClientFixture()
    private let sleeper = ManualSleeper()
    private let logger = RecordingLogger()

    private func makeClient(timeout: TimeInterval = 1) throws -> ConfigDirectorClient {
        try fixture.makeClient(timeout: timeout, logger: logger, makeTransport: transportWaiting(on: sleeper))
    }

    private func serveAStreamThatEnds() {
        StubURLProtocol.enqueue([.init(chunks: [sseEvent(servedConfigSet)])], for: fixture.streamURL)
    }

    @Test func becomesReadyOnTheRetryAfterItsClientSDKKeyWasRejected() async throws {
        fixture.rejectStream(statusCode: 401)
        fixture.serveStream(servedConfigSet)
        let client = try makeClient()
        defer { client.close() }
        let events = StreamReader(client.events)
        await client.initialize()
        #expect(client.isReady == false)

        #expect(await sleeper.letTheNextPendingWaitElapse())

        let ready = await events.next { event in
            guard case .ready(.initialization) = event else { return false }
            return true
        }
        #expect(ready != nil)
        #expect(client.isReady)
        #expect(client.value(for: "dark-mode", default: false))
        #expect(fixture.streamRequests.count == 2)
    }

    @Test func initializeReturnsAtOnceWhenTheConnectionIsRejected() async throws {
        fixture.rejectStream(statusCode: 401)
        let client = try makeClient(timeout: 5)
        defer { client.close() }

        let startedAt = Date()
        await client.initialize()

        #expect(Date().timeIntervalSince(startedAt) < 2, "initialize waited for its timeout")
        #expect(client.isReady == false)
    }

    @Test func logsOneErrorNamingTheStatusAndTheNextWait() async throws {
        fixture.rejectStream(statusCode: 401)
        let client = try makeClient()
        defer { client.close() }

        await client.initialize()

        #expect(logger.errorLines == [
            """
            The connection was rejected: Connection failed with status: 401. The client will try again in \
            30 seconds. (HTTP 401)
            """,
        ])
    }

    @Test func waitsTheSecondStepAfterASecondRejectionInARow() async throws {
        fixture.rejectStream(statusCode: 401)
        fixture.rejectStream(statusCode: 403)
        let client = try makeClient()
        defer { client.close() }
        await client.initialize()

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await sleeper.waitForRequestedWaits(2))
        #expect(sleeper.requestedWaits == [30, 60])
    }

    @Test func logsOneWarningNamingTheStatusAndTheNextWaitForALaterRejectionOfTheRun() async throws {
        fixture.rejectStream(statusCode: 401)
        fixture.rejectStream(statusCode: 401)
        let client = try makeClient()
        defer { client.close() }
        await client.initialize()

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await waitUntil { !logger.warnings.isEmpty })
        #expect(logger.warnings == [
            """
            [StreamingTransport] Connection failed with status: 401 again. The client will try again in \
            1 minute.
            """,
        ])
        #expect(logger.errors.count == 1)
    }

    @Test func startsTheScheduleOverAndReportsInFullAgainForARejectionThatFollowsAConnection() async throws {
        fixture.rejectStream(statusCode: 401)
        serveAStreamThatEnds()
        fixture.rejectStream(statusCode: 401)
        let client = try makeClient()
        defer { client.close() }
        await client.initialize()

        #expect(await sleeper.letTheNextPendingWaitElapse())
        #expect(await waitUntil { client.isReady })
        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await sleeper.waitForRequestedWaits(3))
        #expect(sleeper.requestedWaits == [30, 1, 30])
        #expect(await waitUntil { logger.errorLines.count == 2 })
        #expect(logger.errorLines.last == """
        The connection was rejected: Connection failed with status: 401. The client will try again in \
        30 seconds. (HTTP 401)
        """)
    }

    @Test func reportsInFullARejectedContextUpdateWhoseAnswerArrivesAfterTheTimeout() async throws {
        fixture.rejectStream(statusCode: 401)
        StubURLProtocol.enqueue(
            [StubURLProtocol.Response(statusCode: 401).heldUntilReleased],
            for: fixture.streamURL
        )
        let client = try makeClient(timeout: 0.1)
        defer { client.close() }
        await client.initialize()
        await client.updateContext(ConfigDirectorContext(id: "user-1"))
        #expect(logger.errors.count == 1)

        StubURLProtocol.releaseHeldResponses(for: fixture.streamURL)

        #expect(await waitUntil { logger.errorLines.count == 2 })
        #expect(logger.errorLines.last == """
        The connection was rejected: Connection failed with status: 401. The client will try again in \
        1 minute. (HTTP 401)
        """)
    }

    @Test func stopsInitializingWhenARejectionArrivesAfterInitializeTimedOut() async throws {
        fixture.rejectStream(statusCode: 503)
        fixture.rejectStream(statusCode: 401)
        let client = try makeClient(timeout: 0.1)
        defer { client.close() }
        await client.initialize()
        #expect(client.isInitializing)

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await waitUntil { !client.isInitializing })
    }

    @Test func sendsARequestAtOnceWhenTheContextIsUpdatedDuringTheWait() async throws {
        fixture.rejectStream(statusCode: 401)
        fixture.serveStream(servedConfigSet)
        let client = try makeClient()
        defer { client.close() }
        await client.initialize()

        await client.updateContext(ConfigDirectorContext(id: "user-2"))

        #expect(client.isReady)
        #expect(fixture.streamRequests.compactMap { $0.payload?.givenContext.id } == ["user-2"])
    }

    @Test func sendsARequestAtOnceWhenInitializeIsCalledAgainDuringTheWait() async throws {
        fixture.rejectStream(statusCode: 401)
        fixture.serveStream(servedConfigSet)
        let client = try makeClient()
        defer { client.close() }
        await client.initialize()

        await client.initialize()

        #expect(client.isReady)
        #expect(fixture.streamRequests.count == 2)
    }

    @Test func sendsARequestAtOnceWhenTheNetworkIsResumedDuringTheWait() async throws {
        fixture.rejectStream(statusCode: 401)
        fixture.serveStream(servedConfigSet)
        let client = try makeClient()
        defer { client.close() }
        await client.initialize()
        client.pauseNetwork()

        await client.resumeNetwork()

        #expect(client.isReady)
        #expect(fixture.streamRequests.count == 2)
    }

    @Test func reportsARejectedContextUpdateDuringTheWaitInFullAndCountsIt() async throws {
        fixture.rejectStream(statusCode: 401)
        fixture.rejectStream(statusCode: 401)
        let client = try makeClient()
        defer { client.close() }
        await client.initialize()

        await client.updateContext(ConfigDirectorContext(id: "user-2"))

        #expect(logger.errors == ["The connection was rejected", "The connection was rejected"])
        #expect(await sleeper.waitForRequestedWaits(2))
        #expect(sleeper.requestedWaits == [30, 60])
    }

    @Test func sendsNoRetryOnceClosedDuringTheWait() async throws {
        fixture.rejectStream(statusCode: 401)
        let client = try makeClient()
        await client.initialize()
        #expect(await sleeper.waitForRequestedWaits(1))

        client.close()

        #expect(await waitUntil { sleeper.pendingWaitCount == 0 })
        await settle(0.1)
        #expect(fixture.streamRequests.count == 1)
    }
}
