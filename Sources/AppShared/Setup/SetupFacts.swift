extension SetupStep.Facts {
    /// Leaves out what is done already and what can't work here.
    /// - Parameter mac: This Mac's own switch, nil on iPhone and iPad.
    mutating func offer(mac: SetupState?, hub: HubAvailability, iCloud: ICloudState, sharing: SetupState) {
        if let mac {
            // Without iCloud, it still shows alerts on this Mac.
            offersMac = mac != .on
        } else if case .online = hub {
            offersMac = false
        } else {
            offersMac = iCloud == .ready
        }
        offersSharing = iCloud == .ready && sharing != .on
    }
}

extension AppHome {
    /// The facts as they are right now, for the steps after the first camera.
    func facts(alwaysOn: AlwaysOnMacSwitch?) -> SetupStep.Facts {
        alwaysOn?.refresh()
        var facts = facts()
        facts.offer(
            mac: alwaysOn?.setup, hub: HubHealth.shared.state, iCloud: .current, sharing: PasswordSharing.setup())
        return facts
    }
}
