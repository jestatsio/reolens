import CloudKit
import Foundation
import ReolinkAPI
import Testing
@testable import AppTVOS

@Suite("Apple TV reads iCloud records")
struct TVCloudRecordTests {
    private func result(_ id: UUID, _ error: CKError.Code? = nil) -> (CKRecord.ID, Result<CKRecord, any Error>) {
        let record = CameraCredential(cameraID: id, password: "pw").toRecord()
        return (record.recordID, error.map { .failure(CKError($0)) } ?? .success(record))
    }

    @Test("A record that fails is named, and the others are read")
    func someFail() throws {
        let good = UUID(), bad = UUID()
        let fetched = try TVCloud.decode([result(good), result(bad, .serviceUnavailable)])
        #expect(fetched.credentials.map(\.cameraID) == [good])
        #expect(fetched.failed == [CameraCredential.recordName(for: bad)])
    }

    @Test("When every record fails, so does the load")
    func allFail() {
        #expect(throws: CKError.self) { try TVCloud.decode([result(UUID(), .serviceUnavailable)]) }
    }

    @Test("No records isn't a failure")
    func none() throws {
        #expect(try TVCloud.decode([]).credentials.isEmpty)
    }
}

@Suite("Apple TV asks a camera again")
struct TVCloudRetryTests {
    @Test("A camera that answers the third time still shows its channels")
    func thirdTime() async throws {
        var asked = 0
        let answer = try await TVCloud.retrying(pause: .zero) {
            asked += 1
            if asked < 3 { throw URLError(.timedOut) }
            return "channels"
        }
        #expect(answer == "channels")
    }

    @Test("A camera that never answers is asked three times")
    func givesUp() async {
        var asked = 0
        await #expect(throws: URLError.self) {
            try await TVCloud.retrying(pause: .zero) {
                asked += 1
                throw URLError(.timedOut)
            }
        }
        #expect(asked == 3)
    }

    @Test("A refused password isn't sent again, because cameras lock the account")
    func refused() async {
        var asked = 0
        await #expect(throws: ReolinkClientError.self) {
            try await TVCloud.retrying(pause: .zero) {
                asked += 1
                throw ReolinkClientError.loginFailed(nil)
            }
        }
        #expect(asked == 1)
    }

    @Test("Leaving the app stops the asking", arguments: [0, 1])
    func canceled(afterRequests: Int) async {
        let asked = await Task {
            var asked = 0
            if afterRequests == 0 { withUnsafeCurrentTask { $0?.cancel() } }
            try? await TVCloud.retrying(pause: .zero) {
                asked += 1
                if asked == afterRequests { withUnsafeCurrentTask { $0?.cancel() } }
                throw URLError(.cancelled)
            }
            return asked
        }.value
        #expect(asked == afterRequests)
    }

    @Test("Only a camera that can't have seen the password counts as not reached", arguments: [
        (URLError(.timedOut), false), (URLError(.cannotConnectToHost), false), (URLError(.cancelled), false),
        (CancellationError(), false),
        (URLError(.networkConnectionLost), true), (ReolinkClientError.loginFailed(nil), true),
        (ReolinkClientError.http(status: 500, body: nil), true)
    ] as [(any Error, Bool)])
    func reached(error: any Error, expected: Bool) {
        #expect(TVCloud.wasReached(error) == expected)
    }
}
