import Testing
import Foundation
import ReolinkAPI
import ReolinkStreaming
@testable import AppShared

@Suite("Live tile rules")
struct LiveTileRulesTests {
    @Test("a portrait frame turns upright on top of the user's choice, main and sub in opposite directions", arguments: [
        (0, CGSize(width: 1920, height: 1080), StreamKind.main, 0),
        (0, CGSize(width: 1080, height: 1920), .sub, 90),
        (0, CGSize(width: 1080, height: 1920), .main, 270),
        (270, CGSize(width: 1080, height: 1920), .sub, 0),
        (90, CGSize(width: 1080, height: 1920), .main, 0),
        (-90, CGSize(width: 1920, height: 1080), .sub, 270),
    ])
    func rotation(user: Int, frame: CGSize, stream: StreamKind, expected: Int) {
        #expect(LiveTileRules.rotation(user: user, frame: frame, stream: stream) == expected)
    }

    @Test("no frame yet means only the user's choice counts")
    func rotationWithoutFrame() {
        #expect(LiveTileRules.rotation(user: 90, frame: nil, stream: .main) == 90)
    }

    @Test("only a frame at least twice as long as it is high is dual-lens")
    func dualLens() {
        #expect(LiveTileRules.isDualLens(CGSize(width: 5120, height: 1440)))
        #expect(LiveTileRules.isDualLens(CGSize(width: 1440, height: 5120)))
        #expect(!LiveTileRules.isDualLens(CGSize(width: 3840, height: 2160)))
        #expect(!LiveTileRules.isDualLens(.zero))
    }

    @Test("a grid never wakes a battery camera; opening the camera does")
    func autoStart() {
        #expect(LiveTileRules.startsOnItsOwn(showsStill: false, paused: false, needsWake: false, opensOnTap: true))
        #expect(!LiveTileRules.startsOnItsOwn(showsStill: false, paused: false, needsWake: true, opensOnTap: true))
        #expect(LiveTileRules.startsOnItsOwn(showsStill: false, paused: false, needsWake: true, opensOnTap: false))
        #expect(!LiveTileRules.startsOnItsOwn(showsStill: true, paused: false, needsWake: false, opensOnTap: true))
        #expect(!LiveTileRules.startsOnItsOwn(showsStill: false, paused: true, needsWake: false, opensOnTap: false))
    }

    @Test("a refused sign-in says so", arguments: [
        ("RTSP 401", ConnectionStage.connected, "Check password"),
        ("Stream ended", .failed(reason: "Wrong password"), "Check password"),
        ("Stream ended", .connected, "Live unavailable"),
        (RTSPError.authenticationFailed.description, .connected, "Check password"),
        // A full hub does this too.
        (RTSPError.closedAtLogin.description, .connected, "Live unavailable"),
        (RTSPError.unansweredLogin.description, .connected, "Live unavailable"),
        (RTSPError.unsupportedLogin.description, .connected, "Live unavailable"),
    ])
    func failureTitle(message: String, stage: ConnectionStage, expected: String) {
        #expect(LiveTileRules.failureTitle(message, stage: stage) == expected)
    }

    @Test("the sleeping hint says what a tap does")
    func hints() {
        #expect(LiveTileRules.sleepingHint(battery: true, opensOnTap: true) == "\(Pointer.tap) to open & wake.")
        #expect(LiveTileRules.sleepingHint(battery: false, opensOnTap: true) == "\(Pointer.tap) to open.")
        #expect(LiveTileRules.sleepingHint(battery: true, opensOnTap: false) == "\(Pointer.tap) to wake & connect.")
        #expect(LiveTileRules.sleepingHint(battery: false, opensOnTap: false) == "\(Pointer.tap) to connect.")
    }

    @Test("a tile at either end has no neighbor to move past")
    func neighbors() {
        #expect(LiveTileRules.neighbors(of: 7, in: [7, 2, 5]) == (nil, 2))
        #expect(LiveTileRules.neighbors(of: 2, in: [7, 2, 5]) == (7, 5))
        #expect(LiveTileRules.neighbors(of: 5, in: [7, 2, 5]) == (2, nil))
        #expect(LiveTileRules.neighbors(of: 9, in: [7, 2, 5]) == (nil, nil))
    }

    @Test("VoiceOver hears everything the tile shows with a picture or a color")
    func state() {
        #expect(LiveTileRules.state(isOnline: true, isAsleep: false, failure: nil, motion: false, detection: false) == "")
        #expect(LiveTileRules.state(isOnline: false, isAsleep: false, failure: "Check password", motion: false, detection: false) == "Offline, Check password")
        #expect(LiveTileRules.state(isOnline: true, isAsleep: true, failure: nil, motion: true, detection: true) == "Asleep, Motion, Detection")
    }
}
