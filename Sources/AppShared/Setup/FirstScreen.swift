/// What the main window opens with. One choice, so that the wizard and What's
/// New can't both appear.
enum FirstScreen {
    case app, setup, whatsNew

    /// How far the wizard got on this device. Saved, so keep the names.
    enum Progress: String {
        case never
        /// Also after the app was closed in the middle. The wizard comes back then,
        /// or a new user would never be asked about alerts.
        case started
        /// To the end, or skipped.
        case finished
    }

    /// - Parameter hasPassword: Whether any camera has a password on this device.
    ///   Nil when that can't be told right now.
    static func choose(hasPassword: Bool?, progress: Progress, whatsNewSeen: Bool) -> FirstScreen {
        guard let hasPassword else { return .app }
        return switch progress {
        case .started: .setup
        case .never where !hasPassword: .setup
        case .never, .finished: hasPassword && !whatsNewSeen ? .whatsNew : .app
        }
    }
}
