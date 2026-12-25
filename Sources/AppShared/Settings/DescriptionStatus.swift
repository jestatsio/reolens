import Foundation

/// What the app says about AI Descriptions. They work if this device or an
/// always-on Mac can write them.
public struct DescriptionStatus: Equatable, Sendable {
    /// One or a few words for the Settings list.
    public let summary: String
    /// Why it can't work, and what to do about it.
    public let reason: String?
    /// Who writes them, while it's on and works.
    public let writer: String?
    /// What is on can always be turned off.
    public let canChange: Bool

    /// - Parameter describingMac: The name of the Mac that writes for all devices.
    public init(isOn: Bool, here: DescriptionAvailability, describingMac: String?) {
        let problem: (summary: String, reason: String)? = if describingMac != nil {
            nil
        } else {
            switch here {
            case .available: nil
            case .appleIntelligenceOff:
                ("Apple Intelligence is off", "Turn on Apple Intelligence in this device's settings.")
            case .gettingReady:
                ("Getting ready", "Apple Intelligence is still downloading. Try again later.")
            case .notSupported:
                ("Needs Apple Intelligence",
                 "A Mac with Apple Intelligence can write them for all your devices. Turn on Always-on Mac there.")
            }
        }
        summary = problem?.summary ?? (isOn ? "On" : "Off")
        reason = problem?.reason
        writer = isOn && problem == nil ? describingMac.map { "Written by \($0)" } ?? "Written on this device" : nil
        canChange = isOn || problem == nil
    }

    public static func explanation(hasICloud: Bool) -> String {
        hasICloud
            ? "Adds a sentence about what each alert shows, on all your devices."
            : "Adds a sentence about what each alert shows, on this device only because iCloud is off."
    }

    @MainActor
    static var current: DescriptionStatus {
        DescriptionStatus(
            isOn: DescriptionSwitch.shared.isOn, here: OnDeviceModel.availability, describingMac: HubHealth.shared.describingMac)
    }

    static var hasICloud: Bool { FileManager.default.ubiquityIdentityToken != nil }
}
