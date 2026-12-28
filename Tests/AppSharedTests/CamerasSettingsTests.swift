import Foundation
import ReolinkAPI
import Testing
@testable import AppShared

@Suite("Cameras in Settings") struct CamerasSettingsTests {
    let entry = CameraEntry(displayName: "Home Hub", host: "10.0.0.5", username: "admin")
    @Test("What the Cameras group says", arguments: [
        ([], GroupStatus("None added")),
        ([.connected(online: 5, of: 5), .connected(online: 1, of: 1)], GroupStatus("6 online")),
        ([.connected(online: 4, of: 5), .connected(online: 1, of: 1)], GroupStatus("5 of 6 online", needsAttention: true)),
        ([.connected(online: 5, of: 5), .failed], GroupStatus("5 of 6 online", needsAttention: true)),
        ([.connected(online: 5, of: 5), .needsPassword], GroupStatus("1 needs a password", needsAttention: true)),
        ([.connected(online: 5, of: 5), .connecting], GroupStatus("Connecting")),
        ([.connected(online: 5, of: 5), .notConnected], GroupStatus("5 online")),
        ([.notConnected], nil),
    ] as [([CameraReach], GroupStatus?)])
    func status(cameras: [CameraReach], expected: GroupStatus?) {
        #expect(CamerasSettings.status(cameras) == expected)
    }
    @Test("A single camera is one row, also before it connects") func single() {
        let porch = ChannelStatus(channel: 0, name: "On camera", online: 1, typeInfo: nil)
        #expect(CamerasSettings.rows(for: entry, channels: []).map(\.title) == ["Home Hub"])
        #expect(CamerasSettings.rows(for: entry, channels: [porch]).map(\.channel) == [nil])
        #expect(CamerasSettings.rows(for: entry, channels: []).map(\.id)
                == CamerasSettings.rows(for: entry, channels: [porch]).map(\.id), "or its open page would close")
    }
    @Test("A hub is one row, then one for each camera") func hub() {
        let rows = CamerasSettings.rows(for: entry, channels: [
            ChannelStatus(channel: 0, name: "Porch", online: 1, typeInfo: nil),
            ChannelStatus(channel: 2, name: " ", online: 0, typeInfo: "RLC"),
        ])
        #expect(rows.map(\.title) == ["Home Hub", "Porch", "Channel 3"])
        #expect(rows.map(\.channel) == [nil, 0, 2])
    }
    @Test("Errors shown for a camera never contain its address", arguments: [true, false]) func messages(saving: Bool) {
        let url = URL(string: "https://admin:pw@10.0.0.5/cgi-bin/api.cgi?token=abc")!
        let error = URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url, NSLocalizedDescriptionKey: "\(url)"])
        let text = CamerasSettings.message(for: error, saving: saving)
        #expect(!text.contains("10.0.0.5") && !text.contains("pw") && !text.contains("abc"))
        #expect(CamerasSettings.message(for: CGIError(rspCode: CGIErrorCode.notSupport.rawValue), saving: saving)
                == "This camera doesn't support this setting.")
    }
}

@Suite("What the camera draws on its picture")
struct OsdEditsTests {
    private func settings(name: Int, time: Int) -> OsdSettings {
        OsdSettings(channel: 0, osdChannel: .init(enable: name), osdTime: .init(enable: time))
    }

    @Test("a switch goes back when the camera refuses")
    func refused() {
        var edits = OsdEdits(settings(name: 1, time: 1))
        edits.shown = settings(name: 0, time: 1)
        edits.startSaving()
        edits.finishSaving(edits.shown, worked: false)
        #expect(edits.shown == settings(name: 1, time: 1))
    }

    @Test("with two saves on the way, the last one decides")
    func two() {
        let first = settings(name: 0, time: 1), second = settings(name: 0, time: 0)
        var edits = OsdEdits(settings(name: 1, time: 1))
        for change in [first, second] {
            edits.shown = change
            edits.startSaving()
        }
        var refusedLast = edits
        // The second sends the first change, too.
        edits.finishSaving(first, worked: false)
        #expect(edits.shown == second)
        edits.finishSaving(second, worked: true)
        #expect(edits.shown == second)

        refusedLast.finishSaving(first, worked: true)
        refusedLast.finishSaving(second, worked: false)
        #expect(refusedLast.shown == first)
    }
}
