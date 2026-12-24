import CloudKit
import Foundation
import Testing
import ReolinkAPI
@testable import AppShared

@Suite("The description on an alert record")
struct MotionEventDescriptionTests {
    let event = MotionEvent(
        cameraID: UUID(), channel: 0, detection: "people", timestamp: Date(timeIntervalSince1970: 1_800_000_000),
        cameraName: "Porch", aiDescription: "Person standing by a door"
    )

    @Test("it is written encrypted, never as a plain field, and never on a summary of many events")
    func encrypted() throws {
        let record = CloudKitMotionEventPublisher.makeDedupedRecord(for: event)
        #expect(record.encryptedValues["aiDescription"] as? String == "Person standing by a door")
        #expect(record["aiDescription"] as? String == nil)
        #expect(record.recordID.recordName != event.id.uuidString)
        #expect(try MotionEvent.decode(record: record).get().aiDescription == "Person standing by a door")
        #expect(CloudKitMotionEventPublisher.makeBurstRecord(for: event, suppressed: 3).encryptedValues.allKeys().isEmpty)
    }

    @Test("a record without one still decodes, as from an older version")
    func missing() throws {
        let record = MotionEvent(cameraID: UUID(), channel: 0, detection: "people", timestamp: .now).toRecord()
        #expect(try MotionEvent.decode(record: record).get().aiDescription == nil)
        #expect(record.encryptedValues.allKeys().isEmpty)
    }

    @Test("the alert extension, which can't use AppShared, reads the same names, encrypted and only while on")
    func extensionNames() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../AppiOS/NotificationService/NotificationService.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        #expect(source.contains("\"\(MotionEvent.RecordKey.aiDescription)\""))
        #expect(source.contains("\"\(DescriptionSwitch.key)\""))
        #expect(source.contains("bool(forKey: Self.descriptionsEnabledKey) == true"))
        #expect(source.contains("record.encryptedValues[Self.recordKeyAIDescription]"))
    }

    @Test("late text goes onto the record iCloud returned, and without text there is no second save")
    func late() async {
        let saved = MotionEvent(cameraID: UUID(), channel: 0, detection: "people", timestamp: .now).toRecord()
        var sent: [String?] = []
        for description in [nil, Task { nil }, Task { "Person walking on path" }] as [Task<String?, Never>?] {
            await CloudKitMotionEventPublisher.addLate(description, to: saved) {
                #expect($0 === saved)
                sent.append($0.encryptedValues["aiDescription"] as? String)
            }
        }
        #expect(sent == ["Person walking on path"])
    }

    @Test("late text that iCloud refuses is not sent again")
    func lateRefused() async {
        let saved = event.toRecord()
        var attempts = 0
        await CloudKitMotionEventPublisher.addLate(Task { "Person walking on path" }, to: saved) { _ in
            attempts += 1
            throw CKError(.serverRecordChanged)
        }
        #expect(attempts == 1)
    }

    @Test("the text a device keeps names the camera, or the channel when the alert has no name")
    func kept() {
        #expect(EventDescription(event) == EventDescription(
            cameraID: event.cameraID, channel: 0, cameraName: "Porch", detection: .person,
            time: event.timestamp, text: "Person standing by a door"
        ))
        func kept(_ detection: String, _ text: String?) -> EventDescription? {
            EventDescription(MotionEvent(cameraID: UUID(), channel: 0, detection: detection, timestamp: .now, aiDescription: text))
        }
        #expect(kept("dog_cat", "Dog lying on a couch")?.cameraName == "Channel 1")
        #expect(kept("people", nil) == nil)
        #expect(kept("people.burst", "Person walking on path") == nil)
    }
}

@Suite("A description never costs an alert")
struct RefusedDescriptionTests {
    func event(_ description: String?, picture: URL? = nil) -> MotionEvent {
        MotionEvent(
            cameraID: UUID(), channel: 0, detection: "people", timestamp: Date(timeIntervalSince1970: 1_800_000_000),
            snapshotFileURL: picture, cameraName: "Porch", aiDescription: description
        )
    }

    /// Sends to a fake iCloud that refuses with these errors, one per try, and then accepts.
    func send(
        _ event: MotionEvent,
        as record: CKRecord? = nil,
        refusals: [CKError.Code],
        onRefusal: () -> Void = {}
    ) async -> (tries: [CKRecord], refusal: CKError.Code?, error: CKError.Code?) {
        var tries: [CKRecord] = [], refusal: CKError.Code?
        do {
            let record = record ?? CloudKitMotionEventPublisher.makeDedupedRecord(for: event)
            let result = try await CloudKitMotionEventPublisher.saveAlert(record, for: event) {
                tries.append($0)
                guard tries.count > refusals.count else {
                    onRefusal()
                    throw CKError(refusals[tries.count - 1])
                }
                return $0
            } refused: {
                // Before the second try, which may fail too.
                #expect(tries.count == 1)
                refusal = ($0 as? CKError)?.code
            }
            #expect(result.saved === tries.last)
            #expect((result.refusal as? CKError)?.code == refusal)
            return (tries, refusal, nil)
        } catch {
            return (tries, refusal, (error as? CKError)?.code)
        }
    }

    @Test("refused with one, the same alert goes out without it and keeps its picture", arguments: [
        CKError.Code.invalidArguments, .serverRejectedRequest, .zoneNotFound, .networkFailure,
    ])
    func acceptedWithout(code: CKError.Code) async throws {
        let picture = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
        try Data("picture".utf8).write(to: picture)
        defer { try? FileManager.default.removeItem(at: picture) }

        let result = await send(event("Person standing by a door", picture: picture), refusals: [code])
        #expect(result.refusal == code)
        #expect(result.error == nil)
        try #require(result.tries.count == 2)
        let (first, second) = (result.tries[0], result.tries[1])
        #expect(first.encryptedValues["aiDescription"] as? String == "Person standing by a door")
        #expect(second.encryptedValues.allKeys().isEmpty)
        #expect(!second.changedKeys().contains("aiDescription"))
        #expect(second.recordID == first.recordID)
        #expect((second["snapshot"] as? CKAsset)?.fileURL == picture)
        #expect(second["cameraName"] as? String == "Porch")
    }

    @Test("refused twice, it reports both errors")
    func refusedTwice() async {
        let result = await send(event("Person standing by a door"), refusals: [.invalidArguments, .networkFailure])
        #expect(result.tries.count == 2)
        #expect(result.refusal == .invalidArguments)
        #expect(result.error == .networkFailure)
    }

    @Test("an alert another Mac saved first isn't tried again")
    func duplicate() async {
        let result = await send(event("Person standing by a door"), refusals: [.serverRecordChanged])
        #expect(result.tries.count == 1)
        #expect(result.error == .serverRecordChanged)
    }

    @Test("a canceled task doesn't try again")
    func canceled() async {
        await Task {
            let result = await send(event("Person standing by a door"), refusals: [.operationCancelled]) {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            #expect(result.tries.count == 1)
            #expect(result.error == .operationCancelled)
        }.value
    }

    @Test("a record without one is tried once")
    func withoutDescription() async {
        let plain = await send(event(nil), refusals: [.networkFailure])
        #expect(plain.tries.count == 1)
        #expect(plain.error == .networkFailure)

        let described = event("Person standing by a door")
        let burst = CloudKitMotionEventPublisher.makeBurstRecord(for: described, suppressed: 3)
        #expect(await send(described, as: burst, refusals: [.networkFailure]).tries.count == 1)
    }
}

@Suite("From the first save to the late text")
struct SendingAlertTests {
    let event = MotionEvent(
        cameraID: UUID(), channel: 0, detection: "people", timestamp: Date(timeIntervalSince1970: 1_800_000_000),
        cameraName: "Porch", aiDescription: "Person standing by a door"
    )

    /// What happened, in order: "alert" and "late" are saves, "refused" is iCloud turning the
    /// description down, "sent" is the report that the alert is out.
    func send(
        _ decision: MotionEventRateLimiter.Decision = .allow, late: String? = "Person walking on path",
        isOn: Bool = true, refusals: Int = 0
    ) async -> [String] {
        var steps: [String] = []
        let record = decision == .allow
            ? CloudKitMotionEventPublisher.makeDedupedRecord(for: event)
            : CloudKitMotionEventPublisher.makeBurstRecord(for: event, suppressed: 3)
        do {
            try await CloudKitMotionEventPublisher.send(
                record, for: event, decision: decision, lateDescription: Task { late }, isOn: { isOn }
            ) {
                let isLate = $0.encryptedValues["aiDescription"] as? String == "Person walking on path"
                steps.append(isLate ? "late" : "alert")
                if steps.filter({ $0 == "alert" }).count <= refusals { throw CKError(.invalidArguments) }
                return $0
            } refused: { _ in
                steps.append("refused")
            } sent: {
                steps.append("sent")
            }
        } catch {
            steps.append("failed")
        }
        return steps
    }

    @Test("the alert counts as sent before anyone waits for late text, which then goes onto the same record")
    func late() async {
        #expect(await send() == ["alert", "sent", "late"])
        #expect(await send(late: nil) == ["alert", "sent"])
    }

    @Test("no late text after iCloud refused one, on a summary of many events, or once turned off")
    func noLateText() async {
        #expect(await send(refusals: 1) == ["alert", "refused", "alert", "sent"])
        #expect(await send(.burstSummary(suppressedSinceLast: 3)) == ["alert", "sent"])
        #expect(await send(isOn: false) == ["alert", "sent"])
    }

    @Test("an alert that didn't go out isn't reported as sent and gets no late text")
    func failed() async {
        #expect(await send(refusals: 2) == ["alert", "refused", "alert", "failed"])
    }
}
