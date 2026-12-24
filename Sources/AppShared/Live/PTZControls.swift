import SwiftUI
import ReolinkAPI

/// Pan and tilt pad, zoom and focus. Press and hold to move; letting go
/// sends a stop.
///
/// Platform difference: the Mac has small keys side by side in a control
/// bar, for a pointer. iPhone and iPad have large keys stacked under the
/// video, for a finger.
public struct PTZControls: View {
    private let session: CameraSession
    private let channel: Int

    /// Resets when the press ends, and also when a scroll or a call cuts it
    /// short. `onEnded` doesn't run then.
    @GestureState private var pressed: PtzOp?
    @State private var press = PTZPress()

    #if os(macOS)
    private static let keySize: CGFloat = 32
    private static let keySpacing: CGFloat = 4
    private static let keyRadius: CGFloat = 6
    private static let keyFont = Font.body
    private static let layout = AnyLayout(HStackLayout(spacing: 16))
    private static let alignment = Alignment.leading
    #else
    private static let keySize: CGFloat = 56
    private static let keySpacing: CGFloat = 8
    private static let keyRadius: CGFloat = 10
    private static let keyFont = Font.title3
    private static let layout = AnyLayout(VStackLayout(spacing: 14))
    private static let alignment = Alignment.center
    #endif

    public init(session: CameraSession, channel: Int) {
        self.session = session
        self.channel = channel
    }

    public var body: some View {
        Self.layout {
            pad
            HStack(spacing: 20) {
                pair("Zoom") {
                    key("minus.magnifyingglass", .zoomOut, "Zoom out")
                    key("plus.magnifyingglass", .zoomIn, "Zoom in")
                }
                pair("Focus") {
                    key("minus", .focusOut, "Focus far")
                    key("plus", .focusIn, "Focus near")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: Self.alignment)
        .onChange(of: pressed) { _, op in
            if op == nil { press.halt(send: send) }
        }
        // Closing the controls during a press doesn't reset `pressed`.
        .onDisappear { press.halt(send: send) }
    }

    private var pad: some View {
        Grid(horizontalSpacing: Self.keySpacing, verticalSpacing: Self.keySpacing) {
            GridRow {
                key("arrow.up.left", .leftUp, "Pan up and left")
                key("arrow.up", .up, "Pan up")
                key("arrow.up.right", .rightUp, "Pan up and right")
            }
            GridRow {
                key("arrow.left", .left, "Pan left")
                Color.clear.frame(width: Self.keySize, height: Self.keySize)
                    .accessibilityHidden(true)
                key("arrow.right", .right, "Pan right")
            }
            GridRow {
                key("arrow.down.left", .leftDown, "Pan down and left")
                key("arrow.down", .down, "Pan down")
                key("arrow.down.right", .rightDown, "Pan down and right")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pan and tilt directional pad")
    }

    private func pair(_ title: String, @ViewBuilder keys: () -> some View) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8, content: keys)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title) controls")
    }

    private func key(_ icon: String, _ op: PtzOp, _ name: String) -> some View {
        Image(systemName: icon)
            .font(Self.keyFont)
            .frame(width: Self.keySize, height: Self.keySize)
            .contentShape(.rect)
            .background(.quaternary, in: .rect(cornerRadius: Self.keyRadius))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($pressed) { _, pressed, _ in pressed = op }
                    // Runs again each time the finger shifts, which retries
                    // a move the camera missed.
                    .onChanged { _ in press.move(op, send: send) }
            )
            .accessibilityLabel(name)
            .accessibilityHint("Moves for half a second.")
            .accessibilityAddTraits(.isButton)
            // VoiceOver can't press and hold.
            .accessibilityAction {
                Task {
                    await send(op)
                    try? await Task.sleep(for: .seconds(0.5))
                    await send(.stop)
                }
            }
    }

    private func send(_ op: PtzOp) async {
        await session.ptz(channel: channel, op: op)
    }
}

/// What a press sends, apart from the view so it can be tested.
@MainActor
final class PTZPress {
    typealias Send = @MainActor (PtzOp) async -> Void

    private var isMoving = false
    /// The move the camera hasn't answered yet.
    private var unanswered: UUID?

    /// Does nothing while a move is unanswered. Requests wait in line, so
    /// extra moves would hold up the stop.
    func move(_ op: PtzOp, send: @escaping Send) {
        isMoving = true
        guard unanswered == nil else { return }
        let id = UUID()
        unanswered = id
        Task {
            await send(op)
            if unanswered == id { unanswered = nil }
        }
    }

    /// Sends one stop per press, whether or not the move got through.
    func halt(send: @escaping Send) {
        guard isMoving else { return }
        isMoving = false
        // The next press must not wait for this one's move.
        unanswered = nil
        Task { await send(.stop) }
    }
}
