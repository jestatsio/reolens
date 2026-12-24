import CloudKit
import Foundation
import Testing
@testable import AppShared

@Suite("Which Mac writes the descriptions")
struct DescribingMacTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func hub(_ name: String, ago: TimeInterval = 60, relay: Bool = true, canDescribe: Bool = true) -> HubStatus {
        HubStatus(
            hubDeviceID: name, hubDeviceName: name, lastSeen: now, appVersion: nil, relayPublisherEnabled: relay,
            canDescribe: canDescribe, serverModifiedAt: now.addingTimeInterval(-ago)
        )
    }

    @Test("only one that was heard from lately, sends alerts and can write")
    func describingMac() {
        func name(_ hubs: [HubStatus]) -> String? { HubHealth.describingMac(statuses: hubs, now: now, threshold: 900) }
        #expect(name([hub("Mac mini")]) == "Mac mini")
        #expect(name([]) == nil)
        #expect(name([hub("Asleep", ago: 901)]) == nil)
        #expect(name([hub("Not sending", relay: false)]) == nil)
        #expect(name([hub("Too old", canDescribe: false)]) == nil)
        #expect(name([hub("Too old", ago: 5, canDescribe: false), hub("Mac mini"), hub("Studio", ago: 300)]) == "Mac mini")
    }

    /// A device left open for days asks iCloud only once.
    @Test("a Mac not heard from for 15 minutes no longer counts, even if this device hasn't asked iCloud again")
    @MainActor
    func growsOld() {
        let health = HubHealth()
        #expect(health.describingMac(at: now) == nil)
        health.statuses = [hub("Mac mini", ago: 60)]
        #expect(health.describingMac(at: now) == "Mac mini")
        #expect(health.describingMac(at: now.addingTimeInterval(14 * 60)) == "Mac mini")
        #expect(health.describingMac(at: now.addingTimeInterval(14 * 60 + 1)) == nil)
    }

    @Test("a Mac on an older version can't write")
    func olderVersion() {
        let record = hub("Mac mini").toRecord()
        #expect(HubStatus.decode(record: record)?.canDescribe == true)
        record["canDescribe"] = nil
        #expect(HubStatus.decode(record: record)?.canDescribe == false)
    }

    @Test("a Mac that can't write says so, which replaces an earlier yes")
    func saysNo() {
        #expect(hub("Mac mini", canDescribe: false).toRecord()["canDescribe"] as? Int == 0)
    }

    /// Sends to a fake iCloud that refuses with these errors, one per try, and then accepts.
    /// Its clock moves one second per try.
    func beat(
        refusals: [CKError.Code],
        onRefusal: () -> Void = {}
    ) async -> (tries: [CKRecord], saved: Date?, refusal: CKError.Code?, error: CKError.Code?) {
        var tries: [CKRecord] = [], refusal: CKError.Code?
        do {
            let saved = try await CloudKitHubStatusPublisher.saveHeartbeat(hub("Mac mini")) {
                tries.append($0)
                guard tries.count > refusals.count else {
                    onRefusal()
                    throw CKError(refusals[tries.count - 1])
                }
                return now.addingTimeInterval(TimeInterval(tries.count))
            } refused: {
                // Before the second try, which may fail too.
                #expect(tries.count == 1)
                refusal = ($0 as? CKError)?.code
            }
            return (tries, saved, refusal, nil)
        } catch {
            return (tries, nil, refusal, (error as? CKError)?.code)
        }
    }

    @Test("a heartbeat iCloud accepts is sent once, and brings back iCloud's date")
    func accepted() async {
        let result = await beat(refusals: [])
        #expect(result.tries.map { $0["canDescribe"] as? Int } == [1])
        #expect(result.saved == now.addingTimeInterval(1))
        #expect(result.refusal == nil)
    }

    @Test("refused because iCloud doesn't know the new field, the same heartbeat goes without it, so the Mac doesn't look offline")
    func refusedField() async throws {
        let result = await beat(refusals: [.invalidArguments])
        #expect(result.refusal == .invalidArguments)
        #expect(result.error == nil)
        #expect(result.saved == now.addingTimeInterval(2))
        try #require(result.tries.count == 2)
        let (first, second) = (result.tries[0], result.tries[1])
        // Not even as a cleared field, which iCloud could refuse again.
        #expect(!second.changedKeys().contains("canDescribe"))
        #expect(Set(first.changedKeys()) == Set(second.changedKeys()).union(["canDescribe"]))
        #expect(second.recordID == first.recordID)
        let status = try #require(HubStatus.decode(record: second))
        #expect(status.relayPublisherEnabled)
        #expect(!status.canDescribe)
    }

    @Test("refused twice, it reports both errors, and a canceled one isn't tried again")
    func notAThirdTime() async {
        let twice = await beat(refusals: [.invalidArguments, .networkFailure])
        #expect(twice.tries.count == 2)
        #expect(twice.refusal == .invalidArguments)
        #expect(twice.error == .networkFailure)
        await Task {
            let canceled = await beat(refusals: [.operationCancelled]) { withUnsafeCurrentTask { $0?.cancel() } }
            #expect(canceled.tries.count == 1)
            #expect(canceled.error == .operationCancelled)
        }.value
    }
}
