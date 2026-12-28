import SwiftUI
import ReolinkAPI
#if os(macOS)
import AppKit
#endif

/// Fullscreen video on Mac, iPhone and iPad.
///
/// Platform differences: the Mac covers the screen with a window of its own,
/// because the app's window can't be relied on to go fullscreen from a sheet.
/// Its close button and the pointer hide after a few seconds without a move, and
/// come back with the next one. iPhone and iPad use a cover, and the name and
/// close button hide after a few seconds, until a tap. On a folded iPhone they are
/// on the other half, and stay.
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
    /// Pinch to zoom up to 4 times and drag to pan, as far as the picture's edges. A
    /// double-tap zooms in on that spot, and back out.
    func zoomable() -> some View { modifier(ZoomableVideo()) }
}

/// Width by height of the picture as shown, from `LiveTile`. Nil until there is one.
struct PictureRatioKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = value ?? nextValue() }
}

private struct ZoomableVideo: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var zoom = VideoZoom()
    @State private var size = CGSize.zero
    @State private var ratio: CGFloat?
    @GestureState private var pinch: CGFloat = 1
    @GestureState private var drag = CGSize.zero

    func body(content: Content) -> some View {
        let shown = zoom.during(pinch: pinch, drag: drag, in: space)
        content
            .scaleEffect(shown.scale)
            .offset(shown.pan)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onPreferenceChange(PictureRatioKey.self) { [$ratio] in $ratio.wrappedValue = $0 }
            // A turned iPhone or a rotated picture has other edges.
            .onChange(of: space) { zoom.scale(to: zoom.scale, in: space) }
            // Dragging counts only while zoomed in, so that it still scrolls
            // the screen the rest of the time.
            .gesture(magnify, isEnabled: zoom.scale == 1)
            .gesture(magnify.simultaneously(with: move), isEnabled: zoom.scale > 1)
            // Simultaneous, because the tile's own tap would win.
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { tap in
                setZoom(zoom.scale > 1 ? 1 : VideoZoom.tapScale, at: tap.location)
            })
            .accessibilityZoomAction { action in
                setZoom(action.direction == .zoomIn ? zoom.scale + 1 : zoom.scale - 1)
            }
    }

    private var space: VideoZoom.Space { .init(size: size, ratio: ratio) }

    private var magnify: some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, pinch, _ in pinch = value.magnification }
            .onEnded { setZoom(zoom.scale * $0.magnification) }
    }

    private var move: some Gesture {
        DragGesture()
            .updating($drag) { value, drag, _ in drag = value.translation }
            .onEnded { zoom.move(by: $0.translation, in: space) }
    }

    private func setZoom(_ new: CGFloat, at spot: CGPoint? = nil) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { zoom.scale(to: new, at: spot, in: space) }
    }
}

/// How far the video is zoomed in and moved, apart from the view so it can be
/// tested.
struct VideoZoom: Equatable {
    /// Where the video is shown.
    struct Space: Equatable {
        var size: CGSize
        /// Width by height of the picture. Without one, it counts as filling the space.
        var ratio: CGFloat?

        /// How far the picture can move to each side before an edge of it comes into view.
        func limit(at scale: CGFloat) -> CGSize {
            var picture = size
            if let ratio, ratio > 0 {
                picture.width = min(size.width, size.height * ratio)
                picture.height = min(size.height, size.width / ratio)
            }
            return CGSize(width: max(0, picture.width * scale - size.width) / 2,
                          height: max(0, picture.height * scale - size.height) / 2)
        }
    }

    static let tapScale: CGFloat = 2.5

    private(set) var scale: CGFloat = 1
    private(set) var pan = CGSize.zero

    /// - Parameter spot: What is there stays there. The middle, unless given.
    mutating func scale(to new: CGFloat, at spot: CGPoint? = nil, in space: Space) {
        let old = scale
        scale = min(4, max(1, new))
        let x = (spot?.x ?? space.size.width / 2) - space.size.width / 2
        let y = (spot?.y ?? space.size.height / 2) - space.size.height / 2
        pan.width = x - (x - pan.width) / old * scale
        pan.height = y - (y - pan.height) / old * scale
        keepInside(space)
    }

    mutating func move(by translation: CGSize, in space: Space) {
        pan.width += translation.width
        pan.height += translation.height
        keepInside(space)
    }

    /// What to show while fingers are on it.
    func during(pinch: CGFloat, drag: CGSize, in space: Space) -> VideoZoom {
        var zoom = self
        if pinch != 1 { zoom.scale(to: scale * pinch, in: space) }
        if drag != .zero { zoom.move(by: drag, in: space) }
        return zoom
    }

    /// At 1x this is the middle. A pinch that also moves sideways can end before its
    /// drag does, and the whole picture would stay off center.
    private mutating func keepInside(_ space: Space) {
        let limit = space.limit(at: scale)
        pan.width = min(limit.width, max(-limit.width, pan.width))
        pan.height = min(limit.height, max(-limit.height, pan.height))
    }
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
            FullscreenWindowContent(video: video) { isPresented = false }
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

/// The video, with a close button that is there while the pointer moves.
private struct FullscreenWindowContent<Video: View>: View {
    @ViewBuilder let video: () -> Video
    let close: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @State private var fade = ControlsFade()
    /// The last place of the pointer. Without a move, a new frame under it isn't a use.
    @State private var pointer: CGPoint?

    var body: some View {
        // They can't find a button that has gone.
        let keepsButton = voiceOver || switchControl
        video()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .overlay(alignment: .topTrailing) {
                ExitFullscreenButton(action: close)
                    .padding(20)
                    .onHover { fade.keep(.pointing, $0) }
                    // Invisible, not gone: Esc still has to close this.
                    .opacity(fade.isShown || keepsButton ? 1 : 0)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: fade.isShown)
            .onContinuousHover { phase in
                guard case .active(let place) = phase, place != pointer else { return }
                pointer = place
                fade.show()
            }
            .task(id: [keepsButton, fade.isShown, fade.isInUse]) {
                guard !keepsButton else { return }
                await fade.hideWhenUnused()
                // Until it moves.
                if !fade.isShown, !Task.isCancelled { NSCursor.setHiddenUntilMouseMoves(true) }
            }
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
