@testable import ConfigDirector
import Testing

struct ValueIDTests {
    /// The ids the other ConfigDirector SDKs derive for the same values.
    @Test(arguments: [
        ("hello", "2jbLiz7aDmQcrA8EuwSGIV"),
        ("world", "510G6Y2s0lTVeSansn7khQ"),
        ("42", "4MWzvhfJy9K7HJY1IKHSl4"),
        ("", "1iyAr03mEvQQNyxDk93bYY"),
        ("no", "0zj3oDvfmbUyN1CHCVyEBc"),
        (#"{"primaryColor":"blue","cornerRadius":8}"#, "6pxxXxuvdVkvNfxZvDq0FO"),
        (String(repeating: "a", count: 600), "1IBxtswzgi8jnOLAD200nt"),
    ])
    func derivesTheSameIdEveryOtherSDKDerives(value: String, expected: String) {
        #expect(ValueID.make(for: value) == expected)
    }

    @Test func isAlwaysTwentyTwoBase62Digits() {
        let alphabet = Set("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")

        for value in (0 ..< 200).map({ "value-\($0)" }) {
            let id = ValueID.make(for: value)
            #expect(id.count == 22, "'\(value)' produced '\(id)'")
            #expect(id.allSatisfy(alphabet.contains), "'\(value)' produced '\(id)'")
        }
    }

    @Test func derivesDifferentIdsForDifferentValues() {
        #expect(ValueID.make(for: "one") != ValueID.make(for: "two"))
        #expect(ValueID.make(for: "one") == ValueID.make(for: "one"))
    }
}
