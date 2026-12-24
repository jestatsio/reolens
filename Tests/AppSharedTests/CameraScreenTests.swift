import Testing
import Foundation
@testable import AppShared

@Suite("What the camera screen shows")
struct CameraScreenTests {
    @Test("routes to the camera, the grid or the chosen channel")
    func routes() {
        #expect(CameraScreen.resolve(status: .connecting, stage: .loggingIn(attempt: 1), channels: [], focused: nil) == .connecting)
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, channels: [0], focused: nil) == .channel(0))
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, channels: [0, 1], focused: nil) == .grid)
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, channels: [0, 1], focused: 1) == .channel(1))
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, channels: [0, 1], focused: 9) == .grid)
    }

    @Test("a failed connection always shows its reason, even with channels already loaded")
    func failure() {
        #expect(CameraScreen.resolve(status: .error("short"), stage: .failed(reason: "Wrong password"), channels: [0], focused: 0) == .failed("Wrong password"))
        #expect(CameraScreen.resolve(status: .error("short"), stage: .idle, channels: [], focused: nil) == .failed("short"))
    }
}

@Suite("Grid layout at any window size")
struct GridLayoutTests {
    @Test("fits as many 280-point tiles as the width allows, and always one", arguments: [
        (200.0, 1, 176.0), (390.0, 1, 366.0), (640.0, 2, 302.0), (1024.0, 3, 325.33),
    ])
    func adaptive(width: Double, columns: Int, tileWidth: Double) {
        let layout = GridLayout.adaptive(width: width)
        #expect(layout.columns == columns)
        #expect(abs(layout.tileWidth - tileWidth) < 0.01)
    }

    @Test("a fixed grid fits both ways and never goes negative")
    func fixed() {
        #expect(GridLayout.fixedTileWidth(in: CGSize(width: 800, height: 600), columns: 2, rows: 2) == 388)
        #expect(GridLayout.fixedTileWidth(in: CGSize(width: 1600, height: 312), columns: 2, rows: 2) == 256)
        #expect(GridLayout.fixedTileWidth(in: CGSize(width: 20, height: 20), columns: 5, rows: 5) == 0)
    }
}
