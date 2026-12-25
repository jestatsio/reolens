import Foundation

/// The steps of the wizard after Welcome.
enum SetupStep: Hashable {
    /// The cameras came from iCloud, without their passwords.
    case passwords
    case find
    case live(UUID)
    case alerts, alwaysOnMac, sharing, away

    /// What decides which steps there are.
    struct Facts: Equatable {
        /// Cameras and hubs with a password here.
        var ready = 0
        var needPassword = 0
        /// False if it's done already, or can't work here.
        var offersMac = true
        var offersSharing = true
    }

    static func first(_ facts: Facts, progress: FirstScreen.Progress) -> SetupStep {
        if facts.needPassword > 0 { return .passwords }
        // It was closed in the middle, after a camera was added.
        return progress == .started && facts.ready > 0 ? .alerts : .find
    }

    /// Nil when setup is done.
    func next(_ facts: Facts) -> SetupStep? {
        switch self {
        case .passwords, .find, .live:
            // Without a camera, the other steps have nothing to act on.
            facts.ready > 0 ? .alerts : nil
        case .alerts:
            facts.offersMac ? .alwaysOnMac : Self.alwaysOnMac.next(facts)
        case .alwaysOnMac:
            facts.offersSharing ? .sharing : .away
        case .sharing: .away
        case .away: nil
        }
    }
}

/// Whether a camera works. Signing in isn't enough: only its video is.
enum SignInProof: Equatable {
    case connecting, waitingForVideo, live
    /// A hub without a camera that is on.
    case nothingOnline
    case failed(String)

    static func of(_ status: ConnectionStatus, online: Int, isPlaying: Bool) -> SignInProof {
        switch status {
        case .error(let message): .failed(message)
        case .disconnected, .connecting: .connecting
        case .connected: online == 0 ? .nothingOnline : isPlaying ? .live : .waitingForVideo
        }
    }
}
