import Foundation
import Observation

/// Decides what the main window shows: the wizard, What's New, the demo or the
/// app itself.
///
/// It decides once per launch. After that, nothing pops up by itself.
@MainActor
@Observable
public final class AppHome {
    /// The user's own cameras.
    public let store: CameraStore
    /// Set while the demo is open. Leaving throws it away.
    public private(set) var demo: CameraStore?
    /// The cameras on screen.
    public var current: CameraStore { demo ?? store }

    /// Whether the app's screens are there, with the user's cameras or the demo's.
    public var showsScreens: Bool { demo != nil || screen == .app }

    private(set) var screen = FirstScreen.app
    /// The steps after Welcome. Empty while Welcome is on screen.
    var setupPath: [SetupStep] = []
    /// The camera the wizard added since it was opened.
    private(set) var justAdded: CameraEntry.ID?
    /// Nil when the demo can't be offered, because its footage is missing.
    let sample: SampleCamera?

    /// Shows the main window. Only the Mac app sets it.
    @ObservationIgnored
    public var showMainWindow: @MainActor () -> Void = {}

    @ObservationIgnored
    private let defaults: UserDefaults
    @ObservationIgnored
    private var hasDecided = false
    /// Nobody asked for the wizard: it is there because this device looked new.
    @ObservationIgnored
    private var openedByItself = false

    static let progressKey = "com.reolens.setupProgress"
    static let whatsNewSeenKey = "com.reolens.whatsNewSeen"
    /// The version that What's New is about. The next one changes this.
    private static let whatsNewVersion = "0.11"

    private var progress: FirstScreen.Progress {
        get { defaults.string(forKey: Self.progressKey).flatMap(FirstScreen.Progress.init) ?? .never }
        set { defaults.set(newValue.rawValue, forKey: Self.progressKey) }
    }

    public init(store: CameraStore, footage: URL?, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        sample = SampleCamera(footage: footage)
    }

    /// Call it at launch, when the app becomes active, and when the camera list changes.
    public func refresh() {
        guard demo == nil else { return }
        guard hasDecided else {
            guard let hasPassword = store.hasAnyPassword else { return }
            hasDecided = true
            screen = .choose(
                hasPassword: hasPassword, progress: progress,
                whatsNewSeen: defaults.string(forKey: Self.whatsNewSeenKey) == Self.whatsNewVersion)
            openedByItself = screen == .setup
            return
        }
        // iCloud brought the cameras and passwords late. This is a new device, not
        // an update, so it has seen What's New.
        if screen == .setup, openedByItself, setupPath.isEmpty, progress == .never,
           store.hasAnyPassword == true {
            closeWhatsNew()
        }
    }

    /// Opens what a notification, Shortcut or Handoff asks for. It is in the app,
    /// so the rest closes. The wizard and What's New come back at the next launch.
    public func followRequest() {
        guard store.applyPendingIntentFocus() else { return }
        hasDecided = true
        demo = nil
        show(.app)
    }

    // MARK: - Wizard

    func facts(offersMac: Bool = true, offersSharing: Bool = true) -> SetupStep.Facts {
        let ready = store.cameras.count { store.session(for: $0.id) != nil }
        return SetupStep.Facts(
            ready: ready, needPassword: store.cameras.count - ready, offersMac: offersMac, offersSharing: offersSharing)
    }

    /// From Welcome to the first step.
    func begin(_ facts: SetupStep.Facts) {
        if let justAdded, store.cameras.contains(where: { $0.id == justAdded }) {
            // Back from its video, which may not have come yet.
            setupPath = [.live(justAdded)]
        } else {
            setupPath = [.first(facts, progress: progress)]
        }
        // After Run Setup Again, it must not come back at the next launch.
        if progress == .never { progress = .started }
    }

    /// To the step after `step`, or out of the wizard after the last one.
    func goOn(from step: SetupStep, _ facts: SetupStep.Facts) {
        if let next = step.next(facts) {
            setupPath.append(next)
        } else {
            finishSetup()
        }
    }

    /// Shows its video. The form behind it is finished, so Back goes to Welcome.
    func added(_ id: CameraEntry.ID) {
        justAdded = id
        setupPath = [.live(id)]
    }

    /// At the end, or skipped.
    func finishSetup() { closeWhatsNew() }

    /// Who gets here has cameras or skipped, so setup is finished, too. Without
    /// that, Run Setup Again after an update would come back at every launch.
    func closeWhatsNew() {
        progress = .finished
        defaults.set(Self.whatsNewVersion, forKey: Self.whatsNewSeenKey)
        show(.app)
    }

    public func runSetupAgain() {
        hasDecided = true
        openedByItself = false
        demo = nil
        show(.setup)
    }

    private func show(_ screen: FirstScreen) {
        self.screen = screen
        setupPath = []
        justAdded = nil
    }

    // MARK: - Demo

    func openDemo() async {
        // A new one, because its recordings count back from the time it opens.
        guard demo == nil, let sample = SampleCamera(footage: sample?.footage) else { return }
        let store = await DemoHome.makeStore(sample)
        // A notification may have opened the app meanwhile, or a second click the demo.
        guard demo == nil, screen == .setup else { return }
        demo = store
    }

    /// Back to Welcome, or right on to the first step.
    func leaveDemo(toSetUp: Bool = false) {
        guard demo != nil else { return }
        demo = nil
        show(.setup)
        if toSetUp {
            begin(facts())
        } else {
            refresh()
        }
    }
}
