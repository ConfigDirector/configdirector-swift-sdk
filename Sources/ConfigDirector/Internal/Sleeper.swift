import Foundation

protocol Sleeper: Sendable {
    func sleep(seconds: TimeInterval) async throws
}

struct RealTimeSleeper: Sleeper {
    func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(seconds: seconds)
    }
}
