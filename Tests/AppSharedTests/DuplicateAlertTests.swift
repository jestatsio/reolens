import Foundation
import ReolinkAPI
import Testing
import UserNotifications
@testable import AppShared

@Suite("One event gives a Mac one alert", .timeLimit(.minutes(1)))
@MainActor
struct DuplicateAlertTests {
    let porch = EventNotifier.threadIdentifier(cameraID: UUID(), channel: 2)
    let defaults = ThrowawayDefaults("alerts").defaults

    func alert(
        _ title: String = "Person detected", thread: String? = nil, at time: TimeInterval? = 1000
    ) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.threadIdentifier = thread ?? porch
        if let time { content.userInfo = [EventNotifier.userInfoEventTimeKey: time] }
        return content
    }

    @Test("whoever is second stays quiet", arguments: [true, false])
    func second(appIsFirst: Bool) {
        #expect(DuplicateAlert.claim(alert(), byApp: appIsFirst, in: defaults))
        #expect(!DuplicateAlert.claim(alert(at: 1029), byApp: !appIsFirst, in: defaults))
        #expect(DuplicateAlert.window == AlertCooldown.interval)
    }

    @Test("another camera, kind or time is another event")
    func others() {
        #expect(DuplicateAlert.claim(alert(), byApp: true, in: defaults))
        #expect(DuplicateAlert.claim(alert("Vehicle detected"), byApp: false, in: defaults))
        #expect(DuplicateAlert.claim(alert(thread: "other"), byApp: false, in: defaults))
        #expect(DuplicateAlert.claim(alert(at: 1030), byApp: false, in: defaults))
    }

    @Test("a push that stayed quiet doesn't hold back the next alert")
    func quietDoesNotCount() {
        #expect(DuplicateAlert.claim(alert(at: 1000), byApp: true, in: defaults))
        #expect(!DuplicateAlert.claim(alert(at: 1010), byApp: false, in: defaults))
        #expect(DuplicateAlert.claim(alert(at: 1020), byApp: true, in: defaults))
    }

    @Test("two alerts from the same side are two events", arguments: [true, false])
    func sameSide(byApp: Bool) {
        #expect(DuplicateAlert.claim(alert(), byApp: byApp, in: defaults))
        #expect(DuplicateAlert.claim(alert(at: 1029.9), byApp: byApp, in: defaults))
    }

    @Test("a push without its camera is quiet only right after the app's own alert")
    func unnamed() {
        let unnamed = alert("Camera alert", thread: "", at: nil)
        let soon = Date(timeIntervalSince1970: 1010), later = Date(timeIntervalSince1970: 1060)
        #expect(DuplicateAlert.claim(unnamed, byApp: false, now: soon, in: defaults))
        #expect(DuplicateAlert.claim(alert(), byApp: false, in: defaults))
        #expect(DuplicateAlert.claim(unnamed, byApp: false, now: soon, in: defaults))
        #expect(DuplicateAlert.claim(alert("Vehicle detected"), byApp: true, in: defaults))
        #expect(!DuplicateAlert.claim(unnamed, byApp: false, now: soon, in: defaults))
        #expect(DuplicateAlert.claim(unnamed, byApp: false, now: later, in: defaults))
    }

    #if os(macOS)
    func request() -> UNNotificationRequest {
        UNNotificationRequest(identifier: "own", content: alert(), trigger: nil)
    }

    @Test("the app posts and then cleans up, unless the push was first")
    func post() async {
        var posts = 0, cleanUps = 0
        for pushIsFirst in [false, true] {
            defaults.removeObject(forKey: DuplicateAlert.key)
            if pushIsFirst { #expect(DuplicateAlert.claim(alert(), byApp: false, in: defaults)) }
            #expect(await EventNotifier.postOnce(
                request(), defaults: defaults, post: { _ in posts += 1; return nil }, cleanUp: { cleanUps += 1 }
            ) == nil)
        }
        await waitUntil { cleanUps > 0 }
        #expect(posts == 1)
        #expect(cleanUps == 1)
    }

    @Test("an alert that macOS refuses leaves room for the push")
    func refused() async {
        #expect(await EventNotifier.postOnce(
            request(), defaults: defaults, post: { _ in CocoaError(.fileNoSuchFile) }, cleanUp: {}
        ) != nil)
        #expect(DuplicateAlert.claim(alert(), byApp: false, in: defaults))
    }
    #endif

    /// The extension is outside the package, so this reads its source.
    @Test("the extension gives an alert the title and time the app does")
    func extensionAgrees() throws {
        let source = try String(
            contentsOf: URL(filePath: #filePath)
                .appending(path: "../../../AppiOS/NotificationService/NotificationService.swift").standardizedFileURL,
            encoding: .utf8
        )
        for kind in DetectionType.allCases where kind != .other {
            #expect(source.contains("return \"\(kind.label) detected\""))
        }
        #expect(source.contains("enrichedUserInfo[\"\(EventNotifier.userInfoEventTimeKey)\"]"))
        #expect(source.contains("\"\(MotionEvent.RecordKey.timestamp)\""))
    }
}
