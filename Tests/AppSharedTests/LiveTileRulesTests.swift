import Testing
import Foundation
import ReolinkStreaming
@testable import AppShared

@Suite("Live tile rules")
struct LiveTileRulesTests {
    @Test("the turn that puts the video upright comes on top of the user's choice", arguments: [
        (0, 0, 0), (90, 0, 90), (270, 90, 0), (90, 270, 0), (-90, 0, 270),
    ])
    func rotation(user: Int, turn: Int, expected: Int) {
        #expect(LiveTileRules.rotation(user: user, turn: turn) == expected)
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
        #expect(LiveTileRules.sleepingHint(battery: true) == "\(Pointer.tap) to wake & connect.")
        #expect(LiveTileRules.sleepingHint(battery: false) == "\(Pointer.tap) to connect.")
    }

    @Test("a tile says why it has no new picture")
    func caption() {
        #expect(LiveTileRules.caption(isOnline: true, isAsleep: false) == nil)
        #expect(LiveTileRules.caption(isOnline: false, isAsleep: false) == "Offline")
        #expect(LiveTileRules.caption(isOnline: true, isAsleep: true) == "Asleep")
        #expect(LiveTileRules.caption(isOnline: false, isAsleep: true) == "Asleep")
    }

    @Test("a wide picture fills its cell, a high one is shown whole, also when it was turned")
    func fillsCell() {
        let wide = CGSize(width: 2560, height: 1440), high = CGSize(width: 1440, height: 2560)
        #expect(LiveTileRules.fillsCell(wide))
        #expect(!LiveTileRules.fillsCell(high))
        #expect(!LiveTileRules.fillsCell(wide, isSideways: true))
        #expect(LiveTileRules.fillsCell(high, isSideways: true))
        #expect(LiveTileRules.fillsCell(nil))
        #expect(LiveTileRules.fillsCell(.zero))
    }

    @Test("a new picture is from now, never from the future")
    func age() {
        let now = Date(timeIntervalSince1970: 1_700_000_000), english = Locale(identifier: "en_US")
        #expect(LiveTileRules.age(of: now.addingTimeInterval(-20), now: now, locale: english) == "now")
        #expect(LiveTileRules.age(of: now.addingTimeInterval(90), now: now, locale: english) == "now")
        #expect(LiveTileRules.age(of: now.addingTimeInterval(-3 * 3600), now: now, locale: english).contains("3"))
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
