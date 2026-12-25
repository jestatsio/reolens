import Foundation

/// Builds RTSP, snapshot and recording URLs for a Reolink camera or NVR channel.
public struct StreamURLs: Sendable {

    public let credentials: CameraCredentials

    public init(credentials: CameraCredentials) {
        self.credentials = credentials
    }

    /// Ordered candidate URLs to try for a live view, in order of preference.
    ///
    /// Real-world Reolink Home Hub channels are not uniform — doorbells, Duo cameras,
    /// and TrackMix models expose their "main" view at non-standard paths. We try the
    /// common ones in priority order; the RTSP player walks through them and uses
    /// whichever responds with a video track.
    public func candidatesForLive(
        channel: Int = 0,
        stream: StreamKind = .main,
        rtspPort: Int = 554,
        preferredCodec: VideoCodec = .h264
    ) -> [URL] {
        let codecs = orderedCodecs(preferred: preferredCodec)
        switch stream {
        case .sub:
            return codecs.map { rtsp(channel: channel, stream: .sub, codec: $0, rtspPort: rtspPort) }
        case .main:
            return [
                codecs.map { rtsp(channel: channel, stream: .main, codec: $0, rtspPort: rtspPort) },
                codecs.map { rtsp(channel: channel, stream: .ext, codec: $0, rtspPort: rtspPort) },
                codecs.map { rtsp(channel: channel, stream: .sub, codec: $0, rtspPort: rtspPort) }
            ].flatMap { $0 }
        case .ext:
            return codecs.map { rtsp(channel: channel, stream: .ext, codec: $0, rtspPort: rtspPort) }
        }
    }

    /// Per-channel RTSP URL.
    /// Channel is 1-indexed in the path: channel 0 → `01`, channel 15 → `16`.
    /// For H.265 main streams on 4K/8MP cameras, set `codec` to `.h265`.
    public func rtsp(channel: Int = 0, stream: StreamKind = .main, codec: VideoCodec = .h264, rtspPort: Int = 554) -> URL {
        let prefix = codec == .h265 ? "h265Preview" : "h264Preview"
        let cc = String(format: "%02d", channel + 1)
        let user = credentials.username.addingPercentEncoding(withAllowedCharacters: .reolinkURLUser) ?? credentials.username
        let pass = credentials.password.addingPercentEncoding(withAllowedCharacters: .reolinkURLPassword) ?? credentials.password
        let s = stream == .ext ? "ext" : stream.rawValue
        let host = credentials.address.name
        let urlString = "rtsp://\(user):\(pass)@\(host):\(rtspPort)/\(prefix)_\(cc)_\(s)"
        return URL(string: urlString) ?? CameraCredentials.nowhere
    }

    /// JPEG snapshot URL using the `cmd=Snap` GET.
    /// Without a token there is no address: the password must not be sent
    /// again and again to a camera that refuses it.
    public func snapshot(channel: Int = 0, token: String) -> URL {
        var components = URLComponents(url: credentials.cgiURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "cmd", value: "Snap"),
            URLQueryItem(name: "channel", value: String(channel)),
            URLQueryItem(name: "rs", value: UUID().uuidString.replacingOccurrences(of: "-", with: "")),
            URLQueryItem(name: "token", value: token)
        ]
        return components.url!
    }

    /// HTTP URL for downloading a recording file from the hub/NVR storage.
    /// AVPlayer can stream this directly — Reolink supports HTTP Range requests
    /// for these endpoints, so you don't need to fully download before play.
    public func recordingDownload(
        source: String,
        output: String? = nil,
        token: String
    ) -> URL {
        var components = URLComponents(url: credentials.cgiURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "cmd", value: "Download"),
            URLQueryItem(name: "source", value: source),
            URLQueryItem(name: "output", value: output ?? source),
            URLQueryItem(name: "token", value: token)
        ]
        return components.url!
    }
}

private func orderedCodecs(preferred: VideoCodec) -> [VideoCodec] {
    switch preferred {
    case .h264:
        return [.h264, .h265]
    case .h265:
        return [.h265, .h264]
    }
}

private extension CharacterSet {
    static let reolinkURLUser: CharacterSet = {
        var s = CharacterSet.urlUserAllowed
        s.remove(charactersIn: "@:/?#")
        return s
    }()
    static let reolinkURLPassword: CharacterSet = {
        var s = CharacterSet.urlPasswordAllowed
        s.remove(charactersIn: "@:/?#")
        return s
    }()
}
