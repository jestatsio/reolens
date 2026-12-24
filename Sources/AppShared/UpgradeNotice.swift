import SwiftUI

/// The one-time notice, shipped only on the 0.10 line, that 0.11 needs
/// the 27 releases.
public enum UpgradeNotice {
    enum Device: CaseIterable { case iPhone, iPad, appleSiliconMac, intelMac }

    static let seenKey = "com.reolens.upgradeNotice27.seen"

    static func shouldShow(osMajorVersion: Int, alreadySeen: Bool) -> Bool {
        osMajorVersion < 27 && !alreadySeen
    }

    static func title(for device: Device) -> String {
        switch device {
        case .iPhone: "The next Reolens needs iOS 27"
        case .iPad: "The next Reolens needs iPadOS 27"
        case .appleSiliconMac, .intelMac: "The next Reolens needs macOS 27"
        }
    }

    static func message(for device: Device) -> String {
        let advice = switch device {
        case .iPhone:
            "Update in Settings > General > Software Update. Every iPhone that runs iOS 26 can."
        case .iPad:
            "Update in Settings > General > Software Update. These models can't: iPad (8th generation), iPad Air (3rd generation), iPad mini (5th generation), iPad Pro 11-inch (1st generation) and iPad Pro 12.9-inch (3rd generation)."
        case .appleSiliconMac:
            "Update in System Settings > General > Software Update."
        case .intelMac:
            "This Mac has an Intel processor and can't run macOS 27, so this is its last version of Reolens."
        }
        return advice + " This version stops opening about 90 days after its release."
    }

    @MainActor
    static var currentDevice: Device {
        #if os(macOS)
        #if arch(x86_64)
        .intelMac
        #else
        .appleSiliconMac
        #endif
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone
        #endif
    }
}

private struct UpgradeNoticeModifier: ViewModifier {
    @AppStorage(UpgradeNotice.seenKey) private var seen = false

    func body(content: Content) -> some View {
        let device = UpgradeNotice.currentDevice
        content.alert(
            UpgradeNotice.title(for: device),
            isPresented: .constant(UpgradeNotice.shouldShow(
                osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                alreadySeen: seen
            ))
        ) {
            Button("OK", role: .cancel) { seen = true }
        } message: {
            Text(UpgradeNotice.message(for: device))
        }
    }
}

extension View {
    public func upgradeNotice() -> some View {
        modifier(UpgradeNoticeModifier())
    }
}
