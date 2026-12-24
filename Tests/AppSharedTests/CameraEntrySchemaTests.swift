import Testing
import Foundation
@testable import AppShared

/// AGENTS.md §7 — `cameras.json` is read by every Reolens install on
/// the user's iCloud account, including older versions. New fields
/// must decode-and-ignore on old apps; absent fields must be
/// tolerated by new apps. These tests pin both directions.
@Suite("CameraEntry schema")
struct CameraEntrySchemaTests {

    @Test("Decoding a 0.3.0-shaped entry tolerates absent 0.4.x fields")
    func decodesOldSchema() throws {
        // 0.3.0 entries had no `tlsFingerprint` and no
        // `hiddenAppBadgeChannels`. New apps must still decode them.
        let json = """
        {
            "id": "11111111-1111-1111-1111-111111111111",
            "displayName": "Front Door",
            "host": "192.168.1.42",
            "port": 80,
            "username": "admin",
            "useHTTPS": false,
            "preferredCodec": "h264",
            "channelStreamRotations": {},
            "dualLensOverrides": [],
            "gridPreset": "adaptive",
            "channelOrder": []
        }
        """.data(using: .utf8)!
        let entry = try JSONDecoder().decode(CameraEntry.self, from: json)
        #expect(entry.displayName == "Front Door")
        #expect(entry.tlsFingerprint == nil)
        #expect(entry.hiddenAppBadgeChannels.isEmpty)
    }

    @Test("Encoding a 0.4.1 entry preserves new fields for older apps to ignore")
    func encodesNewFields() throws {
        let id = UUID()
        let entry = CameraEntry(
            id: id,
            displayName: "Driveway",
            host: "10.0.0.5",
            username: "admin",
            tlsFingerprint: "abc123base64==",
            hiddenAppBadgeChannels: [0, 2]
        )
        let data = try JSONEncoder().encode(entry)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains("tlsFingerprint"))
        #expect(json.contains("abc123base64=="))
        #expect(json.contains("hiddenAppBadgeChannels"))
    }

    @Test("Round-trip preserves all fields")
    func roundTrips() throws {
        let id = UUID()
        let entry = CameraEntry(
            id: id,
            displayName: "Back Yard",
            host: "192.168.1.7",
            port: 443,
            username: "user",
            useHTTPS: true,
            tlsFingerprint: "xyz==",
            hiddenAppBadgeChannels: [1, 3]
        )
        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(CameraEntry.self, from: data)
        #expect(decoded == entry)
    }

    // MARK: - 0.7.0 Phase 4b — UID field

    @Test("UID round-trips through JSON when present")
    func uidRoundTrips() throws {
        let entry = CameraEntry(
            displayName: "Driveway",
            host: "10.0.0.5",
            username: "admin",
            uid: "9876543210ABCDEF"
        )
        let data = try JSONEncoder().encode(entry)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains("uid"))
        #expect(json.contains("9876543210ABCDEF"))
        let decoded = try JSONDecoder().decode(CameraEntry.self, from: data)
        #expect(decoded.uid == "9876543210ABCDEF")
    }

    @Test("Absent UID stays nil and is not emitted to JSON")
    func uidAbsent() throws {
        // A camera that hasn't yet completed a Baichuan login has
        // no UID. We must not emit a noisy `uid: null` for the
        // common case — iCloud-sync diffs stay clean and older
        // Reolens builds (which decode-and-ignore the field) see
        // no change vs. a pre-Phase-4b cameras.json.
        let entry = CameraEntry(
            displayName: "Front Door",
            host: "10.0.0.5",
            username: "admin"
        )
        let data = try JSONEncoder().encode(entry)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("uid"))
        let decoded = try JSONDecoder().decode(CameraEntry.self, from: data)
        #expect(decoded.uid == nil)
    }

    @Test("Decoding an older cameras.json without uid tolerates the absent field")
    func uidDecodesOldSchema() throws {
        // Same shape as the 0.3.0 fixture in `decodesOldSchema`
        // above, just exercising the new `uid` field path.
        let json = """
        {
            "id": "22222222-2222-2222-2222-222222222222",
            "displayName": "Old Cam",
            "host": "192.168.1.42",
            "port": 80,
            "username": "admin",
            "useHTTPS": false,
            "preferredCodec": "h264",
            "channelStreamRotations": {},
            "dualLensOverrides": [],
            "gridPreset": "adaptive",
            "channelOrder": []
        }
        """.data(using: .utf8)!
        let entry = try JSONDecoder().decode(CameraEntry.self, from: json)
        #expect(entry.uid == nil)
    }

    @Test("Decoding a 0.7.0 cameras.json with a remoteHost field is tolerated")
    func remoteHostFromOldSchemaIsIgnored() throws {
        // 0.7.0 briefly persisted a `remoteHost` field for manual
        // DDNS fallback. The feature was removed in favour of
        // Tailscale-based remote access; existing JSON written by
        // that build must still decode cleanly with the field
        // simply dropped.
        let json = """
        {
            "id": "44444444-4444-4444-4444-444444444444",
            "displayName": "Old DDNS Cam",
            "host": "192.168.1.50",
            "port": 80,
            "username": "admin",
            "useHTTPS": false,
            "preferredCodec": "h264",
            "channelStreamRotations": {},
            "dualLensOverrides": [],
            "gridPreset": "adaptive",
            "channelOrder": [],
            "remoteHost": "old.duckdns.org"
        }
        """.data(using: .utf8)!
        let entry = try JSONDecoder().decode(CameraEntry.self, from: json)
        #expect(entry.host == "192.168.1.50")
    }

    // MARK: - 0.9.0 A4 — controlTransport field

    @Test("controlTransport round-trips through JSON when present")
    func controlTransportRoundTrips() throws {
        let entry = CameraEntry(
            displayName: "CX410",
            host: "10.0.0.7",
            username: "admin",
            controlTransport: .baichuan
        )
        let data = try JSONEncoder().encode(entry)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains("controlTransport"))
        #expect(json.contains("baichuan"))
        let decoded = try JSONDecoder().decode(CameraEntry.self, from: data)
        #expect(decoded.controlTransport == .baichuan)
        #expect(decoded == entry)
    }

    @Test("Absent controlTransport stays nil and is not emitted to JSON")
    func controlTransportAbsent() throws {
        let entry = CameraEntry(displayName: "Front Door", host: "10.0.0.5", username: "admin")
        let data = try JSONEncoder().encode(entry)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(!json.contains("controlTransport"))
        let decoded = try JSONDecoder().decode(CameraEntry.self, from: data)
        #expect(decoded.controlTransport == nil)
    }

    @Test("Decoding an older cameras.json without controlTransport tolerates the absent field")
    func controlTransportDecodesOldSchema() throws {
        let json = """
        {
            "id": "33333333-3333-3333-3333-333333333333",
            "displayName": "Old Cam",
            "host": "192.168.1.42",
            "port": 80,
            "username": "admin",
            "useHTTPS": false,
            "preferredCodec": "h264",
            "channelStreamRotations": {},
            "dualLensOverrides": [],
            "gridPreset": "adaptive",
            "channelOrder": []
        }
        """.data(using: .utf8)!
        let entry = try JSONDecoder().decode(CameraEntry.self, from: json)
        #expect(entry.controlTransport == nil)
    }

    @Test("An unrecognized future controlTransport value decodes to nil rather than throwing")
    func controlTransportUnknownStringTolerated() throws {
        // A newer Reolens build might persist a transport this build doesn't
        // know (e.g. "webrtc"). Older apps must decode-and-ignore it, not
        // throw — AGENTS.md §7 forward compatibility.
        let json = """
        {
            "id": "55555555-5555-5555-5555-555555555555",
            "displayName": "Future Cam",
            "host": "192.168.1.60",
            "port": 80,
            "username": "admin",
            "useHTTPS": false,
            "preferredCodec": "h264",
            "channelStreamRotations": {},
            "dualLensOverrides": [],
            "gridPreset": "adaptive",
            "channelOrder": [],
            "controlTransport": "webrtc"
        }
        """.data(using: .utf8)!
        let entry = try JSONDecoder().decode(CameraEntry.self, from: json)
        #expect(entry.controlTransport == nil)
    }

    // MARK: - Codable round-trip on CameraEntry

    @Test("CameraEntry.homeKitEnabled round-trips through JSON")
    func entryCodableRoundTripWithFlag() throws {
        let entry = CameraEntry(
            id: UUID(),
            displayName: "Driveway",
            host: "10.0.0.1",
            username: "admin",
            homeKitEnabled: true
        )
        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(CameraEntry.self, from: data)
        #expect(decoded.homeKitEnabled)
        #expect(decoded.id == entry.id)
    }

    @Test("Older cameras.json without homeKitEnabled decodes to false")
    func entryCodableForwardCompat() throws {
        // Hand-rolled JSON missing the new field — simulates a
        // cameras.json written by a pre-0.6.0 build.
        let json = """
        {
          "id": "\(UUID().uuidString)",
          "displayName": "Legacy",
          "host": "10.0.0.1",
          "port": 80,
          "username": "admin",
          "useHTTPS": false,
          "preferredCodec": "h264",
          "channelStreamRotations": {},
          "dualLensOverrides": [],
          "gridPreset": "adaptive",
          "channelOrder": [],
          "hiddenAppBadgeChannels": []
        }
        """
        let decoded = try JSONDecoder().decode(CameraEntry.self, from: Data(json.utf8))
        #expect(!decoded.homeKitEnabled, "Default must be OFF for forward-compat reads")
    }

    @Test("encode omits homeKitEnabled when false to keep cameras.json clean")
    func encodeOmitsDefaultFlag() throws {
        let entry = CameraEntry(
            id: UUID(),
            displayName: "Plain",
            host: "10.0.0.1",
            username: "admin"
        )
        let data = try JSONEncoder().encode(entry)
        let json = String(data: data, encoding: .utf8) ?? ""
        #expect(!json.contains("homeKitEnabled"), "JSON should omit the field when false")
    }

    @Test("encode emits homeKitEnabled when true")
    func encodeEmitsTrueFlag() throws {
        let entry = CameraEntry(
            id: UUID(),
            displayName: "Exposed",
            host: "10.0.0.1",
            username: "admin",
            homeKitEnabled: true
        )
        let data = try JSONEncoder().encode(entry)
        let json = String(data: data, encoding: .utf8) ?? ""
        #expect(json.contains("homeKitEnabled"))
        #expect(json.contains("true"))
    }

    @Test("Fields that only 0.10 uses survive being opened and saved here")
    func olderFieldsSurviveARewrite() throws {
        // Literal 0.10 JSON, so renaming a key here fails the test.
        let json = """
        {
            "id": "66666666-6666-6666-6666-666666666666",
            "displayName": "Porch",
            "host": "10.0.0.5",
            "port": 80,
            "username": "admin",
            "useHTTPS": false,
            "preferredCodec": "h264",
            "channelStreamRotations": {},
            "dualLensOverrides": [],
            "gridPreset": "adaptive",
            "channelOrder": [],
            "hiddenAppBadgeChannels": [],
            "homeKitEnabled": true,
            "uid": "9876543210ABCDEF"
        }
        """.data(using: .utf8)!
        var entry = try JSONDecoder().decode(CameraEntry.self, from: json)
        entry.displayName = "Front Porch"
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry))
        let keys = try #require(saved as? [String: Any])
        #expect(keys["homeKitEnabled"] as? Bool == true)
        #expect(keys["uid"] as? String == "9876543210ABCDEF")
    }
}
