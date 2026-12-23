import Foundation
import ReolensCore

// What the snapshot-only token sees in place of a device's network address.
// Devices are often named after their address, so dropping `host` isn't enough.

extension CameraResource {
    var withoutAddress: CameraResource {
        CameraResource(
            id: id,
            displayName: containsAddress(displayName, host: host) ? (model ?? kind.rawValue) : displayName,
            kind: kind,
            model: model,
            firmwareVersion: firmwareVersion,
            channelCount: channelCount,
            online: online,
            host: nil
        )
    }
}

extension ChannelResource {
    /// `host` is the owning device's address. A camera that reports no name of
    /// its own uses the device's display name here.
    func withoutAddress(host: String?) -> ChannelResource {
        guard let name, containsAddress(name, host: host) else { return self }
        return ChannelResource(
            id: id,
            name: nil,
            online: online,
            isDualLens: isDualLens,
            isBatteryPowered: isBatteryPowered,
            battery: battery,
            capabilities: capabilities
        )
    }
}

/// True when `text` contains `host` as a whole word, or any IPv4 address (a
/// name can outlive the address it was copied from).
private func containsAddress(_ text: String, host: String?) -> Bool {
    if text.range(of: #"\d{1,3}(\.\d{1,3}){3}"#, options: .regularExpression) != nil { return true }
    guard let host, !host.isEmpty else { return false }
    let wholeWord = "(?<![A-Za-z0-9])\(NSRegularExpression.escapedPattern(for: host))(?![A-Za-z0-9])"
    return text.range(of: wholeWord, options: [.regularExpression, .caseInsensitive]) != nil
}
