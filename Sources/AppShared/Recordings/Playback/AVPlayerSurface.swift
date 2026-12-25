import SwiftUI
import AVFoundation
import AVKit

/// Platform-bridge view that hosts an externally-owned `AVPlayer`.
/// Used by `ClipView` so playback chrome,
/// keyboard shortcuts, AirPlay routing, Picture-in-Picture, and
/// VoiceOver all come from the system AVKit views rather than a
/// hand-rolled wrapper. iOS uses `AVPlayerViewController`; macOS
/// uses `AVPlayerView` — both attach the engine's `player` and
/// react to identity changes (quality swap → new player).
public struct AVPlayerSurface: View {
    public let player: AVPlayer
    private let showsControls: Bool

    /// - Parameter showsControls: Without them there is no Picture in Picture and nothing
    ///   in Now Playing either.
    public init(player: AVPlayer, showsControls: Bool = true) {
        self.player = player
        self.showsControls = showsControls
    }

    public var body: some View {
        #if os(iOS) || os(visionOS)
        AVPlayerViewControllerRepresentable(player: player, showsControls: showsControls)
        #else
        AVPlayerViewRepresentable(player: player, showsControls: showsControls)
        #endif
    }
}

#if os(iOS) || os(visionOS)
private struct AVPlayerViewControllerRepresentable: UIViewControllerRepresentable {
    let player: AVPlayer
    let showsControls: Bool

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = showsControls
        vc.allowsPictureInPicturePlayback = showsControls
        vc.updatesNowPlayingInfoCenter = showsControls
        // Its button would lie over the picture whenever the video stands still.
        vc.allowsVideoFrameAnalysis = showsControls
        // Recordings don't use entry-from-PiP gestures yet, but
        // future deep-link support benefits from the OS knowing this
        // is a candidate.
        vc.canStartPictureInPictureAutomaticallyFromInline = false
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        if vc.player !== player {
            vc.player = player
        }
    }
}
#else
private struct AVPlayerViewRepresentable: NSViewRepresentable {
    let player: AVPlayer
    let showsControls: Bool

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = showsControls ? .floating : .none
        view.showsFrameSteppingButtons = showsControls
        view.updatesNowPlayingInfoCenter = showsControls
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player {
            view.player = player
        }
    }
}
#endif
