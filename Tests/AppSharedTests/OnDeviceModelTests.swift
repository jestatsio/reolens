#if canImport(FoundationModels)
import Testing
import Foundation
import FoundationModels
import ReolinkAPI
@testable import AppShared

/// Scores search against Apple's real on-device model. It needs Apple
/// Intelligence hardware, so it runs only on request:
/// `REOLENS_MODEL_TESTS=1 swift test --filter OnDeviceModelTests`.
@Suite(
    "On-device model",
    .enabled(if: ProcessInfo.processInfo.environment["REOLENS_MODEL_TESTS"] == "1")
)
struct OnDeviceModelTests {

    @Test("Search phrases come out right and never hide what was asked for")
    func searchPhrases() async throws {
        try #require(SystemLanguageModel.default.isAvailable)

        let cameras = ["Driveway", "Front Door", "Backyard"].map {
            RecordingNLSearcher.CameraHint(cameraID: UUID(), name: $0)
        }
        let rows: [(phrase: String, types: Set<DetectionType>, camera: String?, dates: String)] = [
            ("people in the driveway today", [.person], "Driveway", "today"),
            ("any deliveries yesterday", [.packageDelivery], nil, "yesterday"),
            ("dogs in the backyard this week", [.pet], "Backyard", "this week"),
            ("who rang the doorbell last weekend", [.visitor], nil, "last weekend"),
            ("cars last 3 days", [.vehicle], nil, "last 3 days"),
            ("front door", [], "Front Door", ""),
            ("trucks last week", [.vehicle], nil, "last week"),
            ("kids in the back yard today", [.person], "Backyard", "today")
        ]
        let now = try #require(Calendar.current.date(
            from: DateComponents(year: 2026, month: 12, day: 16, hour: 14)
        ))

        var exact = 0
        var inexact: [String] = []
        var narrowed: [String] = []
        for row in rows {
            let cameraIDs = Set(cameras.filter { $0.name == row.camera }.map(\.cameraID))
            let dates = RecordingNLSearcher.parseDateRange(row.dates, now: now)
            for _ in 1...3 {
                let query = await RecordingNLSearcher().planWithModel(
                    prompt: row.phrase, availableCameras: cameras, now: now
                )
                let names = cameras.filter { query.cameraIDs.contains($0.cameraID) }.map(\.name)
                let got = "\(row.phrase): types \(query.tagFilter.map(\.rawValue).sorted()), "
                    + "cameras \(names), dates \(String(describing: query.dateRange))"

                if query.tagFilter == row.types, query.cameraIDs == cameraIDs, query.dateRange == dates {
                    exact += 1
                } else {
                    inexact.append(got)
                }
                // An empty filter shows everything, so only a non-empty
                // one can leave something out.
                let typesHide = !query.tagFilter.isEmpty
                    && (row.types.isEmpty || !query.tagFilter.isSuperset(of: row.types))
                let camerasHide = !query.cameraIDs.isEmpty
                    && (cameraIDs.isEmpty || !query.cameraIDs.isSuperset(of: cameraIDs))
                if typesHide || camerasHide || query.dateRange != dates {
                    narrowed.append(got)
                }
            }
        }

        #expect(exact >= 20, "\(exact) of \(rows.count * 3) exact. Misses: \(inexact)")
        #expect(narrowed.isEmpty, "Left out something asked for: \(narrowed)")
    }
}
#endif
