import SwiftUI

/// The link behind a camera in a widget: `reolens://camera/<camera id>/<channel>`.
///
/// A widget's links go to its own app without a registered scheme, so
/// `Info.plist` doesn't name this one and no other app or website can open it.
/// It is checked all the same, and `CameraStore.applyPendingIntentFocus()`
/// ignores a camera that isn't in the list.
extension AppIntentFocus.Target {
    /// What every link starts with. The main window asks for these.
    public static let linkStart = "reolens://camera/"

    public static func link(cameraID: UUID, channel: Int) -> URL {
        URL(string: "\(linkStart)\(cameraID.uuidString)/\(channel)")!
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
    /// Opens the camera of a widget's link. Goes on the main window's content, which
    /// prefers links that begin with `linkStart`, so none opens another window.
    public func opensReolensLinks() -> some View {
        onOpenURL { link in
            if let target = AppIntentFocus.Target(link: link) { AppIntentFocus.request(target) }
        }
    }

    /// Clears the widgets of cameras that have been out of the list for a while, once a
    /// day while the app is open. Goes on the main window's content, with the owner's own store.
    public func widgetsForgetOldCameras(of store: CameraStore) -> some View {
        modifier(ForgettingOldCameras(store: store))
    }
}

/// A modifier of its own, because the apps can't be linked in a release build when a
/// public function of this module returns `task(id:)` itself.
private struct ForgettingOldCameras: ViewModifier {
    let store: CameraStore

    func body(content: Content) -> some View {
        content.task(id: store.knownCameraIDs) {
            guard let listed = store.knownCameraIDs else { return }
            repeat {
                await CameraPreviewService.forgetCameras(except: listed)
            } while (try? await Task.sleep(for: .seconds(24 * 60 * 60))) != nil
        }
    }
}
