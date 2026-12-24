import Testing
import Foundation
import AppShared

/// The iPhone app used to read one "last result" for every push, and cleared
/// delivered alerts by camera. Either could cost the user a real alert.
@Suite("Relayed alerts are matched by their own record")
struct RelayedAlertTests {

    /// What a CloudKit query-subscription push carries.
    private func push(recordName: String) -> [AnyHashable: Any] {
        [
            "aps": ["alert": "Motion detected", "mutable-content": 1],
            "ck": [
                "ce": 2,
                "cid": "iCloud.com.reolens.Reolens",
                "nid": UUID().uuidString,
                "qry": [
                    "dbs": 1,
                    "fo": 1,
                    "rid": recordName,
                    "sid": "com.reolens.motionEvent.v4",
                    "zid": "_defaultZone",
                    "zoid": "_defaultOwner__",
                ] as [String: Any],
            ] as [String: Any],
        ]
    }

    @Test("Another record's success doesn't stop this one from posting")
    func otherRecordsDoNotCount() {
        #expect(!RelayedAlert.wasEnriched("driveway", in: ["front-door"]))
        #expect(RelayedAlert.wasEnriched("driveway", in: ["driveway", "front-door"]))
    }

    @Test("The app posts when there is no list", arguments: [nil, []] as [[String]?])
    func missingListMeansPost(enriched: [String]?) {
        #expect(!RelayedAlert.wasEnriched("driveway", in: enriched))
    }

    @Test("Only this record's own banner is replaced; earlier alerts stay")
    func onlyOwnBannerIsReplaced() {
        var earlier = push(recordName: "earlier")
        earlier["cameraID"] = UUID().uuidString
        let delivered: [(identifier: String, userInfo: [AnyHashable: Any])] = [
            (identifier: "earlier alert", userInfo: earlier),
            (identifier: "plain banner", userInfo: push(recordName: "driveway")),
            (identifier: "posted by the app", userInfo: ["cameraID": UUID().uuidString]),
        ]
        #expect(RelayedAlert.identifiersToReplace(for: "driveway", in: delivered) == ["plain banner"])
        #expect(RelayedAlert.identifiersToReplace(for: "front-door", in: delivered).isEmpty)
    }

    @Test("Only a JPEG counts as the relayed picture", arguments: [
        (Data([0xFF, 0xD8, 0xFF, 0xE0]), true),
        (Data(#"[{"cmd":"Snap","code":1}]"#.utf8), false),
        (Data(), false),
    ])
    func relayedPicture(content: Data, isPicture: Bool) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try content.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(RelayedAlert.picture(at: file) == (isPicture ? content : nil))
    }

    @Test("A relayed alert without a picture, or with its file gone, has none")
    func relayedPictureIsMissing() {
        #expect(RelayedAlert.picture(at: nil) == nil)
        #expect(RelayedAlert.picture(at: URL(filePath: "/nonexistent/\(UUID().uuidString)")) == nil)
    }

    /// The extension can't import AppShared, so it repeats these strings.
    @Test("The notification extension uses the same list key and grouping")
    func extensionAgrees() throws {
        let source = try String(
            contentsOf: URL(filePath: #filePath)
                .appending(path: "../../../AppiOS/NotificationService/NotificationService.swift")
                .standardizedFileURL,
            encoding: .utf8
        )
        #expect(source.contains("\"\(RelayedAlert.enrichedRecordNamesKey)\""))

        let camera = UUID()
        let thread = EventNotifier.threadIdentifier(cameraID: camera, channel: 7)
            .replacing(camera.uuidString, with: #"\(cameraIDString)"#)
            .replacing("7", with: #"\(channel)"#)
        #expect(source.contains("\"\(thread)\""))
    }
}
