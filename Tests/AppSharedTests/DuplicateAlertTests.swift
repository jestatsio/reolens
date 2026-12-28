import Foundation
import ReolinkAPI
import Testing
import UserNotifications
@testable import AppShared

@Suite("One event gives a Mac one alert")
@MainActor
struct DuplicateAlertTests {
    let porch = EventNotifier.threadIdentifier(cameraID: UUID(), channel: 2)

    func alert(
        _ id: String, _ title: String = "Person detected", thread: String? = nil, at time: TimeInterval? = 1000
    ) -> DuplicateAlert.Alert {
        DuplicateAlert.Alert(identifier: id, content: content(title, thread: thread ?? porch, at: time))
    }

    func content(_ title: String, thread: String, at time: TimeInterval?) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.threadIdentifier = thread
        if let time { content.userInfo = [EventNotifier.userInfoEventTimeKey: time] }
        return content
    }

    @Test("the same camera, kind and time is the same event")
    func same() {
        #expect(alert("push").repeats(alert("own")))
        #expect(alert("push", at: 1029).repeats(alert("own")))
        #expect(alert("own").repeats(alert("push", at: 1029)))
        #expect(DuplicateAlert.window == AlertCooldown.interval)
    }

    @Test("another camera, kind or time is another event, and an alert without a camera is never dropped")
    func different() {
        #expect(!alert("push", "Vehicle detected").repeats(alert("own")))
        #expect(!alert("push", thread: "other").repeats(alert("own")))
        #expect(!alert("push", at: 1030).repeats(alert("own")))
        #expect(!alert("push", at: nil).repeats(alert("own", at: nil)))
        #expect(!alert("push", thread: "").repeats(alert("own", thread: "")))
        #expect(!alert("own").repeats(alert("own")))
    }

    @Test("a summary of many events repeats one of them, but one of them doesn't repeat the summary")
    func burst() {
        #expect(alert("push", DuplicateAlert.burstTitle).repeats(alert("own")))
        #expect(!alert("own").repeats(alert("push", DuplicateAlert.burstTitle)))
    }

    #if os(macOS)
    @Test("this Mac's alert stays out if the other Mac's is there")
    func pushFirst() async {
        var posts = 0
        let error = await EventNotifier.postOnce(
            request, delivered: { [alert("push")] }, post: { _ in posts += 1; return nil },
            wait: { Issue.record("Nothing to clean up") }, remove: { _ in }
        )
        #expect(error == nil)
        #expect(posts == 0)
    }

    @Test("the other Mac's alert is removed if it comes later, and nothing else is")
    func ownFirst() async {
        var shown = [alert("earlier", at: 900)], removed: [String] = []
        let error = await EventNotifier.postOnce(
            request, delivered: { shown }, post: { _ in shown.append(alert("own")); return nil },
            wait: { shown += [alert("push", at: 1001), alert("next", "Vehicle detected")] }, remove: { removed += $0 }
        )
        #expect(error == nil)
        await waitUntil { !removed.isEmpty }
        #expect(removed == ["push"])
    }

    var request: UNNotificationRequest {
        UNNotificationRequest(
            identifier: "own", content: content("Person detected", thread: porch, at: 1000), trigger: nil
        )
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
        #expect(source.contains("return \"\(DuplicateAlert.burstTitle)\""))
        #expect(source.contains("enrichedUserInfo[\"\(EventNotifier.userInfoEventTimeKey)\"]"))
        #expect(source.contains("\"\(MotionEvent.RecordKey.timestamp)\""))
    }
}
