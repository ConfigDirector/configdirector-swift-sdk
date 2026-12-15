import Foundation

final class StreamingTransport: Transport {
    private final class Connection: Sendable {
        let established = ConnectionGate()
        let applicationAskedForTheNextRequest = Locked(true)
    }

    private struct State {
        var eventSource: EventSourceClient?
        var connection: Connection?
        var isClosed = false
        var rejectionsInARow = 0
        var reportConnectionRejection: ConnectionRejectionHandler?
    }

    private let options: TransportOptions
    private let url: URL
    private let onConfigSet: ConfigSetHandler
    private let state = Locked(State())

    init(options: TransportOptions, onConfigSet: @escaping ConfigSetHandler) {
        self.options = options
        self.onConfigSet = onConfigSet
        url = options.endpoint("client/sse/v1")
    }

    func connect(
        context: ConfigDirectorContext,
        timeout: TimeInterval,
        reason _: ConnectReason
    ) async throws {
        let connection = Connection()
        var configuration = EventSourceClient.Configuration(url: url)
        configuration.method = "POST"
        configuration.headers = ["Content-Type": "application/json"]
        configuration.body = try options.payload(for: context)
        configuration.sleeper = options.sleeper
        configuration.onOpen = { [weak self] in self?.connectionOpened(connection) }
        configuration.shouldReconnect = { [weak self] _ in self != nil }
        configuration.reconnectDelay = { [weak self] reconnection in
            self?.waitBeforeTheNextAttempt(after: reconnection, on: connection)
                ?? reconnection.serverReconnectionTime
        }

        let eventSource = EventSourceClient(configuration: configuration, session: options.session)
        let (isClosed, previous) = state.withLock { state -> (Bool, EventSourceClient?) in
            guard !state.isClosed else { return (true, nil) }
            let previous = state.eventSource
            state.eventSource = eventSource
            state.connection = connection
            return (false, previous)
        }
        previous?.close()
        guard !isClosed else { return }

        let events = eventSource.start()
        Task { [weak self] in
            for await event in events {
                self?.handle(event)
            }
        }

        try await connection.established.wait(timeout: timeout)
    }

    func reportConnectionRejections(to report: @escaping ConnectionRejectionHandler) {
        state.withLock { $0.reportConnectionRejection = report }
    }

    func disconnect() {
        state.withLock { $0.eventSource }?.close()
    }

    func close() {
        state.withLock { $0.isClosed = true }
        release()
    }

    private func release() {
        state.exchange(\.eventSource, with: nil)?.close()
    }

    private func connectionOpened(_ connection: Connection) {
        options.logger.debug("[StreamingTransport] Connected")
        state.withLock { state in
            guard state.connection === connection else { return }
            state.rejectionsInARow = 0
        }
        connection.applicationAskedForTheNextRequest.withLock { $0 = false }
        connection.established.settle()
    }

    private func handle(_ event: EventSourceClient.Event) {
        switch event {
        case let .message(message):
            dispatch(message.data)
        case let .error(error):
            options.logger.debug("[StreamingTransport] Error", error: error)
        case .open, .comment:
            break
        }
    }

    private func waitBeforeTheNextAttempt(
        after reconnection: EventSourceReconnectionState,
        on connection: Connection
    ) -> TimeInterval {
        let applicationAskedForTheRequest = connection.applicationAskedForTheNextRequest
            .exchange(\.self, with: false)
        let randomFraction = options.randomFraction()
        let retryOfTheCurrentConnection = state.withLock { state -> RetryOfTheCurrentConnection? in
            guard state.connection === connection else { return nil }
            let retry = RetryOfAFailedRequest.afterAFailedRequest(
                requestRejected: reconnection.statusCode?.isRejectionStatus == true,
                rejectionsInARowBefore: state.rejectionsInARow,
                failedAttemptsInARow: reconnection.attempt,
                applicationAskedForTheRequest: applicationAskedForTheRequest,
                randomFraction: randomFraction
            )
            state.rejectionsInARow = retry.rejectionsInARow
            return RetryOfTheCurrentConnection(
                retry: retry,
                reportRejection: state.reportConnectionRejection
            )
        }
        guard let retryOfTheCurrentConnection else { return reconnection.serverReconnectionTime }

        let retry = retryOfTheCurrentConnection.retry
        let status = reconnection.statusCode.map(String.init) ?? "unknown"
        switch retry.kind {
        case .rejectionReportedInFull:
            retryOfTheCurrentConnection.reportRejection?(.connectionFailed(
                message: """
                Connection failed with status: \(status). The client will try again in \
                \(waitInWords(retry.wait)).
                """,
                statusCode: reconnection.statusCode
            ))
            connection.established.settle(.failure(RetriedConnectionRejectionError()))
        case .rejectionLoggedAsAWarning:
            options.logger.warn("""
            [StreamingTransport] Connection failed with status: \(status) again. The client will try \
            again in \(waitInWords(retry.wait)).
            """)
        case .anotherFailure:
            let message = """
            [StreamingTransport] Scheduling reconnect attempt #\(reconnection.attempt) in \(retry.wait)s.
            """
            if reconnection.attempt <= 5 {
                options.logger.info(message)
            } else {
                options.logger.warn(message)
            }
        }
        return retry.wait
    }

    private func dispatch(_ data: String) {
        do {
            let configSet = try JSONDecoder().decode(ConfigSet.self, from: Data(data.utf8))
            onConfigSet(configSet)
        } catch {
            options.logger.error(
                "[StreamingTransport] Error parsing and dispatching the config state update",
                error: error
            )
        }
    }
}

private struct RetryOfTheCurrentConnection {
    var retry: RetryOfAFailedRequest
    var reportRejection: ConnectionRejectionHandler?
}
