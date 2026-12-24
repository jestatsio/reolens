import SwiftUI
import WidgetKit

/// The link behind a camera in a widget: `reolens://camera/<camera id>/<channel>`.
///
/// A widget's links go to its own app without a registered scheme, so
/// `Info.plist` doesn't name this one and no other app or website can open it.
/// It is checked all the same, and `CameraStore.applyPendingIntentFocus()`
/// ignores a camera that isn't in the list.
extension AppIntentFocus.Target {
    public static func link(cameraID: UUID, channel: Int) -> URL {
        URL(string: "reolens://camera/\(cameraID.uuidString)/\(channel)")!
    }

    /// Nil for every link that `link(cameraID:channel:)` doesn't make.
    public init?(link: URL) {
        let parts = link.pathComponents  // "/", camera, channel
        guard parts.count == 3, let id = UUID(uuidString: parts[1]), let channel = Int(parts[2]), channel >= 0,
              link == Self.link(cameraID: id, channel: channel) else { return nil }
        self = .liveChannel(deviceID: id, channelID: channel)
    }
}

extension View {
    /// Opens the camera of a widget's link. Goes on the main window's content;
    /// a link never opens another window while that one is there.
    public func opensReolensLinks() -> some View {
        onOpenURL { link in
            if let target = AppIntentFocus.Target(link: link) { AppIntentFocus.request(target) }
        }
        .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
    }

    /// Clears the widgets of cameras that are no longer in the list. Goes on the
    /// main window's content, with the owner's own store.
    public func widgetsForgetRemovedCameras(of store: CameraStore) -> some View {
        onChange(of: store.knownCameraIDs, initial: true) { _, known in
            guard let known, SharedContainer.forgetCameras(except: known) else { return }
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
