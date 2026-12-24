import Foundation

/// What the camera screen shows, apart from the view so it can be tested.
enum CameraScreen: Equatable {
    case connecting, failed(String), grid, channel(Int)

    /// A failure comes first, also with channels from an earlier connection:
    /// their video would only stall.
    static func resolve(
        status: ConnectionStatus, stage: ConnectionStage, channels: [Int], focused: Int?
    ) -> CameraScreen {
        if case .error(let message) = status {
            if case .failed(let reason) = stage { return .failed(reason) }
            return .failed(message)
        }
        if let focused, channels.contains(focused) { return .channel(focused) }
        if channels.count > 1 { return .grid }
        return channels.first.map(CameraScreen.channel) ?? .connecting
    }
}
