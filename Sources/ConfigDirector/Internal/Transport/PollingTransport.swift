import Foundation

final class PollingTransport: Transport {
    private struct State {
        var scheduledPoll: Task<Void, Never>?
        var connectionGeneration = 0
        var lastUpdateTimestamp: String?
        var rejectionsInARow = 0
        var isClosed = false
        var reportConnectionRejection: ConnectionRejectionHandler?

        func isCurrentConnection(_ generation: Int) -> Bool {
            connectionGeneration == generation
        }
    }

    private struct Connection {
        var generation: Int
        var context: ConfigDirectorContext
        var timeout: TimeInterval
    }

    private enum PollOutcome {
        case accepted
        case failed(any Error, retriedAs: RetryOfAFailedRequest)
        case acceptedForAReplacedConnection
        case failedForAReplacedConnection(any Error)
    }

    private struct PollRejectedWithStatusError: Error {
        var status: Int
        var serverAnswer: String
    }

    private static let maxBodyLengthInErrors = 200

    private let options: TransportOptions
    private let url: URL
    private let pollingInterval: TimeInterval
    private let onConfigSet: ConfigSetHandler
    private let state = Locked(State())

    init(options: TransportOptions, onConfigSet: @escaping ConfigSetHandler) {
        self.options = options
        pollingInterval = options.pollingInterval
        self.onConfigSet = onConfigSet
        url = options.endpoint("client/polling/v1")
    }

    func connect(
        context: ConfigDirectorContext,
        timeout: TimeInterval,
        reason _: ConnectReason
    ) async throws {
        guard !state.withLock({ $0.isClosed }) else { return }

        let connection = Connection(generation: endCurrentConnection(), context: context, timeout: timeout)
        do {
            try await pollThenSchedule(connection, applicationAskedForThePoll: true)
        } catch let rejection as RetriedConnectionRejectionError {
            throw rejection
        } catch {
            options.logger.warn(
                "[PollingTransport] Error fetching config state, polling continues on the interval",
                error: error
            )
        }
    }

    func reportConnectionRejections(to report: @escaping ConnectionRejectionHandler) {
        state.withLock { $0.reportConnectionRejection = report }
    }

    func disconnect() {
        endCurrentConnection()
    }

    func close() {
        state.withLock { $0.isClosed = true }
        disconnect()
    }

    @discardableResult
    private func endCurrentConnection() -> Int {
        let (pollToCancel, generation) = state.withLock { state -> (Task<Void, Never>?, Int) in
            state.connectionGeneration += 1
            state.lastUpdateTimestamp = nil
            let pollToCancel = state.scheduledPoll
            state.scheduledPoll = nil
            return (pollToCancel, state.connectionGeneration)
        }
        pollToCancel?.cancel()
        return generation
    }

    private func pollThenSchedule(_ connection: Connection, applicationAskedForThePoll: Bool) async throws {
        let settledPoll: Result<Void, any Error>
        do {
            try await fetch(connection)
            settledPoll = .success(())
        } catch {
            settledPoll = .failure(error)
        }

        let pollOutcome = outcomeOfPoll(
            settledPoll,
            for: connection,
            applicationAskedForThePoll: applicationAskedForThePoll
        )
        switch pollOutcome {
        case .accepted:
            schedulePoll(after: pollingInterval, for: connection)
        case let .failed(failure, retry):
            schedulePoll(after: retry.wait, for: connection)
            try reportFailedPoll(failure, retriedAs: retry)
        case .acceptedForAReplacedConnection:
            return
        case let .failedForAReplacedConnection(failure):
            throw Self.connectionError(of: failure)
        }
    }

    private func outcomeOfPoll(
        _ settledPoll: Result<Void, any Error>,
        for connection: Connection,
        applicationAskedForThePoll: Bool
    ) -> PollOutcome {
        let randomFraction = options.randomFraction()
        let pollingInterval = pollingInterval
        return state.withLock { state -> PollOutcome in
            switch (settledPoll, state.isCurrentConnection(connection.generation)) {
            case (.success, false):
                return .acceptedForAReplacedConnection
            case let (.failure(failure), false):
                return .failedForAReplacedConnection(failure)
            case (.success, true):
                state.rejectionsInARow = 0
                return .accepted
            case let (.failure(failure), true):
                let retry = RetryOfAFailedRequest.afterAFailedPoll(
                    pollRejected: failure is PollRejectedWithStatusError,
                    rejectionsInARowBefore: state.rejectionsInARow,
                    applicationAskedForThePoll: applicationAskedForThePoll,
                    randomFraction: randomFraction,
                    pollingInterval: pollingInterval
                )
                state.rejectionsInARow = retry.rejectionsInARow
                return .failed(failure, retriedAs: retry)
            }
        }
    }

    private func reportFailedPoll(_ failure: any Error, retriedAs retry: RetryOfAFailedRequest) throws {
        switch retry.kind {
        case .rejectionReportedInFull:
            let reportRejection = state.withLock { $0.reportConnectionRejection }
            reportRejection?(.connectionFailed(
                message: "\(Self.rejectionInWords(failure)). \(Self.nextAttemptInWords(retry.wait))",
                statusCode: (failure as? PollRejectedWithStatusError)?.status
            ))
            throw RetriedConnectionRejectionError()
        case .rejectionLoggedAsAWarning:
            options.logger.warn("""
            [PollingTransport] \(Self.rejectionInWords(failure)) again. \(Self.nextAttemptInWords(retry.wait))
            """)
        case .anotherFailure:
            throw failure
        }
    }

    private func schedulePoll(after wait: TimeInterval, for connection: Connection) {
        let sleeper = options.sleeper
        let nextPoll = Task { [weak self] in
            guard await (try? sleeper.sleep(seconds: wait)) != nil, let self else { return }

            do {
                try await pollThenSchedule(connection, applicationAskedForThePoll: false)
            } catch is RetriedConnectionRejectionError {
                return
            } catch {
                options.logger.warn("[PollingTransport] Error during polling", error: error)
            }
        }
        let pollToCancel = state.withLock { state -> Task<Void, Never>? in
            guard state.isCurrentConnection(connection.generation) else { return nextPoll }
            let previous = state.scheduledPoll
            state.scheduledPoll = nextPoll
            return previous
        }
        pollToCancel?.cancel()
    }

    private func fetch(_ connection: Connection) async throws {
        let lastUpdateTimestamp = state.withLock { $0.lastUpdateTimestamp }

        var request = URLRequest(url: url, timeoutInterval: connection.timeout)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try options.payload(
            for: connection.context,
            lastUpdateTimestamp: lastUpdateTimestamp
        )

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await options.session.data(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw ConfigDirectorError.connectionFailed(
                message: "Connection timed out after \(connection.timeout)s.",
                statusCode: nil
            )
        } catch {
            throw ConfigDirectorError.connectionFailed(
                message: "Connection failed with error: \(error).",
                statusCode: nil
            )
        }

        guard let response = response as? HTTPURLResponse else {
            throw ConfigDirectorError.connectionFailed(
                message: "The server responded with an unexpected payload.",
                statusCode: nil
            )
        }

        try Self.throwOnErrorStatus(response, body: data)

        guard response.statusCode == 200 else { return }

        try dispatch(data, generation: connection.generation)
    }

    private static func throwOnErrorStatus(_ response: HTTPURLResponse, body: Data) throws {
        let status = response.statusCode
        guard !(200 ..< 300).contains(status) else { return }

        guard status.isRejectionStatus else {
            throw ConfigDirectorError.connectionFailed(
                message: "Connection failed with status: \(status)",
                statusCode: status
            )
        }

        throw PollRejectedWithStatusError(status: status, serverAnswer: summary(of: body))
    }

    private static func summary(of body: Data) -> String {
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > maxBodyLengthInErrors else { return text }
        return text.prefix(maxBodyLengthInErrors) + "…"
    }

    private static func rejectionInWords(_ failure: any Error) -> String {
        guard let rejection = failure as? PollRejectedWithStatusError else {
            return "Connection failed with error: \(failure)"
        }
        let statusInWords = "Connection failed with status: \(rejection.status)"
        return rejection.serverAnswer.isEmpty ? statusInWords : "\(statusInWords) (\(rejection.serverAnswer))"
    }

    private static func connectionError(of failure: any Error) -> any Error {
        guard let rejection = failure as? PollRejectedWithStatusError else { return failure }
        return ConfigDirectorError.connectionFailed(
            message: rejectionInWords(rejection),
            statusCode: rejection.status
        )
    }

    private static func nextAttemptInWords(_ wait: TimeInterval) -> String {
        "The client will try again in \(waitInWords(wait))."
    }

    private func dispatch(_ data: Data, generation: Int) throws {
        let configSet: ConfigSet
        do {
            configSet = try JSONDecoder().decode(ConfigSet.self, from: data)
        } catch {
            throw ConfigDirectorError.connectionFailed(
                message: "Failed to parse the response from the server: \(error)",
                statusCode: nil
            )
        }

        let isCurrentConnection = state.withLock { state -> Bool in
            guard state.isCurrentConnection(generation) else { return false }
            state.lastUpdateTimestamp = configSet.timestamp
            return true
        }
        guard isCurrentConnection else { return }

        onConfigSet(configSet)
    }
}
