import CloudKit
import Foundation
import ReolinkAPI
import Synchronization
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

    @Test("A login that fails is sent once per look, and none after leaving the app", .timeLimit(.minutes(1)), arguments: [
        ("503 Service Unavailable", "", false), ("401 Unauthorized", "", false),
        ("200 OK", #"[{"cmd":"Login","code":1,"error":{"rspCode":-7,"detail":"login failed"}}]"#, false),
        ("200 OK", #"[{"cmd":"Login","code":1,"error":{"rspCode":-5,"detail":"max session"}}]"#, false),
        ("200 OK", "starting", false), ("200 OK", "", true)
    ])
    @MainActor
    func oneLogin(status: String, body: String, canceled: Bool) async throws {
        let logins = Mutex(0)
        let (listener, port) = try await localCamera { request in
            // The body can arrive on its own, and needs no answer.
            guard request.hasPrefix("POST") else { return "" }
            logins.withLock { $0 += 1 }
            return "HTTP/1.1 \(status)\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)"
        }
        defer { listener.cancel() }
        let credential = CameraCredential(cameraID: UUID(), password: "pw", camera: .init(
            displayName: "Home Hub", host: "127.0.0.1", port: Int(port), username: "admin", useHTTPS: false))
        let look = Task { try await TVCloud.channels(credential) }
        if canceled { look.cancel() }
        await #expect(throws: (any Error).self) { try await look.value }
        #expect(logins.withLock { $0 } == (canceled ? 0 : 1))
    }
}
