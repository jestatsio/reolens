#if os(macOS)
import AppKit
import SwiftUI
import ServiceManagement
import AppShared
import os

/// Singleton that owns the macOS menu-bar status item, the popover that
/// surfaces recent motion events, and the `SMAppService` login-item
/// registration. New in 0.4.0.
///
/// The icon and the login item are two parts of Settings > Always-on Mac
/// (`AlwaysOnMacSwitch`):
///
/// - Closing the main window does NOT terminate the app
///   (`applicationShouldTerminateAfterLastWindowClosed` returns false).
/// - A menu-bar icon shows the latest alerts of every camera. A click opens one.
/// - "Open Reolens" in the popover shows the window again. Quit is its own row,
///   so that users can still end the app when the window is gone.
///
/// The status item is created lazily — instantiating it without the
/// user opting in adds a permanent menu-bar icon on every launch,
/// which is exactly the kind of "silent install" AGENTS.md §5 forbids.
@MainActor
final class MenuBarController {
    static let shared = MenuBarController()

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private let log = Logger(subsystem: "com.reolens.Reolens", category: "MenuBar")

    private init() {}

    /// Menu-bar-tinted Reolens logo. Drawn at runtime as a monochrome
    /// silhouette (lens ring + offset pupil, echoing the app icon's
    /// camera-eye motif) and marked as a template image so macOS
    /// renders it in the menu bar's text color regardless of light /
    /// dark / graphite / accent appearance.
    ///
    /// Drawing here instead of shipping a PNG keeps the menu-bar icon
    /// crisp at every retina factor and avoids carrying an extra
    /// asset just for this 18×18 use.
    private static let menuBarIcon: NSImage = {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let outer = rect.insetBy(dx: 1.5, dy: 1.5)
            let lineWidth: CGFloat = 1.6
            // Outer lens ring.
            NSColor.black.setStroke()
            let ring = NSBezierPath(ovalIn: outer)
            ring.lineWidth = lineWidth
            ring.stroke()
            // Inner iris ring — slightly thinner, gives the icon depth
            // and reads as "lens" rather than a plain circle.
            let irisInset: CGFloat = outer.width * 0.18
            let iris = NSBezierPath(ovalIn: outer.insetBy(dx: irisInset, dy: irisInset))
            iris.lineWidth = 1.0
            iris.stroke()
            // Solid pupil, offset slightly up-and-right like the app
            // icon's catchlight — reads as the same logo at 18pt.
            let pupilSize = outer.width * 0.32
            let pupilRect = NSRect(
                x: outer.midX - pupilSize / 2 + 0.5,
                y: outer.midY - pupilSize / 2 + 0.5,
                width: pupilSize,
                height: pupilSize
            )
            NSColor.black.setFill()
            NSBezierPath(ovalIn: pupilRect).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Reolens"
        return image
    }()

    /// Read the persisted flag and install or remove the status item
    /// accordingly. Called on launch.
    func syncFromDefaults(store: CameraStore) {
        let enabled = UserDefaults.standard.bool(forKey: AlwaysOnMacSwitch.menuBarModeKey)
        if enabled {
            install(store: store)
        } else {
            uninstall()
        }
    }

    func install(store: CameraStore) {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            // Reolens-logo template image — macOS auto-tints template
            // images to match the menu bar's appearance (light/dark,
            // graphite/accent), so a single drawn silhouette renders
            // correctly in every menu-bar style.
            button.image = Self.menuBarIcon
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentSize = NSSize(width: 320, height: 360)
        popover.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(store: store, onOpenApp: { [weak self] in
                self?.showMainWindow()
            }, onQuit: {
                NSApp.terminate(nil)
            })
            .environment(store)
        )
        self.statusItem = item
        self.popover = popover
        log.info("Menu-bar item installed")
    }

    func uninstall() {
        guard let item = statusItem else { return }
        NSStatusBar.system.removeStatusItem(item)
        statusItem = nil
        popover = nil
        log.info("Menu-bar item removed")
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let popover, let button = statusItem?.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            // Activate so the popover gets keyboard focus and clicks
            // outside dismiss it (NSPopover transient behavior misses
            // clicks across spaces without this).
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func showMainWindow() {
        popover?.performClose(nil)
        NSApp.activate(ignoringOtherApps: true)
        if let window = MainWindow.all.allObjects.first(where: { $0.isVisible || $0.isMiniaturized }) {
            window.makeKeyAndOrderFront(nil)
            return
        }
        // Fall through: ask AppKit to open a new window via the standard
        // "new" responder chain action. SwiftUI's WindowGroup wires this
        // up automatically.
        NSApp.sendAction(#selector(NSApplication.newWindowForTab(_:)), to: nil, from: nil)
    }

    /// Saves the setting, and shows or removes the icon.
    func setMenuBarMode(_ on: Bool, store: CameraStore) {
        UserDefaults.standard.set(on, forKey: AlwaysOnMacSwitch.menuBarModeKey)
        syncFromDefaults(store: store)
    }

    // MARK: - Start at login

    var loginItem: AlwaysOnMacSwitch.LoginItem {
        switch SMAppService.mainApp.status {
        case .enabled: .on
        case .requiresApproval: .needsApproval
        default: .off
        }
    }

    /// Throws only if the item isn't as asked afterwards.
    func setLoginItem(_ on: Bool) throws {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            log.error("Login item change failed: \(error.localizedDescription, privacy: .public)")
            if (loginItem != .off) != on { throw error }
        }
    }
}

private struct MenuBarPopoverView: View {
    let store: CameraStore
    let onOpenApp: () -> Void
    let onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Reolens")
                .font(.headline)
                .padding(.horizontal, 14)
                .padding(.top, 12)
            Text("Latest alerts from all cameras")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            // 0.7.0 — when this Mac is the always-on Hub, give the user
            // the confidence signal where they expect it: the menu bar.
            if AppPreferences.runAsHubIsOn {
                Label {
                    Text("This Mac is always on")
                } icon: {
                    // Green text would be too pale on a light background.
                    Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(.green)
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }
            Divider()
            RecentAlertsList(store: store, showApp: onOpenApp)
            Divider()
            HStack(spacing: 8) {
                Button("Open Reolens") { onOpenApp() }
                    .buttonStyle(.borderedProminent)
                Spacer()
                Button("Quit") { onQuit() }
                    .keyboardShortcut("q", modifiers: .command)
            }
            .padding(12)
        }
    }
}
#endif

/// Put behind the main screen, it lets the menu bar find the window. The title
/// can't tell: it is the name of the camera on screen.
struct MainWindow: NSViewRepresentable {
    static let all = NSHashTable<NSWindow>.weakObjects()

    func makeNSView(context: Context) -> NSView { Marker() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Marker: NSView {
        override func viewDidMoveToWindow() {
            if let window { MainWindow.all.add(window) }
        }
    }
}
