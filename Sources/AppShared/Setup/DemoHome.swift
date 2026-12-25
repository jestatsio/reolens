import Foundation
import ReolinkAPI

/// A home with four cameras to try the app with. It lives in memory: it opens
/// no connection, and it is gone when nobody holds its store any more.
@MainActor
public enum DemoHome {
    public static let cameraID = UUID(uuidString: "DE300000-0000-4000-8000-000000000001")!

    public static func makeStore(_ sample: SampleCamera) async -> CameraStore {
        let defaults = MemoryDefaults()
        // Live video is the first thing to see, also in the grid.
        defaults.set(true, forKey: GridPreviewSetting.liveGridDefaultsKey)
        let store = CameraStore(
            listPersistence: CameraListPersistence(backend: MemoryCameraList()),
            preferences: AppPreferences(defaults: defaults),
            places: .inMemory(sample, defaults: defaults))
        let hub = CameraEntry(
            id: cameraID, displayName: "Demo Home",
            host: sample.credentials.host, username: sample.credentials.username)
        _ = store.add(hub, password: sample.credentials.password)
        // Adding it opened it. The demo begins with all cameras.
        store.selection = nil
        // The log puts each new one first.
        for clip in SampleCamera.clips(before: sample.started).sorted(by: { $0.start < $1.start }) {
            await store.places.alerts.record(clip.alert(cameraID: cameraID))
        }
        return store
    }
}

/// The cameras of the demo: their names, their video, and what they saw.
public struct SampleCamera: Sendable {
    struct Channel: Sendable {
        let number: Int
        let name: String
        /// Its part of the file names in `Resources/DemoHome`.
        let slug: String
    }

    struct Clip: Sendable {
        let channel: Channel
        let start: Date
        let kind: DetectionType

        /// As long as the video in `Resources/DemoHome`.
        static let length: TimeInterval = 12
        /// Names the camera, because a player asks for a clip by its name alone.
        var fileName: String { "demo-\(channel.slug)-\(Int(start.timeIntervalSince1970)).mp4" }

        func alert(cameraID: UUID) -> NotificationRecord {
            NotificationRecord(
                timestamp: start, source: .local, cameraID: cameraID, channel: channel.number, cameraName: channel.name,
                detectionTag: kind.rawValue, title: "\(kind.label) detected", body: channel.name)
        }
    }

    static let channels = [
        Channel(number: 0, name: "Front Door", slug: "front-door"),
        Channel(number: 1, name: "Driveway", slug: "driveway"),
        Channel(number: 2, name: "Backyard", slug: "backyard"),
        Channel(number: 3, name: "Garage", slug: "garage"),
    ]

    /// Both the recordings and the alerts, so that each alert has its clip.
    static func clips(before now: Date) -> [Clip] {
        let minute = 60, day = 24 * 60 * minute
        let events: [(channel: Int, secondsAgo: Int, kind: DetectionType)] = [
            // A walk past three cameras, for Follow the Action. Nobody comes to the garage.
            (1, 270, .vehicle),
            (0, 240, .person),
            (2, 210, .pet),
            // Not a package: the visitor takes it away again.
            (0, 310 * minute, .person),
            (1, day + 55 * minute, .vehicle),
            (0, day + 190 * minute, .person),
        ]
        return events.map { event in
            Clip(
                channel: channels[event.channel],
                start: now.addingTimeInterval(TimeInterval(-event.secondsAgo)),
                kind: event.kind)
        }
    }

    let footage: URL
    /// In whole seconds, as a camera counts.
    let started: Date

    /// Nil unless every file is there and can be read.
    public init?(footage: URL?, started: Date = .now) {
        guard let footage else { return nil }
        self.footage = footage
        self.started = Date(timeIntervalSince1970: started.timeIntervalSince1970.rounded(.down))
        for channel in Self.channels {
            for file in [video(channel.number), still(channel.number)]
            where !FileManager.default.isReadableFile(atPath: file.path(percentEncoded: false)) {
                return nil
            }
        }
    }

    func video(_ channel: Int) -> URL { file(channel, "mp4") }
    func still(_ channel: Int) -> URL { file(channel, "jpg") }
    private func file(_ channel: Int, _ type: String) -> URL {
        footage.appending(path: "demo-\(Self.channels[channel].slug).\(type)")
    }

    /// The video of a clip. Goes by the camera's part of the name only: a list of
    /// recordings from an earlier demo, which has other times, may still be in use.
    func video(ofClip fileName: String) -> URL? {
        Self.channels.first { fileName.hasPrefix("demo-\($0.slug)-") }.map { video($0.number) }
    }

    var channelStatuses: [ChannelStatus] {
        Self.channels.map { ChannelStatus(channel: $0.number, name: $0.name, online: 1, typeInfo: nil, sleep: 0) }
    }

    /// The host says when the demo started, because `DemoAnswers` gets nothing
    /// but the request.
    var credentials: CameraCredentials {
        CameraCredentials(host: "\(DemoAnswers.hostPrefix)\(Int(started.timeIntervalSince1970))", username: "demo", password: "demo")
    }

    var urlSession: URLSession { DemoAnswers.session }
}

/// Answers every request of a demo camera inside the app, so that none can
/// leave it, whatever a screen asks for.
final class DemoAnswers: URLProtocol {
    static let hostPrefix = "demo-"
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DemoAnswers.self]
        return URLSession(configuration: configuration)
    }()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil),
              let answer = try? JSONSerialization.data(withJSONObject: Self.answer(to: request))
        else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer)
        client?.urlProtocolDidFinishLoading(self)
    }

    /// One answer for each command in the request, as a camera does it.
    private static func answer(to request: URLRequest) -> [[String: Any]] {
        let commands = body(of: request)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } ?? [[:]]
        return commands.map { command in
            let name = command["cmd"] as? String ?? ""
            let value: [String: Any]?
            switch name {
            case "Login": value = ["Token": ["leaseTime": 3600, "name": "demo"] as [String: Any]]
            case "Search": value = searchResult(for: command, host: request.url?.host() ?? "")
            default: value = nil
            }
            guard let value else {
                return ["cmd": name, "code": 1, "error": ["rspCode": CGIErrorCode.notSupport.rawValue, "detail": "not support"] as [String: Any]]
            }
            return ["cmd": name, "code": 0, "value": value]
        }
    }

    private static func searchResult(for command: [String: Any], host: String) -> [String: Any]? {
        guard host.hasPrefix(hostPrefix), let seconds = TimeInterval(host.dropFirst(hostPrefix.count)),
              let param = command["param"] as? [String: Any], let search = param["Search"] as? [String: Any],
              let channel = search["channel"] as? Int,
              let first = date(search["StartTime"]), let last = date(search["EndTime"])
        else { return nil }
        // Only High clips.
        let isHigh = search["streamType"] as? String != "sub"
        let clips = SampleCamera.clips(before: Date(timeIntervalSince1970: seconds))
            .filter { isHigh && $0.channel.number == channel }
        let month = ReolinkTime(date: first)
        // One digit for each day of the month: 1 if there is a recording.
        let days = Set(clips.map { ReolinkTime(date: $0.start) }.filter { $0.year == month.year && $0.mon == month.mon }.map(\.day))
        let table: String = (1...31).map { days.contains($0) ? "1" : "0" }.joined()
        let status: [String: Any] = ["year": month.year, "mon": month.mon, "table": table]
        let files: [[String: Any]] = clips.filter { (first...max(first, last)).contains($0.start) }.map { clip in
            [
                "name": clip.fileName,
                "type": "main",
                "StartTime": time(clip.start),
                "EndTime": time(clip.start.addingTimeInterval(SampleCamera.Clip.length)),
                "trigger": clip.kind.bit,
            ]
        }
        return ["SearchResult": ["channel": channel, "Status": [status], "File": files] as [String: Any]]
    }

    private static func date(_ time: Any?) -> Date? {
        guard let time = time as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: time) else { return nil }
        return try? JSONDecoder().decode(ReolinkTime.self, from: data).date()
    }

    private static func time(_ date: Date) -> [String: Int] {
        let time = ReolinkTime(date: date)
        return ["year": time.year, "mon": time.mon, "day": time.day, "hour": time.hour, "min": time.min, "sec": time.sec]
    }

    /// `URLSession` hands the body over as a stream.
    private static func body(of request: URLRequest) -> Data? {
        guard let stream = request.httpBodyStream else { return request.httpBody }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(contentsOf: buffer[..<count])
        }
    }
}
