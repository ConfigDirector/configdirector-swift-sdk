@testable import ConfigDirector
import Foundation

final class ManualSleeper: Sleeper {
    private typealias Continuation = CheckedContinuation<Void, any Error>

    private struct PendingWait {
        var id: UUID
        var continuation: Continuation
    }

    private struct State {
        var requestedWaits: [TimeInterval] = []
        var pendingWaits: [PendingWait] = []
    }

    private let state = Locked(State())

    var requestedWaits: [TimeInterval] {
        state.withLock { $0.requestedWaits }
    }

    var pendingWaitCount: Int {
        state.withLock { $0.pendingWaits.count }
    }

    func sleep(seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: Continuation) in
                let isCanceled = state.withLock { state -> Bool in
                    guard !Task.isCancelled else { return true }
                    state.requestedWaits.append(seconds)
                    state.pendingWaits.append(PendingWait(id: id, continuation: continuation))
                    return false
                }
                if isCanceled {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let canceledWait = state.withLock { state -> Continuation? in
                guard let index = state.pendingWaits.firstIndex(where: { $0.id == id }) else { return nil }
                return state.pendingWaits.remove(at: index).continuation
            }
            canceledWait?.resume(throwing: CancellationError())
        }
    }

    func waitForRequestedWaits(_ count: Int, timeout: TimeInterval = 2) async -> Bool {
        await waitUntil(timeout: timeout) { [self] in requestedWaits.count >= count }
    }

    @discardableResult
    func letTheNextPendingWaitElapse(timeout: TimeInterval = 2) async -> Bool {
        guard await waitUntil(timeout: timeout, { [self] in pendingWaitCount > 0 }) else { return false }
        let elapsedWait = state.withLock { state -> Continuation? in
            state.pendingWaits.isEmpty ? nil : state.pendingWaits.removeFirst().continuation
        }
        elapsedWait?.resume()
        return elapsedWait != nil
    }
}
