import Foundation
import Observation

/// One switch for the four things that make a Mac always on. It reads the settings
/// that the four old switches saved, and changes them only when the user presses it.
/// An update or a launch never turns anything on or off.
///
/// Only the Mac app makes one. It passes in what only a Mac can do.
@MainActor
@Observable
public final class AlwaysOnMacSwitch {
    /// What the switch turns on, in the order it's explained.
    public enum Part: CaseIterable, Sendable {
        case watch, relay, menuBar, login

        var title: String {
            switch self {
            case .watch: "watch your cameras"
            case .relay: "send alerts to your other devices"
            case .menuBar: "stay in the menu bar"
            case .login: "start at login"
            }
        }
    }

    /// What the system says about starting Reolens at login.
    public enum LoginItem: Sendable {
        case off, needsApproval, on
    }

    /// What the Mac app does for the switch.
    public struct Actions {
        let watchAndRelay: @MainActor (Bool) -> Void
        let menuBar: @MainActor (Bool) -> Void
        let loginItem: @MainActor () -> LoginItem
        let setLoginItem: @MainActor (Bool) throws -> Void

        /// - Parameters:
        ///   - watchAndRelay: Saves both settings, and starts or stops watching.
        ///   - menuBar: Saves the setting, and shows or removes the icon.
        ///   - setLoginItem: Throws if the item isn't as asked afterwards.
        public init(
            watchAndRelay: @escaping @MainActor (Bool) -> Void,
            menuBar: @escaping @MainActor (Bool) -> Void,
            loginItem: @escaping @MainActor () -> LoginItem,
            setLoginItem: @escaping @MainActor (Bool) throws -> Void
        ) {
            self.watchAndRelay = watchAndRelay
            self.menuBar = menuBar
            self.loginItem = loginItem
            self.setLoginItem = setLoginItem
        }
    }

    /// Where 0.10 saved "Run in the menu bar when closed".
    nonisolated public static let menuBarModeKey = "com.reolens.menuBarMode"

    /// The parts that aren't on.
    private(set) var missing: [Part] = []
    private(set) var loginItem = LoginItem.off
    /// The system refused the last change of the login item.
    private(set) var loginRefused = false

    private let actions: Actions
    private let defaults: UserDefaults

    public init(actions: Actions, defaults: UserDefaults = .standard) {
        self.actions = actions
        self.defaults = defaults
        refresh()
    }

    var setup: SetupState { SetupState(Part.allCases.map { !missing.contains($0) }) }

    /// Reads everything again. The user can change the login item in System Settings.
    func refresh() {
        let now = actions.loginItem()
        // The user changed it, so an earlier refusal says nothing about it any more.
        if now != loginItem { loginRefused = false }
        loginItem = now
        missing = Part.allCases.filter { part in
            switch part {
            case .watch: !defaults.bool(forKey: AppPreferences.runAsHubKey)
            case .relay: !defaults.bool(forKey: MotionEventRelaySettings.publisherEnabledKey)
            case .menuBar: !defaults.bool(forKey: Self.menuBarModeKey)
            // One that waits for approval counts: the user did their part.
            case .login: loginItem == .off
            }
        }
    }

    /// Turns on what is missing, or turns everything off.
    func set(_ on: Bool) {
        refresh()
        var refused = false
        if !on || missing.contains(.watch) || missing.contains(.relay) { actions.watchAndRelay(on) }
        if !on || missing.contains(.menuBar) { actions.menuBar(on) }
        if on == (loginItem == .off) {
            do {
                try actions.setLoginItem(on)
            } catch {
                refused = true
            }
        }
        refresh()
        loginRefused = refused
    }
}
