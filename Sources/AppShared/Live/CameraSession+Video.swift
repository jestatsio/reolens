import ReolinkAPI
import ReolinkStreaming

extension CameraSession {
    /// The only place that makes a player for live video, so a demo camera
    /// can't get one that connects.
    func makePlayer(channel: Int, stream: StreamKind, rotationDegrees: Int) async -> LiveVideoPlayer {
        if let sample {
            return LiveVideoPlayer(looping: sample.video(channel), rotationDegrees: rotationDegrees)
        }
        let credentials = await client.credentials
        return LiveVideoPlayer(
            urls: StreamURLs(credentials: credentials).candidatesForLive(
                channel: channel, stream: stream, preferredCodec: entry.preferredCodec),
            username: credentials.username,
            password: credentials.password,
            rotationDegrees: rotationDegrees)
    }
}
