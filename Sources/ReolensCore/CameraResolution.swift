import Foundation

public extension CameraAPI {
    /// Resolve a user-typed selector to a configured device. For anything that
    /// works on one camera of a hub or NVR, use ``resolveTarget(_:channel:)``.
    ///
    /// Shared by the CLI and MCP surfaces (0.10.0) so both accept the
    /// same selectors: an exact camera id, or an exact display name
    /// (case-insensitive). Ambiguous names and unknown selectors throw
    /// typed ``APIError`` values whose messages list camera ids/names
    /// only — never hosts or credentials (AGENTS.md §3).
    func resolveCamera(_ selector: String) async throws -> CameraResource {
        let all = try await cameras()
        if let byID = all.first(where: { $0.id == selector }) {
            return byID
        }
        let byName = all.filter { $0.displayName.caseInsensitiveCompare(selector) == .orderedSame }
        if byName.count == 1, let match = byName.first {
            return match
        }
        if byName.count > 1 {
            let ids = byName.map(\.id).joined(separator: ", ")
            throw APIError.badRequest("Name '\(selector)' matches \(byName.count) cameras; use an id instead: \(ids)")
        }
        throw APIError.cameraNotFound(selector)
    }

    /// Resolve a selector to one camera: a device, or a camera on a hub or NVR
    /// by its own (channel) name. Device ids and names win over channel names.
    ///
    /// The returned channel is nil when the selector names a device and the
    /// caller gave no `channel`. A `channel` that disagrees with the name
    /// throws, so a mix-up never reaches the wrong camera.
    func resolveTarget(_ selector: String, channel: Int?) async throws -> (camera: CameraResource, channel: Int?) {
        do {
            return (try await resolveCamera(selector), channel)
        } catch let error as APIError where error.code == APIError.cameraNotFound(selector).code {
            // Not a device; look for a camera on one.
        }
        var matches: [(camera: CameraResource, channel: Int)] = []
        var unreachable = 0
        // shortcut: asks one device at a time, use a task group if several offline devices make this slow
        for device in try await cameras() where !device.isSingleCamera {
            guard let channels = try? await channels(device.id) else {
                unreachable += 1
                continue
            }
            for match in channels where match.name?.caseInsensitiveCompare(selector) == .orderedSame {
                matches.append((device, match.id))
            }
        }
        if let channel, !matches.isEmpty {
            let agreeing = matches.filter { $0.channel == channel }
            guard !agreeing.isEmpty else {
                let actual = matches.map { "channel \($0.channel)" }.joined(separator: ", ")
                throw APIError.badRequest("'\(selector)' is \(actual), not channel \(channel)")
            }
            matches = agreeing
        }
        if matches.count > 1 {
            let choices = matches.map { "\($0.camera.id) channel \($0.channel)" }.joined(separator: ", ")
            throw APIError.badRequest("Name '\(selector)' matches \(matches.count) cameras; use an id and channel instead: \(choices)")
        }
        guard let match = matches.first else {
            guard unreachable == 0 else {
                throw APIError.upstreamUnreachable("No camera named '\(selector)' found, but \(unreachable) device(s) could not be reached")
            }
            throw APIError.cameraNotFound(selector)
        }
        return (match.camera, match.channel)
    }
}

public extension CameraResource {
    /// True only when the device is known to be one camera. A hub or NVR that
    /// isn't connected yet reports itself as a one-channel camera.
    var isSingleCamera: Bool { online && kind == .camera && channelCount <= 1 }
}

/// ISO-8601 parsing shared by the client-facing surfaces. Accepts both
/// fractional-second and plain internet-date-time forms, matching the
/// HTTP gateway's query parsing.
public enum APITime {
    /// Parse an ISO-8601 internet date-time (fractional seconds optional).
    public static func parseISO8601(_ value: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: value) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }

    /// Format a date as ISO-8601 internet date-time.
    public static func formatISO8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }
}
