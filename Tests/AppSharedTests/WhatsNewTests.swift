import Foundation
import Testing
@testable import AppShared

@Suite("What's New") struct WhatsNewTests {
    @Test("fits one screen, and says each thing once") func items() {
        #expect((1...7).contains(WhatsNew.items.count))
        #expect(Set(WhatsNew.items.map(\.title)).count == WhatsNew.items.count)
        #expect(WhatsNew.items.allSatisfy { !$0.symbol.isEmpty && $0.text.hasSuffix(".") && $0.text.count <= 90 })
    }
}
