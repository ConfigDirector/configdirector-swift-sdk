@testable import ConfigDirector
import Foundation

struct ShortenedSleeper: Sleeper {
    let longestWait: TimeInterval

    func sleep(seconds: TimeInterval) async throws {
        try await Task.sleep(seconds: min(seconds, longestWait))
    }
}
