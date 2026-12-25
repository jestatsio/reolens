import SwiftUI
import ReolinkAPI
#if os(iOS)
import UIKit
#endif

/// One entry of the Settings list, in the order it is shown.
public enum SettingsGroup: String, CaseIterable, Identifiable, Sendable {
    case cameras, alerts, alwaysOnMac, aiDescriptions, viewing, passwords, advanced, about

    /// How iPhone and iPad put them together: what watches, how it looks, the rest.
    static let sections: [[SettingsGroup]] = [[.cameras, .alerts, .alwaysOnMac, .aiDescriptions], [.viewing, .passwords], [.advanced, .about]]

    public var id: Self { self }

    var title: String {
        switch self {
        case .cameras: "Cameras"
        case .alerts: "Alerts"
        case .alwaysOnMac: "Always-on Mac"
        case .aiDescriptions: "AI Descriptions"
        case .viewing: "Viewing"
        case .passwords: "iCloud & Passwords"
        case .advanced: "Advanced"
        case .about: "About"
        }
    }

    /// Whether the search in Settings finds this group: by its name, or by what is in it.
    func matches(search: String) -> Bool {
        let words = search.split(whereSeparator: \.isWhitespace)
        return words.allSatisfy { word in ([title] + contents).contains { $0.matches(search: String(word)) } }
    }

    /// The names of the settings in this group, and other words people look for.
    private var contents: [String] {
        switch self {
        case .cameras: ["Name", "Rename", "Reconnect", "Password", "Picture", "Date and Time", "Badges", "Privacy Zones",
                        "Recording Schedule", "Detection Schedule", "Firmware", "Battery", "Hub"]
        case .alerts: ["Notifications", "Mute", "Event Types", "People", "Vehicles", "Animals", "Motion", "Daily Summary", "Digest"]
        case .alwaysOnMac: ["Menu Bar", "Login", "Hub", "Background", "Alerts"]
        case .aiDescriptions: ["Apple Intelligence", "Beta", "Sentences"]
        case .viewing: ["Live Previews", "Show Camera Names", "Playback Quality", "Recordings", "Cellular"]
        case .passwords: ["Share camera passwords", "Keychain", "Apple TV", "Sync", "Camera List"]
        case .advanced: ["Developer Mode", "Diagnostics", "Local API"]
        case .about: ["Version", "What's New", "Setup", "Demo"]
        }
    }

    var systemImage: String {
        switch self {
        case .cameras: "video"
        case .alerts: "bell"
        case .alwaysOnMac: "macmini"
        case .aiDescriptions: "sparkles"
        case .viewing: "play.rectangle"
        case .passwords: "key.icloud"
        case .advanced: "wrench.and.screwdriver"
        case .about: "info.circle"
        }
    }

    var color: Color {
        switch self {
        case .cameras: .blue
        case .alerts: .red
        case .alwaysOnMac: .green
        case .aiDescriptions: .purple
        case .viewing: .orange
        case .passwords: .indigo
        case .advanced, .about: .gray
        }
    }
}

/// What a group says about itself in the list.
struct GroupStatus: Equatable {
    let text: String
    let needsAttention: Bool

    init(_ text: String, needsAttention: Bool = false) {
        self.text = text
        self.needsAttention = needsAttention
    }
}

/// One switch that stands for several settings.
enum SetupState: Equatable {
    case off, partial, on

    init(_ parts: [Bool]) {
        self = !parts.contains(true) ? .off : parts.contains(false) ? .partial : .on
    }
}

/// Whether alerts and passwords can go to the user's private iCloud database.
enum ICloudState: Equatable {
    case ready, unavailable, accountChanged

    init(canUseCloudKit: Bool, decision: CloudKitAccountIdentityGuard.Decision) {
        guard canUseCloudKit else { self = .unavailable; return }
        switch decision {
        case .allow, .enrollAndAllow: self = .ready
        case .accountChanged: self = .accountChanged
        case .unavailable: self = .unavailable
        }
    }

    static var current: ICloudState {
        ICloudState(
            canUseCloudKit: CloudKitAvailability.canUseCloudKit(containerID: "iCloud.com.reolens.Reolens"),
            decision: CloudKitAccountIdentityGuard.decide()
        )
    }
}

/// Whether a camera or hub can be reached, and how many of its cameras.
enum CameraReach: Equatable {
    case needsPassword, connecting, failed
    /// Nothing has asked for it yet. A battery camera may be asleep.
    case notConnected
    case connected(online: Int, of: Int)

    /// - Parameters:
    ///   - status: Nil without a session, which means without a password.
    ///   - channels: Only the live ones. A hub also lists its empty places.
    init(status: ConnectionStatus?, channels: [ChannelStatus]) {
        switch status {
        case nil: self = .needsPassword
        case .disconnected: self = .notConnected
        case .connecting: self = .connecting
        case .error: self = .failed
        case .connected:
            // A sleeping battery camera wakes up when it's needed.
            let online = channels.count { $0.isOnline || $0.isAsleep }
            self = channels.isEmpty ? .connected(online: 1, of: 1) : .connected(online: online, of: channels.count)
        }
    }
}

extension CameraReach {
    /// How many cameras can't be reached. One that is still connecting doesn't count.
    var offlineCount: Int {
        switch self {
        case .needsPassword, .connecting, .notConnected: 0
        case .failed: 1
        case .connected(let online, let count): count - online
        }
    }

    var onlineCount: Int {
        if case .connected(let online, _) = self { online } else { 0 }
    }

    var text: String {
        switch self {
        case .needsPassword: "Needs a password"
        case .connecting: "Connecting"
        case .notConnected: "Not connected"
        case .failed: "Offline"
        case .connected(let online, let count):
            count > 1 ? "\(online) of \(count) online" : online == 1 ? "Online" : "Offline"
        }
    }
}

extension CameraStore {
    func reach(of id: UUID) -> CameraReach {
        let session = session(for: id)
        return CameraReach(status: session?.status, channels: session?.liveChannels ?? [])
    }

    /// Whether no camera can send an alert. Each of a hub's cameras has its own switch.
    var allCamerasMuted: Bool {
        !cameras.isEmpty && cameras.allSatisfy { entry in
            Self.isMuted(entry.id, channels: session(for: entry.id)?.liveChannels.map(\.channel) ?? [])
        }
    }

    static func isMuted(
        _ id: UUID, channels: [Int], preferences: CameraNotificationPreferences = .shared
    ) -> Bool {
        guard !channels.isEmpty else { return !preferences.isNotificationsEnabled(for: id) }
        return channels.allSatisfy { !preferences.isNotificationsEnabled(for: id, channel: $0) }
    }
}

extension View {
    /// Runs when the view appears and each time the app comes to the front.
    func onActive(_ action: @escaping () -> Void) -> some View {
        #if os(iOS)
        let becameActive = UIApplication.didBecomeActiveNotification
        #else
        let becameActive = NSApplication.didBecomeActiveNotification
        #endif
        return onAppear(perform: action)
            .onReceive(NotificationCenter.default.publisher(for: becameActive)) { _ in action() }
    }
}
