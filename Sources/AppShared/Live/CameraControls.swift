import SwiftUI
import ReolinkAPI

/// Moves the camera, zooms, focuses and talks. Press and hold to move; letting
/// go sends a stop. What the camera doesn't have isn't there.
///
/// Platform difference: the keys are smaller on the Mac, for a pointer.
struct CameraControls: View {
    enum Place: Equatable {
        /// In a row this wide. The talk button has a label where there is room for one.
        case overVideo(width: CGFloat)
        case belowVideo
    }

    let session: CameraSession
    let channel: Int
    let place: Place
    let fade: ControlsFade

    /// Resets when the press ends, and also when a scroll or a call cuts it
    /// short. `onEnded` doesn't run then.
    @GestureState private var pressed: PtzOp?
    @State private var press = PTZPress()

    #if os(macOS)
    private static let keySize: CGFloat = 36
    private static let largePad: CGFloat = 140
    #else
    private static let keySize: CGFloat = 44
    private static let largePad: CGFloat = 180
    #endif

    var body: some View {
        let moves = session.moves(channel: channel)
        Group {
            switch place {
            case .overVideo(let width):
                HStack(alignment: .bottom, spacing: 8) {
                    talk(hasLabel: width >= 580)
                    if moves.zooms { zoomAndFocus }
                    Spacer(minLength: 0)
                    if !moves.directions.isEmpty { pad(moves.directions, size: 132) }
                }
                .padding(12)
                .frame(width: width)
                .onHover { fade.keep(.pointing, $0) }
                // Dark glass with white keys, whatever the picture looks like.
                .environment(\.colorScheme, .dark)
                // Larger keys would cover the picture. Below the video they can grow a little.
                .dynamicTypeSize(...DynamicTypeSize.large)
            case .belowVideo:
                VStack(spacing: 16) {
                    if !moves.directions.isEmpty { pad(moves.directions, size: Self.largePad) }
                    if moves.zooms {
                        HStack(spacing: 12) { zoomAndFocus }
                            // Larger symbols run into each other.
                            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    }
                    talk(hasLabel: true)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .onChange(of: pressed) { _, op in
            fade.keep(.moving, op != nil)
            if op == nil { press.halt(send: send) }
        }
        // Closing the controls during a press doesn't reset `pressed`, nor does
        // the camera's answer that it doesn't have the key that is held.
        .onDisappear {
            stop()
            fade.keep(.pointing, false)
        }
        .onChange(of: moves) { stop() }
    }

    private var isOverVideo: Bool { place != .belowVideo }

    private func talk(hasLabel: Bool) -> some View {
        TalkButton(
            session: session, channel: channel, hasLabel: hasLabel, isOverVideo: isOverVideo,
            onUse: { fade.keep(.talking, $0) }
        )
    }

    // MARK: - Moving

    private func pad(_ directions: [PtzOp], size: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(.primary.opacity(0.1))
                .frame(width: size * 0.32, height: size * 0.32)
                .accessibilityHidden(true)
            ForEach(directions, id: \.self) { mark($0, size: size) }
        }
        .frame(width: size, height: size)
        .contentShape(.circle)
        .reolensCameraControl(isOverVideo: isOverVideo, in: .circle)
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($pressed) { value, pressed, _ in
                    pressed = CameraMoves.direction(at: value.location, padSize: size, of: directions)
                }
                // Runs again each time the finger shifts, which retries a move
                // the camera missed.
                .onChanged { value in
                    guard let op = CameraMoves.direction(at: value.location, padSize: size, of: directions) else { return }
                    press.move(op, send: send)
                }
                // A quick tap can end before `pressed` was seen to change.
                .onEnded { _ in stop() }
        )
        // Left is left in every language.
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pan and tilt directional pad")
    }

    /// An arrow for the four sides, a dot for the corners.
    private func mark(_ op: PtzOp, size: CGFloat) -> some View {
        let way = CameraMoves.vector(of: op), isPressed = pressed == op
        return Group {
            if let arrow = Self.arrow(op) {
                Image(systemName: arrow).font(.system(size: size * 0.11, weight: .semibold))
            } else {
                Circle().frame(width: 4, height: 4).opacity(isPressed ? 1 : 0.5)
            }
        }
        .foregroundStyle(isPressed ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .scaleEffect(isPressed ? 1.4 : 1)
        .frame(width: size * 0.26, height: size * 0.26)
        // Not only the arrow itself, which is tiny.
        .contentShape(.accessibility, .rect)
        .button(Self.name(op)) { hold(op) }
        // Last, so that VoiceOver and Voice Control find it where it is.
        .offset(x: way.dx * size * 0.35, y: way.dy * size * 0.35)
    }

    private static func arrow(_ op: PtzOp) -> String? {
        switch op {
        case .up: "chevron.up"
        case .down: "chevron.down"
        case .left: "chevron.left"
        case .right: "chevron.right"
        default: nil
        }
    }

    private static func name(_ op: PtzOp) -> String {
        switch op {
        case .up: "Pan up"
        case .down: "Pan down"
        case .left: "Pan left"
        case .right: "Pan right"
        case .leftUp: "Pan up and left"
        case .rightUp: "Pan up and right"
        case .leftDown: "Pan down and left"
        default: "Pan down and right"
        }
    }

    // MARK: - Zoom and focus

    @ViewBuilder
    private var zoomAndFocus: some View {
        pair("Zoom", icon: "magnifyingglass", minus: (.zoomOut, "Zoom out"), plus: (.zoomIn, "Zoom in"))
        pair("Focus", icon: "viewfinder", minus: (.focusOut, "Focus far"), plus: (.focusIn, "Focus near"))
    }

    private func pair(
        _ title: String, icon: String, minus: (op: PtzOp, name: String), plus: (op: PtzOp, name: String)
    ) -> some View {
        HStack(spacing: 0) {
            key("minus", minus.op, minus.name)
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(minWidth: 20)
                .accessibilityHidden(true)
            key("plus", plus.op, plus.name)
        }
        .font(.callout.weight(.semibold))
        .reolensCameraControl(isOverVideo: isOverVideo, in: .capsule)
        .help(title)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title) controls")
    }

    private func key(_ icon: String, _ op: PtzOp, _ name: String) -> some View {
        Image(systemName: icon)
            .foregroundStyle(pressed == op ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .frame(width: Self.keySize, height: Self.keySize)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($pressed) { _, pressed, _ in pressed = op }
                    .onChanged { _ in press.move(op, send: send) }
                    .onEnded { _ in stop() }
            )
            .button(name) { hold(op) }
    }

    private func stop() {
        press.halt(send: send)
        fade.keep(.moving, false)
    }

    /// VoiceOver can't press and hold.
    private func hold(_ op: PtzOp) {
        Task {
            await send(op)
            try? await Task.sleep(for: .seconds(0.5))
            await send(.stop)
        }
    }

    private func send(_ op: PtzOp) async {
        await session.ptz(channel: channel, op: op)
    }
}

private extension View {
    /// What VoiceOver and Voice Control find in place of the gesture.
    func button(_ name: String, action: @escaping () -> Void) -> some View {
        accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityHint("Moves for half a second.")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }
}

/// How a camera can move.
struct CameraMoves: Equatable {
    var directions: [PtzOp]
    /// Zoom and focus come together.
    var zooms: Bool

    static let everyDirection: [PtzOp] = [.up, .rightUp, .right, .rightDown, .down, .leftDown, .left, .leftUp]

    /// From `ptzType` in the camera's `GetAbility` answer. Without one, or with
    /// a value that isn't known, everything is there: a key that does nothing
    /// is better than a camera that can't be moved.
    init(ptzType: Int?) {
        switch ptzType {
        case 0: self.init(directions: [], zooms: false)
        case 1: self.init(directions: [], zooms: true)
        case 3, 6: self.init(directions: Self.everyDirection, zooms: false)
        case 7: self.init(directions: [.left, .right], zooms: false)
        default: self.init(directions: Self.everyDirection, zooms: true)
        }
    }

    init(directions: [PtzOp], zooms: Bool) {
        self.directions = directions
        self.zooms = zooms
    }

    /// Which way a press on the round pad moves, or nil in its center.
    static func direction(at point: CGPoint, padSize: CGFloat, of directions: [PtzOp]) -> PtzOp? {
        let x = point.x - padSize / 2, y = point.y - padSize / 2
        let distance = hypot(x, y)
        guard distance > padSize * 0.14 else { return nil }
        /// 1 straight at it, 0 at a right angle.
        func match(_ op: PtzOp) -> CGFloat {
            let way = vector(of: op)
            return (x * way.dx + y * way.dy) / distance
        }
        guard let best = directions.max(by: { match($0) < match($1) }), match(best) > 0.3 else { return nil }
        return best
    }

    /// One unit long, in screen coordinates.
    static func vector(of op: PtzOp) -> CGVector {
        let half = 0.5.squareRoot()
        return switch op {
        case .up: CGVector(dx: 0, dy: -1)
        case .down: CGVector(dx: 0, dy: 1)
        case .left: CGVector(dx: -1, dy: 0)
        case .right: CGVector(dx: 1, dy: 0)
        case .leftUp: CGVector(dx: -half, dy: -half)
        case .rightUp: CGVector(dx: half, dy: -half)
        case .leftDown: CGVector(dx: -half, dy: half)
        case .rightDown: CGVector(dx: half, dy: half)
        default: .zero
        }
    }
}

/// What a press sends, apart from the view so it can be tested.
@MainActor
final class PTZPress {
    typealias Send = @MainActor (PtzOp) async -> Void

    /// Where the finger points now, or nil once it is up.
    private var wanted: PtzOp?
    /// The move the camera hasn't answered yet.
    private var unanswered: UUID?

    /// Waits while a move is unanswered. Requests wait in line, so extra moves
    /// would hold up the stop.
    func move(_ op: PtzOp, send: @escaping Send) {
        wanted = op
        guard unanswered == nil else { return }
        let id = UUID()
        unanswered = id
        Task {
            await send(op)
            guard unanswered == id else { return }
            unanswered = nil
            // The finger went on to another direction meanwhile, and may rest there.
            if let wanted, wanted != op { move(wanted, send: send) }
        }
    }

    /// Sends one stop per press, whether or not the move got through.
    func halt(send: @escaping Send) {
        guard wanted != nil else { return }
        wanted = nil
        // The next press must not wait for this one's move.
        unanswered = nil
        Task { await send(.stop) }
    }
}
