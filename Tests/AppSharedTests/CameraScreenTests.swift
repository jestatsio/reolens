import Testing
import Foundation
import ReolinkAPI
@testable import AppShared

@Suite("What the camera screen shows")
struct CameraScreenTests {
    @Test("routes to the camera, the grid or the chosen channel")
    func routes() {
        #expect(CameraScreen.resolve(status: .connecting, stage: .loggingIn(attempt: 1), slots: [], cameras: [], focused: nil) == .connecting)
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, slots: [0], cameras: [0], focused: nil) == .channel(0))
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, slots: [0, 1], cameras: [0, 1], focused: nil) == .grid)
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, slots: [0, 1], cameras: [0, 1], focused: 1) == .channel(1))
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, slots: [0, 1], cameras: [0, 1], focused: 9) == .grid)
    }

    @Test("a camera that is gone from its hub opens the hub's grid, never the only camera left", arguments: [0, 1])
    func goneFromHub(asked: Int) {
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, slots: [3], cameras: [3], focused: asked) == .grid)
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, slots: [3, 4], cameras: [3, 4], focused: asked) == .grid)
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, slots: [3], cameras: [3], focused: 3) == .channel(3))
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, slots: [3], cameras: [3], focused: nil) == .channel(3))
        #expect(CameraScreen.resolve(status: .connecting, stage: .loggingIn(attempt: 1), slots: [], cameras: [], focused: asked) == .connecting)
    }

    @Test("a hub's empty slots: an alert of a removed camera opens the grid, and one camera is still a hub")
    func emptySlots() {
        func screen(_ cameras: [Int], _ focused: Int?) -> CameraScreen {
            .resolve(status: .connected, stage: .connected, slots: [0, 1, 2, 3], cameras: cameras, focused: focused)
        }
        #expect(screen([0, 2], 1) == .grid)
        #expect(screen([2], 1) == .grid)
        #expect(screen([2], 2) == .channel(2))
        #expect(screen([2], nil) == .grid)
        #expect(screen([], nil) == .grid)
        #expect(screen([], 1) == .grid)
    }

    @Test("a camera without a hub, a name or a model still opens", arguments: [nil, 0])
    func namelessCamera(asked: Int?) {
        #expect(CameraScreen.resolve(status: .connected, stage: .connected, slots: [0], cameras: [], focused: asked) == .channel(0))
    }

    @Test("a failed connection always shows its reason, even with channels already loaded")
    func failure() {
        #expect(CameraScreen.resolve(status: .error("short"), stage: .failed(reason: "Wrong password"), slots: [0], cameras: [0], focused: 0) == .failed("Wrong password"))
        #expect(CameraScreen.resolve(status: .error("short"), stage: .idle, slots: [], cameras: [], focused: nil) == .failed("short"))
    }
}

@Suite("Grid layout at any window size")
struct GridLayoutTests {
    @Test("one column on iPhone, two on an iPad and three on a Mac, beside the sidebar", arguments: [
        (200.0, 1), (390.0, 1), (934.0, 2), (1060.0, 3),
    ])
    func adaptive(width: Double, columns: Int) {
        let layout = GridLayout.adaptive(width: width)
        #expect(layout.columns == columns)
        let used = 2 * layout.side + layout.tileWidth * CGFloat(columns) + layout.gap * CGFloat(columns - 1)
        #expect(abs(used - width) < 0.01)
        #expect(GridLayout.adaptive(width: 0).tileWidth == 0)
    }

    @Test("the line under the title counts the cameras, and those that don't work")
    func summary() {
        func camera(_ number: Int, online: Int = 1, sleep: Int = 0) -> ChannelStatus {
            ChannelStatus(channel: number, name: "Camera", online: online, typeInfo: nil, sleep: sleep)
        }
        #expect(CameraGridView.summary([]) == "")
        #expect(CameraGridView.summary([camera(0)]) == "1 camera")
        #expect(CameraGridView.summary([camera(0), camera(1, sleep: 1)]) == "2 cameras, 1 asleep")
        // A sleeping camera can count as offline.
        #expect(CameraGridView.summary([camera(0, online: 0), camera(1, online: 0, sleep: 1)]) == "2 cameras, 1 asleep, 1 offline")
    }

    @Test("a fixed grid fits both ways and never goes negative")
    func fixed() {
        #expect(GridLayout.fixedTileWidth(in: CGSize(width: 800, height: 600), columns: 2, rows: 2) == 388)
        #expect(GridLayout.fixedTileWidth(in: CGSize(width: 1600, height: 312), columns: 2, rows: 2) == 256)
        #expect(GridLayout.fixedTileWidth(in: CGSize(width: 20, height: 20), columns: 5, rows: 5) == 0)
    }
}

@MainActor
@Suite("Video size on the single-camera screen")
struct VideoSizeTests {
    private func size(_ width: CGFloat, _ height: CGFloat, controls: CGFloat, dualLens: Bool = false) -> CGSize {
        ChannelDetailView.videoSize(
            in: CGSize(width: width, height: height), controlsHeight: controls, isDualLens: dualLens)
    }

    @Test("fills the width when the controls fit under it")
    func portrait() {
        #expect(size(344, 700, controls: 400) == CGSize(width: 320, height: 180))
        #expect(size(344, 700, controls: 400, dualLens: true) == CGSize(width: 320, height: 90))
    }

    @Test("shrinks to keep the controls on screen, but not below a watchable size")
    func short() {
        #expect(size(1624, 536, controls: 200).height == 300)
        // A phone on its side: the picture gets all of it.
        #expect(size(824, 324, controls: 400).height == 300)
    }

    @Test("the controls are over the picture where it has room for them")
    func over() {
        func over(_ width: CGFloat, _ height: CGFloat, dualLens: Bool = false) -> Bool {
            ChannelDetailView.putsControlsOverVideo(in: CGSize(width: width, height: height), isDualLens: dualLens)
        }
        #expect(over(1000, 700) && over(1000, 700, dualLens: true))
        // An iPhone on its side, and upright.
        #expect(over(828, 230) && over(667, 181))
        #expect(!over(402, 700))
        // Too flat for the round pad.
        #expect(!over(500, 700, dualLens: true))
        #expect(!over(828, 150))
    }

    @Test("without controls the picture gets all the room, and never a negative size")
    func edges() {
        #expect(size(1624, 536, controls: 0).height == 512)
        #expect(size(0, 0, controls: 100) == .zero)
    }
}

@Suite("Zooming into the video")
struct VideoZoomTests {
    private let wide = VideoZoom.Space(size: CGSize(width: 320, height: 180), ratio: 16.0 / 9.0)

    @Test("stays between 1x and 4x")
    func limits() {
        var zoom = VideoZoom()
        zoom.scale(to: 9, in: wide)
        #expect(zoom.scale == 4)
        zoom.scale(to: 0.3, in: wide)
        #expect(zoom.scale == 1)
    }

    @Test("ends centered at 1x, whichever of the pinch and the drag ends first")
    func centered() {
        var pinchFirst = VideoZoom()
        pinchFirst.scale(to: 3, in: wide)
        pinchFirst.move(by: CGSize(width: 40, height: 10), in: wide)
        #expect(pinchFirst.pan == CGSize(width: 40, height: 10))
        pinchFirst.scale(to: 0.8, in: wide)
        pinchFirst.move(by: CGSize(width: 90, height: -20), in: wide)
        #expect(pinchFirst == VideoZoom())

        var dragFirst = VideoZoom()
        dragFirst.scale(to: 3, in: wide)
        dragFirst.move(by: CGSize(width: 90, height: -20), in: wide)
        dragFirst.scale(to: 0.8, in: wide)
        #expect(dragFirst == VideoZoom())
    }

    @Test("stops at the picture's edges, also while fingers are on it")
    func edges() {
        var zoom = VideoZoom()
        zoom.scale(to: 2, in: wide)
        let far = CGSize(width: 900, height: -900)
        #expect(zoom.during(pinch: 1, drag: far, in: wide).pan == CGSize(width: 160, height: -90))
        zoom.move(by: far, in: wide)
        #expect(zoom.pan == CGSize(width: 160, height: -90))
        // Zooming out from a corner brings no edge into view.
        #expect(zoom.during(pinch: 0.75, drag: .zero, in: wide).pan == CGSize(width: 80, height: -45))
    }

    @Test("a picture that doesn't fill the screen moves only where it is larger than it")
    func bars() {
        // An upright iPhone: the picture is 400 by 225.
        let upright = VideoZoom.Space(size: CGSize(width: 400, height: 800), ratio: 16.0 / 9.0)
        var zoom = VideoZoom()
        zoom.scale(to: 2, in: upright)
        zoom.move(by: CGSize(width: 900, height: 900), in: upright)
        #expect(zoom.pan == CGSize(width: 200, height: 0))
        zoom.scale(to: 4, in: upright)
        zoom.move(by: CGSize(width: 0, height: 900), in: upright)
        #expect(zoom.pan.height == 50)
    }

    @Test("a double-tap keeps its spot in place, up to the edges")
    func spot() {
        var zoom = VideoZoom()
        zoom.scale(to: 2, at: CGPoint(x: 200, y: 90), in: wide)
        #expect(zoom.pan == CGSize(width: -40, height: 0))
        zoom.scale(to: 1, at: CGPoint(x: 10, y: 10), in: wide)
        #expect(zoom == VideoZoom())
        zoom.scale(to: 2, at: .zero, in: wide)
        #expect(zoom.pan == CGSize(width: 160, height: 90))
    }
}

@Suite("Dropping a grid tile")
struct ChannelDragPayloadTests {
    @Test("moves a camera only within its own hub")
    func ownHubOnly() {
        let hub = UUID()
        let tile = ChannelDragPayload(deviceID: hub, channel: 2)
        #expect(tile.moves(onto: 0, of: hub))
        #expect(!tile.moves(onto: 2, of: hub))
        #expect(!tile.moves(onto: 0, of: UUID()))
    }
}
