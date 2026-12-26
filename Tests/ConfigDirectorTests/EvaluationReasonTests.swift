import ConfigDirector
import Testing

struct EvaluationReasonTests {
    @Test func theReasonsAreTheOnesEverySDKHasSpelledTheSameWay() {
        let spellings = [
            "found-match",
            "rollout-skipped-no-identifier",
            "prerequisite-not-met",
            "config-state-missing",
            "client-not-ready",
            "type-mismatch",
            "value-missing",
            "invalid-number",
            "invalid-json",
            "invalid-boolean",
            "cached",
        ]

        let reasons = spellings.compactMap(EvaluationReason.init(rawValue:))

        #expect(reasons.map(\.spellingInEverySDK) == spellings)
    }
}

private extension EvaluationReason {
    var spellingInEverySDK: String {
        switch self {
        case .foundMatch: "found-match"
        case .rolloutSkippedNoIdentifier: "rollout-skipped-no-identifier"
        case .prerequisiteNotMet: "prerequisite-not-met"
        case .configStateMissing: "config-state-missing"
        case .clientNotReady: "client-not-ready"
        case .typeMismatch: "type-mismatch"
        case .valueMissing: "value-missing"
        case .invalidNumber: "invalid-number"
        case .invalidJSON: "invalid-json"
        case .invalidBoolean: "invalid-boolean"
        case .cached: "cached"
        }
    }
}
