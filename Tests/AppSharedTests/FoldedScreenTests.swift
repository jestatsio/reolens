import CoreGraphics
import Testing
@testable import AppShared

/// Sizes measured on the iPhone Duo simulator, iOS 27.3.
@Suite("Folded iPhone") struct FoldedScreenTests {
    @Test("standing on a table: video above the bend, controls below") func table() throws {
        let fold = try #require(FoldedScreen(bend: CGRect(x: 0, y: 373.5, width: 669, height: 40), in: CGSize(width: 669, height: 835)))
        #expect(!fold.isBook && fold.gap == 40)
        #expect(fold.video == CGRect(x: 0, y: 0, width: 669, height: 373.5))
        #expect(fold.controls == CGRect(x: 0, y: 413.5, width: 669, height: 421.5))
    }

    /// The bend starts above the content.
    @Test("held like a book: video first, controls beside it") func book() throws {
        let fold = try #require(FoldedScreen(bend: CGRect(x: 455.5, y: -82, width: 40, height: 669), in: CGSize(width: 867, height: 553)))
        #expect(fold.isBook && fold.gap == 40)
        #expect(fold.video == CGRect(x: 0, y: 0, width: 455.5, height: 553))
        #expect(fold.controls == CGRect(x: 495.5, y: 0, width: 371.5, height: 553))
    }

    @Test("a bend outside the view, or at its edge, changes nothing", arguments: [
        CGRect(x: 0, y: 900, width: 669, height: 40), CGRect(x: 0, y: 0, width: 669, height: 40), .zero,
    ])
    func outside(bend: CGRect) {
        #expect(FoldedScreen(bend: bend, in: CGSize(width: 669, height: 835)) == nil)
    }
}
