import CoreGraphics
import Foundation
import ImageIO
import ReolinkAPI
import UniformTypeIdentifiers

/// Makes the package for the Watch from what the iPhone has saved for its widgets.
enum WatchPayloadBuilder {
    private struct Place: Hashable {
        let camera: UUID
        let channel: Int
    }

    /// - Parameters:
    ///   - connected: The live channels of the cameras that are connected.
    ///   - previous: What the Watch has now.
    static func make(
        cameras: [CameraEntry],
        connected: [UUID: [ChannelStatus]],
        previous: WatchPayload?,
        snapshots: [SharedContainer.LatestSnapshot],
        events: [SharedContainer.RecentMotionEvent],
        now: Date = Date(),
        picture: (SharedContainer.LatestSnapshot) -> Data?
    ) -> WatchPayload {
        let names = Names(cameras: cameras, connected: connected)
        let sent = Dictionary(
            (previous?.cameras ?? []).map { (Place(camera: $0.cameraID, channel: $0.channel), $0) }, uniquingKeysWith: { a, _ in a })
        let saved = Dictionary(
            snapshots.map { (Place(camera: $0.cameraID, channel: $0.channel), $0) }, uniquingKeysWith: { _, new in new })
        // Alerts that a Mac sent are only in the list of events.
        let motion = Dictionary(
            events.map { (Place(camera: $0.cameraID, channel: $0.channel), $0.timestamp) }, uniquingKeysWith: max)

        let rows = cameras.flatMap { entry -> [WatchPayload.Camera] in
            let live = connected[entry.id] ?? []
            // Without a connection nothing says what the hub has, so what was there stays.
            let places = live.isEmpty
                ? Set(sent.keys).union(saved.keys).filter { $0.camera == entry.id }.sorted { $0.channel < $1.channel }
                : live.map { Place(camera: entry.id, channel: $0.channel) }
            return places.map { place in
                let snapshot = saved[place], old = sent[place]
                let liveName = live.first { $0.channel == place.channel }.map { $0.name ?? "" }
                return WatchPayload.Camera(
                    cameraID: entry.id, channel: place.channel,
                    name: names.safe(liveName ?? old?.name ?? snapshot?.cameraName ?? "", channel: place.channel),
                    lastUpdated: snapshot?.lastUpdated ?? old?.lastUpdated,
                    lastMotionAt: [snapshot?.lastMotionAt, old?.lastMotionAt, motion[place]].compactMap(\.self).max(),
                    picture: snapshot.flatMap(picture) ?? old?.picture)
            }
        }
        let byActivity = rows.enumerated().sorted { a, b in
            let first = a.element.lastMotionAt ?? .distantPast, second = b.element.lastMotionAt ?? .distantPast
            return first == second ? a.offset < b.offset : first > second
        }.map(\.element)

        let listed = Set(cameras.map(\.id))
        // An event has the camera's own name, the list the one the user gave it.
        let rowNames = Dictionary(
            rows.map { (Place(camera: $0.cameraID, channel: $0.channel), $0.name) }, uniquingKeysWith: { a, _ in a })
        let recent = events
            .filter { listed.contains($0.cameraID) && now.timeIntervalSince($0.timestamp) < 86_400 }
            .sorted { $0.timestamp > $1.timestamp }
            // The package has a size limit, and a busy day has hundreds.
            .prefix(50)
            .map { event in
                WatchPayload.Event(
                    id: event.id,
                    camera: WatchPayload.Camera(cameraID: event.cameraID, channel: event.channel, name: "").id,
                    cameraName: rowNames[Place(camera: event.cameraID, channel: event.channel)]
                        ?? names.safe(event.cameraName, channel: event.channel),
                    date: event.timestamp,
                    labels: event.aiTags.map { DetectionType.fromReolinkString($0)?.label ?? $0 })
            }
        return WatchPayload(cameras: byActivity, events: recent)
    }

    /// At most 320 pixels wide or high. Nil if it isn't a picture.
    static func shrink(_ jpeg: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 320,
              ] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, small, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    /// A camera added without a name is named after its address, and that must not
    /// leave the iPhone.
    private struct Names {
        private let addresses: [String]
        private let hardwareIDs: [String]

        init(cameras: [CameraEntry], connected: [UUID: [ChannelStatus]]) {
            addresses = cameras.map { $0.host.lowercased() }.filter { !$0.isEmpty }
            hardwareIDs = (cameras.map(\.uid) + connected.values.joined().map(\.uid))
                .compactMap { $0?.lowercased() }.filter { !$0.isEmpty }
        }

        // shortcut: an old host name typed as a camera's name isn't recognized, store the name's origin if that matters
        func safe(_ name: String, channel: Int) -> String {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let lowercased = name.lowercased()
            let isPrivate = hardwareIDs.contains { lowercased.contains($0) }
                // A host can be one plain word, such as "hub", which other names contain by chance.
                || addresses.contains { $0.contains(".") || $0.contains(":") ? lowercased.contains($0) : lowercased == $0 }
                || name.range(of: #"\d+\.\d+\.\d+\.\d+"#, options: .regularExpression) != nil
            return name.isEmpty || isPrivate ? "Camera \(channel + 1)" : name
        }
    }
}
