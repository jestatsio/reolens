import SwiftUI
import ReolinkAPI
#if os(macOS)
import AppKit
#endif

/// Fullscreen video on Mac, iPhone and iPad.
///
/// Platform differences: the Mac covers the screen with a window of its own,
/// because the app's window can't be relied on to go fullscreen from a sheet.
/// Its close button stays on screen. iPhone and iPad use a cover, and the name
/// and close button hide after a few seconds, because they sit on a small
/// picture. On a folded iPhone they are on the other half, and stay.
extension View {
    /// - Parameter isCovered: Turns true once the video is on screen, and false
    ///   only when it has gone. `isPresented` turns false when it starts to
    ///   close, half a second before its stream ends. Keep the stream behind it
    ///   off for as long as either is true.
    @ViewBuilder
    func fullscreenVideo<Content: View>(
        isPresented: Binding<Bool>, isCovered: Binding<Bool>, @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        #if os(macOS)
        modifier(FullscreenWindowPresenter(isPresented: isPresented, isCovered: isCovered, video: content))
        #else
        fullScreenCover(isPresented: isPresented, onDismiss: { isCovered.wrappedValue = false }) {
            // Not together with `isPresented`: a cover that never came on
            // screen would leave the stream off for good.
            content().onAppear { isCovered.wrappedValue = true }
                // And `onDismiss`: when a sheet waited behind the cover, SwiftUI can leave out either one.
                .onDisappear { isCovered.wrappedValue = false }
        }
        #endif
    }
}

extension EnvironmentValues {
    /// Whether this is in the Mac's fullscreen window. Opening another one from
    /// there would close the window that the request came from, and with it the
    /// new one.
    @Entry var isInFullscreenWindow = false
}

/// One camera over the whole screen, at main stream quality.
struct FullscreenLiveView: View {
    let session: CameraSession
    let channel: ChannelStatus

    #if os(macOS)
    var body: some View { video }
    #else
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsControls = true

    var body: some View {
        video
            // On top of the tile's own tap, not in its place: a tile that is
            // given a tap action takes itself for one in a grid, and never
            // wakes a battery camera.
            .simultaneousGesture(TapGesture().onEnded { showsControls.toggle() })
            .overlay {
                GeometryReader { proxy in
                    let fold = proxy.foldedScreen
                    // Invisible, not gone: Esc on a keyboard still has to close this.
                    // A new one each time, because a button that was invisible lets
                    // taps through to the video for good.
                    controls.opacity(showsControls || fold != nil ? 1 : 0).id(showsControls)
                        .padding(.leading, fold?.isBook == true ? fold?.controls.minX : 0)
                        .padding(.top, fold?.isBook == false ? fold?.controls.minY : 0)
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showsControls)
            .statusBarHidden(!showsControls)
            .persistentSystemOverlays(.hidden)
            .accessibilityAction(.escape) { dismiss() }
            .task(id: showsControls) {
                // VoiceOver can't find a button that has gone.
                guard showsControls, !voiceOver else { return }
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { showsControls = false }
            }
    }

    private var controls: some View {
        HStack {
            Text(channel.title)
                .font(.headline)
                .reolensGlassToast()
            Spacer()
            ExitFullscreenButton { dismiss() }
        }
        .padding(20)
    }
    #endif

    private var video: some View {
        GeometryReader { proxy in
            let size = proxy.foldedScreen?.video.size ?? proxy.size
            LiveTile(session: session, channel: channel, stream: .main)
                .zoomable()
                .frame(width: size.width, height: size.height)
                // Zoomed in, it stays on its half.
                .clipShape(.rect)
        }
        .background(.black)
        .ignoresSafeArea()
    }
}

private struct ExitFullscreenButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Exit fullscreen", systemImage: "xmark")
                .labelStyle(.iconOnly)
                .font(.title3.weight(.semibold))
                .frame(width: 44, height: 44)
                .contentShape(.circle)
                .glassEffect(.regular, in: .circle)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .help("Exit fullscreen (Esc)")
    }
}

// MARK: - Zoom

extension View {
    /// Pinch to zoom up to 4 times, drag to pan, double-tap to reset.
    func zoomable() -> some View { modifier(ZoomableVideo()) }
}

private struct ZoomableVideo: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zoom = VideoZoom()
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag = CGSize.zero

    func body(content: Content) -> some View {
        content
            .scaleEffect(VideoZoom.clamped(zoom.scale * pinch))
            .offset(x: zoom.pan.width + drag.width, y: zoom.pan.height + drag.height)
            // Dragging counts only while zoomed in, so that it still scrolls
            // the screen the rest of the time.
            .gesture(magnify, isEnabled: zoom.scale == 1)
            .gesture(magnify.simultaneously(with: move), isEnabled: zoom.scale > 1)
            // Simultaneous, because the tile's own tap would win.
            .simultaneousGesture(TapGesture(count: 2).onEnded { setZoom(1) })
            .accessibilityZoomAction { action in
                setZoom(action.direction == .zoomIn ? zoom.scale + 1 : zoom.scale - 1)
            }
    }

    private var magnify: some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, pinch, _ in pinch = value.magnification }
            .onEnded { setZoom(zoom.scale * $0.magnification) }
    }

    private var move: some Gesture {
        DragGesture()
            .updating($drag) { value, drag, _ in drag = value.translation }
            .onEnded { zoom.move(by: $0.translation) }
    }

    private func setZoom(_ new: CGFloat) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { zoom.scale(to: new) }
    }
}

/// How far the video is zoomed in and moved, apart from the view so it can be
/// tested.
struct VideoZoom: Equatable {
    private(set) var scale: CGFloat = 1
    private(set) var pan = CGSize.zero

    mutating func scale(to new: CGFloat) {
        scale = Self.clamped(new)
        if scale == 1 { pan = .zero }
    }

    /// Does nothing at 1x. A pinch that also moves sideways can end before its
    /// drag does, and the whole picture would stay off center.
    mutating func move(by translation: CGSize) {
        guard scale > 1 else { return }
        pan.width += translation.width
        pan.height += translation.height
    }

    static func clamped(_ scale: CGFloat) -> CGFloat { min(4, max(1, scale)) }
}

// MARK: - The Mac's fullscreen window

#if os(macOS)
private struct FullscreenWindowPresenter<Video: View>: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var isCovered: Bool
    let video: () -> Video

    /// The window is outside this view tree, so the store has to be passed on.
    @Environment(CameraStore.self) private var store
    @State private var window: FullscreenWindow?

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { _, isPresented in
                isPresented ? open() : close()
            }
            // Another camera was chosen, or the window closed.
            .onDisappear {
                close()
                isPresented = false
            }
    }

    private func open() {
        window = FullscreenWindow.open(
            video()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .overlay(alignment: .topTrailing) {
                    ExitFullscreenButton { isPresented = false }.padding(20)
                }
                .environment(store)
                .environment(\.isInFullscreenWindow, true),
            onReplace: { isPresented = false }
        )
        isCovered = window != nil
    }

    private func close() {
        window?.finish()
        window = nil
        isCovered = false
    }
}

/// Covers one screen, over the menu bar and the Dock.
final class FullscreenWindow: NSWindow {
    /// One at a time: two would each restore the other's menu bar setting.
    private static weak var current: FullscreenWindow?

    private var previousOptions: NSApplication.PresentationOptions = []
    private var onReplace: () -> Void = {}

    /// A borderless window refuses the keyboard unless it says otherwise, and
    /// Esc has to work.
    override var canBecomeKey: Bool { true }

    static func open(_ content: some View, onReplace: @escaping () -> Void) -> FullscreenWindow? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        current?.onReplace()
        current?.finish()

        let window = FullscreenWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentViewController = NSHostingController(rootView: content)
        window.isReleasedWhenClosed = false
        window.level = .mainMenu + 1
        window.collectionBehavior = [.fullScreenAuxiliary, .stationary, .canJoinAllSpaces]
        window.backgroundColor = .black
        // The grid's text and buttons, on black.
        window.appearance = NSAppearance(named: .darkAqua)
        window.hasShadow = false
        window.onReplace = onReplace
        window.previousOptions = NSApp.presentationOptions
        NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
        // After the content, which would size the window to itself.
        window.setFrame(screen.frame, display: true)
        window.makeKeyAndOrderFront(nil)
        current = window
        return window
    }

    func finish() {
        guard isVisible || contentViewController != nil else { return }
        NSApp.presentationOptions = previousOptions
        orderOut(nil)
        contentViewController = nil
    }
}
#endif
