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
