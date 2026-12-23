import Foundation
import ReolensCore

/// One clip from a search across cameras, with what the clip tools need to open it.
struct FoundRecording: Encodable {
    let camera: String
    let device: CameraID
    let channel: Int
    let recording: RecordingResource
}

struct FleetSearchResult: Encodable {
    var recordings: [FoundRecording] = []
    /// Cameras whose recordings are missing from the result.
    var notSearched: [String] = []
    /// True when older matches were left out to stay within the limit.
    var more = false
}

/// Search every camera, newest first. Devices run side by side, but the
/// cameras on one hub take turns so it isn't flooded with requests.
func searchAllRecordings(_ api: any CameraAPI, _ query: RecordingQuery, limit: Int) async throws -> FleetSearchResult {
    var query = query
    query.limit = limit
    let perCamera = query
    var result = try await withThrowingTaskGroup(of: FleetSearchResult.self) { group in
        for device in try await api.cameras() {
            group.addTask { try await searchDevice(api, device, perCamera) }
        }
        return try await group.reduce(into: FleetSearchResult()) { all, part in
            all.recordings += part.recordings
            all.notSearched += part.notSearched
            all.more = all.more || part.more
        }
    }
    result.recordings.sort { ($0.recording.start, $1.camera) > ($1.recording.start, $0.camera) }
    result.notSearched.sort()
    result.more = result.more || result.recordings.count > limit
    result.recordings = Array(result.recordings.prefix(limit))
    return result
}

private func searchDevice(_ api: any CameraAPI, _ device: CameraResource, _ query: RecordingQuery) async throws -> FleetSearchResult {
    var result = FleetSearchResult()
    let channels: [ChannelResource]
    do {
        channels = try await api.channels(device.id)
    } catch {
        try rethrowIfNotTheCamera(error)
        result.notSearched.append(device.displayName)
        return result
    }
    for channel in channels {
        let name = channels.count > 1 ? channel.name ?? "\(device.displayName) channel \(channel.id)" : device.displayName
        do {
            let page = try await api.recordings(device.id, channel: channel.id, query)
            result.recordings += page.items.map { FoundRecording(camera: name, device: device.id, channel: channel.id, recording: $0) }
            result.more = result.more || page.nextCursor != nil
        } catch {
            try rethrowIfNotTheCamera(error)
            result.notSearched.append(name)
        }
    }
    return result
}

/// A token without this right, a bad window or a stopped app fails every camera
/// alike, so it is the answer, not a camera to skip.
private func rethrowIfNotTheCamera(_ error: any Error) throws {
    guard let error = error as? APIError, ![400, 403].contains(error.status) else { throw error }
}
