@testable import ConfigDirector
import Foundation
import Testing

struct ConfigDirectorClientRejectedContextTests {
    private let fixture = ClientFixture()
    private let sleeper = ManualSleeper()

    private func makeClient(mode: ConnectionMode = .streaming) throws -> ConfigDirectorClient {
        try fixture.makeClient(mode: mode, makeTransport: transportWaiting(on: sleeper, pollingEvery: 60))
    }

    private func sentContextIDs(_ requests: [StubURLProtocol.RecordedRequest]) -> [String?] {
        requests.map { $0.payload?.givenContext.id }
    }

    @Test func takesOnTheContextOfARejectedInitialize() async throws {
        fixture.rejectStream(statusCode: 401)
        let client = try makeClient()
        defer { client.close() }

        await client.initialize(context: ConfigDirectorContext(id: "user-1"))

        #expect(client.context == ConfigDirectorContext(id: "user-1"))
    }

    @Test func retriesWithTheContextOfARejectedInitialize() async throws {
        fixture.rejectStream(statusCode: 401)
        fixture.serveStream(servedConfigSet)
        let client = try makeClient()
        defer { client.close() }
        await client.initialize(context: ConfigDirectorContext(id: "user-1"))

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await waitUntil { fixture.streamRequests.count == 2 })
        #expect(sentContextIDs(fixture.streamRequests) == ["user-1", "user-1"])
    }

    @Test func resumesTheNetworkWithTheContextOfARejectedInitialize() async throws {
        fixture.rejectStream(statusCode: 401)
        fixture.serveStream(servedConfigSet)
        let client = try makeClient()
        defer { client.close() }
        await client.initialize(context: ConfigDirectorContext(id: "user-1"))
        client.pauseNetwork()

        await client.resumeNetwork()

        #expect(sentContextIDs(fixture.streamRequests) == ["user-1", "user-1"])
    }

    @Test func takesOnTheContextOfARejectedContextUpdate() async throws {
        fixture.serveStream(servedConfigSet)
        fixture.rejectStream(statusCode: 401)
        let client = try makeClient()
        defer { client.close() }
        await client.initialize(context: ConfigDirectorContext(id: "user-1"))

        await client.updateContext(ConfigDirectorContext(id: "user-2"))

        #expect(client.context == ConfigDirectorContext(id: "user-2"))
    }

    @Test func retriesWithTheContextOfARejectedContextUpdate() async throws {
        fixture.serveStream(servedConfigSet)
        fixture.rejectStream(statusCode: 401)
        fixture.serveStream(servedConfigSet)
        let client = try makeClient()
        defer { client.close() }
        await client.initialize(context: ConfigDirectorContext(id: "user-1"))
        await client.updateContext(ConfigDirectorContext(id: "user-2"))

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await waitUntil { fixture.streamRequests.count == 3 })
        #expect(sentContextIDs(fixture.streamRequests) == ["user-1", "user-2", "user-2"])
    }

    @Test func resumesTheNetworkWithTheContextOfARejectedContextUpdate() async throws {
        fixture.serveStream(servedConfigSet)
        fixture.rejectStream(statusCode: 401)
        fixture.serveStream(servedConfigSet)
        let client = try makeClient()
        defer { client.close() }
        await client.initialize(context: ConfigDirectorContext(id: "user-1"))
        await client.updateContext(ConfigDirectorContext(id: "user-2"))
        client.pauseNetwork()

        await client.resumeNetwork()

        #expect(sentContextIDs(fixture.streamRequests) == ["user-1", "user-2", "user-2"])
    }

    @Test func takesOnTheContextOfARejectedPollingInitialize() async throws {
        StubURLProtocol.enqueue([.json("", statusCode: 404)], for: fixture.pollURL)
        let client = try makeClient(mode: .polling)
        defer { client.close() }

        await client.initialize(context: ConfigDirectorContext(id: "user-1"))

        #expect(client.context == ConfigDirectorContext(id: "user-1"))
    }

    @Test func pollsAgainWithTheContextOfARejectedPollingInitialize() async throws {
        StubURLProtocol.enqueue([.json("", statusCode: 404)], for: fixture.pollURL)
        fixture.servePolling(servedConfigSet)
        let client = try makeClient(mode: .polling)
        defer { client.close() }
        await client.initialize(context: ConfigDirectorContext(id: "user-1"))

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await waitUntil { fixture.pollRequests.count == 2 })
        #expect(sentContextIDs(fixture.pollRequests) == ["user-1", "user-1"])
    }

    @Test func takesOnTheContextOfARejectedPollingContextUpdate() async throws {
        fixture.servePolling(servedConfigSet)
        StubURLProtocol.enqueue([.json("", statusCode: 404)], for: fixture.pollURL)
        let client = try makeClient(mode: .polling)
        defer { client.close() }
        await client.initialize(context: ConfigDirectorContext(id: "user-1"))

        await client.updateContext(ConfigDirectorContext(id: "user-2"))

        #expect(client.context == ConfigDirectorContext(id: "user-2"))
    }

    @Test func pollsAgainWithTheContextOfARejectedPollingContextUpdate() async throws {
        fixture.servePolling(servedConfigSet)
        StubURLProtocol.enqueue([.json("", statusCode: 404)], for: fixture.pollURL)
        fixture.servePolling(servedConfigSet)
        let client = try makeClient(mode: .polling)
        defer { client.close() }
        await client.initialize(context: ConfigDirectorContext(id: "user-1"))
        await client.updateContext(ConfigDirectorContext(id: "user-2"))
        #expect(await sleeper.waitForRequestedWaits(2))

        #expect(await sleeper.letTheNextPendingWaitElapse())

        #expect(await waitUntil { fixture.pollRequests.count == 3 })
        #expect(sentContextIDs(fixture.pollRequests) == ["user-1", "user-2", "user-2"])
    }

    @Test func resumesTheNetworkWithTheContextOfARejectedPollingInitialize() async throws {
        StubURLProtocol.enqueue([.json("", statusCode: 404)], for: fixture.pollURL)
        fixture.servePolling(servedConfigSet)
        let client = try makeClient(mode: .polling)
        defer { client.close() }
        await client.initialize(context: ConfigDirectorContext(id: "user-1"))
        client.pauseNetwork()

        await client.resumeNetwork()

        #expect(sentContextIDs(fixture.pollRequests) == ["user-1", "user-1"])
    }

    @Test func resumesTheNetworkWithTheContextOfARejectedPollingContextUpdate() async throws {
        fixture.servePolling(servedConfigSet)
        StubURLProtocol.enqueue([.json("", statusCode: 404)], for: fixture.pollURL)
        fixture.servePolling(servedConfigSet)
        let client = try makeClient(mode: .polling)
        defer { client.close() }
        await client.initialize(context: ConfigDirectorContext(id: "user-1"))
        await client.updateContext(ConfigDirectorContext(id: "user-2"))
        client.pauseNetwork()

        await client.resumeNetwork()

        #expect(sentContextIDs(fixture.pollRequests) == ["user-1", "user-2", "user-2"])
    }
}
