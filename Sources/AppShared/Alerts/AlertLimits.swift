import Foundation
import ReolinkBaichuan

// `EventNotifier` is one object for every camera, so its limits are kept
// per camera ID and channel. A camera without a hub is always channel 0,
// and so is the first camera on each hub: the channel alone can't tell two
// cameras apart. Neither type reads the clock, so tests pass the time in.
// A negative time since the last alert means the clock was set backward;
// it never holds an alert back.

/// One alert per camera and kind of event every 30 seconds.
struct AlertCooldown {
    static let interval: TimeInterval = 30

    private var lastPassed: [CameraNotificationPreferences.ChannelKey: [BaichuanEvent.Kind: Date]] = [:]

    /// True when the alert may go out, which also starts a new cooldown.
    mutating func consume(
        _ kind: BaichuanEvent.Kind,
        from camera: CameraNotificationPreferences.ChannelKey,
        at now: Date
    ) -> Bool {
        if let last = lastPassed[camera]?[kind],
           (0..<Self.interval).contains(now.timeIntervalSince(last)) {
            return false
        }
        lastPassed[camera, default: [:]][kind] = now
        return true
    }
}

/// Merges the motion event and the AI event a camera sends for the same
/// movement into one relay. The AI event wins, since it says more.
struct MotionRelayMerge {
    /// How long to wait after a motion event before relaying it. Long
    /// enough to catch the AI event that hubs send a beat later, short
    /// enough that the iPhone push isn't noticeably late.
    static let window: TimeInterval = 2.5

    private var lastAIRelayAt: [CameraNotificationPreferences.ChannelKey: Date] = [:]
    private var pendingMotionRelay: [CameraNotificationPreferences.ChannelKey: Task<Void, Never>] = [:]

    /// An AI event is going out: cancel this camera's waiting motion relay.
    mutating func aiRelayed(from camera: CameraNotificationPreferences.ChannelKey, at now: Date) {
        pendingMotionRelay.removeValue(forKey: camera)?.cancel()
        lastAIRelayAt[camera] = now
    }

    /// True when this camera's AI event already covers a motion event at `now`.
    func aiCoversMotion(from camera: CameraNotificationPreferences.ChannelKey, at now: Date) -> Bool {
        guard let last = lastAIRelayAt[camera] else { return false }
        return (0..<Self.window).contains(now.timeIntervalSince(last))
    }

    /// Keep the waiting motion relay so an AI event can cancel it.
    mutating func holdMotion(_ relay: Task<Void, Never>, from camera: CameraNotificationPreferences.ChannelKey) {
        pendingMotionRelay.updateValue(relay, forKey: camera)?.cancel()
    }

    /// The waiting motion relay went out.
    mutating func motionRelayed(from camera: CameraNotificationPreferences.ChannelKey) {
        pendingMotionRelay.removeValue(forKey: camera)
    }
}
