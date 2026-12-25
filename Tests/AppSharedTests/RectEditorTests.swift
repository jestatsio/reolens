import Testing
@testable import AppShared

@Suite("Changing a privacy zone without drawing")
struct RectEditorTests {
    private let zone = PrivacyZone(x: 0.35, y: 0.35, width: 0.3, height: 0.3)

    private func expect(_ zone: PrivacyZone, _ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        for (value, want) in [(zone.x, x), (zone.y, y), (zone.width, width), (zone.height, height)] {
            #expect(abs(value - want) < 0.0001)
        }
    }

    @Test("Grows and shrinks around its middle")
    func scales() {
        expect(RectEditor.scale(zone, by: 2), 0.2, 0.2, 0.6, 0.6)
        expect(RectEditor.scale(zone, by: 0.5), 0.425, 0.425, 0.15, 0.15)
        #expect(RectEditor.scale(zone, by: 2).id == zone.id)
    }

    @Test("Stays inside the picture, and never gets too small to find")
    func limits() {
        let corner = PrivacyZone(x: 0.8, y: 0, width: 0.2, height: 0.2)
        expect(RectEditor.scale(corner, by: 2), 0.6, 0, 0.4, 0.4)
        expect(RectEditor.scale(zone, by: 10), 0, 0, 1, 1)
        expect(RectEditor.scale(zone, by: 0.01), 0.475, 0.475, 0.05, 0.05)
        let thin = PrivacyZone(x: 0.2, y: 0.5, width: 0.4, height: 0.03)
        expect(RectEditor.scale(thin, by: 0.5), 0.3, 0.5, 0.2, 0.03)
    }

    @Test("Says where it is")
    func place() {
        #expect(RectEditor.place(of: zone) == "35 to 65 percent from the left, 35 to 65 percent from the top")
    }
}
