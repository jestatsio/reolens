import Foundation
import Testing
@testable import AppShared

@Suite("Numbers in a hub's answer")
struct AnyJSONTests {
    @Test("A number that doesn't fit is no number", arguments: [("1e300", nil), ("-1e300", nil), ("2.9", 2), ("-2.9", -2), ("7", 7)] as [(String, Int?)])
    func int(text: String, expected: Int?) throws {
        let json = try JSONDecoder().decode([AnyJSON].self, from: Data("[\(text)]".utf8))
        #expect(json.first?.int == expected)
    }
}
