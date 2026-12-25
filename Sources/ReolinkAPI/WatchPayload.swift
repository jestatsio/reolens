import Foundation

/// Everything the Watch gets. Names, times and small pictures only.
/// Never add a password, address, user name or hardware id.
public struct WatchPayload: Codable, Sendable, Equatable {
    public struct Camera: Codable, Sendable, Equatable, Identifiable {
        public let cameraID: UUID        // made up by Reolens, not by the camera
        public let channel: Int
        public let name: String
        public let lastUpdated: Date?
        public let lastMotionAt: Date?
        public var picture: Data?        // JPEG
        public var id: String { "\(cameraID.uuidString):\(channel)" }

        public init(
            cameraID: UUID, channel: Int, name: String,
            lastUpdated: Date? = nil, lastMotionAt: Date? = nil, picture: Data? = nil
        ) {
            self.cameraID = cameraID
            self.channel = channel
            self.name = name
            self.lastUpdated = lastUpdated
            self.lastMotionAt = lastMotionAt
            self.picture = picture
        }
    }

    public struct Event: Codable, Sendable, Equatable, Identifiable {
        public let id: UUID
        /// The `id` of its camera. Nil from an older iPhone app.
        public let camera: String?
        public let cameraName: String
        public let date: Date
        public let labels: [String]

        public init(id: UUID, camera: String? = nil, cameraName: String, date: Date, labels: [String]) {
            self.id = id
            self.camera = camera
            self.cameraName = cameraName
            self.date = date
            self.labels = labels
        }
    }

    public static let contextKey = "payload"
    public static let sizeLimit = 200_000    // WatchConnectivity refuses more than 262,144 bytes

    public var cameras: [Camera]             // most recent activity first
    public var events: [Event]

    public init(cameras: [Camera], events: [Event]) {
        self.cameras = cameras
        self.events = events
    }

    /// Binary property list. Over the limit, drops pictures from the end of the list.
    public func encoded() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var trimmed = self
        var data = try encoder.encode(trimmed)
        while data.count > Self.sizeLimit, let last = trimmed.cameras.lastIndex(where: { $0.picture != nil }) {
            trimmed.cameras[last].picture = nil
            data = try encoder.encode(trimmed)
        }
        return data
    }

    public init(encoded data: Data) throws {
        self = try PropertyListDecoder().decode(Self.self, from: data)
    }
}
