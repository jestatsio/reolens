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
                    .onChanged { _ in send(op) }
                    .onEnded { _ in send(.stop) }
            )
            .accessibilityLabel(name)
            .accessibilityHint("Moves for half a second.")
            .accessibilityAddTraits(.isButton)
            // VoiceOver can't press and hold.
            .accessibilityAction {
                Task {
                    await session.ptz(channel: channel, op: op)
                    try? await Task.sleep(for: .seconds(0.5))
                    await session.ptz(channel: channel, op: .stop)
                }
            }
    }

    private func send(_ op: PtzOp) {
        Task { await session.ptz(channel: channel, op: op) }
    }
}
