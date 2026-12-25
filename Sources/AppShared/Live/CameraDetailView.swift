import SwiftUI
import ReolinkAPI

/// A camera or a hub: finds its session, connects it, and shows the grid, one
/// camera, a missing password or an error.
///
/// Give it a new `id` where the selection can change under it.
public struct CameraDetailView: View {
    private let selection: SidebarSelection

    @Environment(CameraStore.self) private var store
    @State private var recordingAt: Date?
    @State private var showsPasswordSheet = false
    @State private var showsAddressSheet = false
    @State private var isSlow = false

    /// - Parameter recordingAt: Opens the camera's Recordings and plays the
    ///   clip from around this time. Read once, when the view is made.
    public init(selection: SidebarSelection, recordingAt: Date? = nil) {
        self.selection = selection
        _recordingAt = State(initialValue: recordingAt)
    }

    public var body: some View {
        if let entry = store.cameras.first(where: { $0.id == selection.deviceID }) {
            let session = store.session(for: entry.id)
            // A stack, because modifiers on a `Group` can run again when its
            // content changes. A failed connection would start the next one.
            VStack(spacing: 0) {
                if let session {
                    screen(session)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    passwordMissing(entry)
                }
            }
            // Reconnect makes a new session for the same camera, so the
            // camera's id wouldn't connect it.
            .task(id: session.map(ObjectIdentifier.init)) {
                if let session { await connect(session) }
            }
            .sheet(isPresented: $showsPasswordSheet) { EnterPasswordSheet(entry: entry) }
            .sheet(isPresented: $showsAddressSheet) { ChangeAddressSheet(entry: entry) }
        } else {
            ContentUnavailableView("Camera not found", systemImage: "video.slash")
        }
    }

    private func connect(_ session: CameraSession) async {
        isSlow = false
        // Longer than it takes to answer iOS's question about the local
        // network, which holds up the first request.
        let timer = Task {
            try? await Task.sleep(for: .seconds(25))
            if !Task.isCancelled, session.status == .connecting { isSlow = true }
        }
        await session.connect()
        timer.cancel()
    }

    @ViewBuilder
    private func screen(_ session: CameraSession) -> some View {
        let name = session.entry.displayName
        switch CameraScreen.resolve(
            status: session.status, stage: session.connectionStage,
            slots: session.channels.map(\.channel), cameras: session.liveChannels.map(\.channel),
            focused: selection.channel
        ) {
        case .connecting:
            Group {
                if isSlow {
                    ContentUnavailableView {
                        Label("Still connecting…", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text("\(name) hasn't responded yet. Check that it's on and on the same network.")
                    } actions: {
                        tryAgain
                    }
                } else {
                    ContentUnavailableView(
                        "Connecting…", systemImage: "bolt.horizontal", description: Text("Reaching \(name).")
                    )
                }
            }
            .navigationTitle(name)
            .toolbarTitleDisplayMode(.inline)
        case .failed(let reason):
            ContentUnavailableView {
                Label("Couldn't Connect", systemImage: "exclamationmark.triangle")
            } description: {
                Text(reason)
            } actions: {
                Button("Update Password…", systemImage: "key.fill") { showsPasswordSheet = true }
                Button("Change Address…", systemImage: "network") { showsAddressSheet = true }
                tryAgain
            }
            .navigationTitle(name)
            .toolbarTitleDisplayMode(.inline)
        case .grid:
            CameraGridView(content: .hub(session))
        case .channel(let number):
            if let channel = session.channels.first(where: { $0.channel == number }) {
                ChannelDetailView(session: session, channel: channel, recordingAt: recordingAt)
                    .id(number)
                    // It has its own copy by now. After a reconnect the clip
                    // must not play again.
                    .onAppear { recordingAt = nil }
                    // An alert with a recording selects the camera as a channel. As a
                    // device, which a camera without a hub can be, this screen is
                    // about to be replaced.
                    .transformEnvironment(\.opensAlerts) { if selection.channel == nil, $0 == .all { $0 = .live } }
            }
        }
    }

    private var tryAgain: some View {
        Button("Try Again", systemImage: "arrow.clockwise") { store.reconnect(selection.deviceID) }
            .buttonStyle(.borderedProminent)
    }

    private func passwordMissing(_ entry: CameraEntry) -> some View {
        ContentUnavailableView {
            Label("No password on this device", systemImage: "key.slash")
        } description: {
            Text("\(entry.displayName) was added on another device. Enter the password here to start streaming.")
        } actions: {
            Button("Enter Password…") { showsPasswordSheet = true }
                .buttonStyle(.borderedProminent)
        }
        .navigationTitle(entry.displayName)
        .toolbarTitleDisplayMode(.inline)
    }
}

/// What the camera screen shows, apart from the view so it can be tested.
enum CameraScreen: Equatable {
    case connecting, failed(String), grid, channel(Int)

    /// A failure comes first, also with channels from an earlier connection:
    /// their video would only stall.
    ///
    /// `slots` is all the device reports. A hub also reports its empty ones, such
    /// as that of a removed camera. `cameras` leaves those out.
    static func resolve(
        status: ConnectionStatus, stage: ConnectionStage, slots: [Int], cameras: [Int], focused: Int?
    ) -> CameraScreen {
        if case .error(let message) = status {
            if case .failed(let reason) = stage { return .failed(reason) }
            return .failed(message)
        }
        // Without a hub, the one slot is the camera, even without a name.
        if let focused, (slots.count == 1 ? slots : cameras).contains(focused) { return .channel(focused) }
        // Not the only camera left: an old alert would open another camera's clip.
        if slots.count > 1 || (focused != nil && !slots.isEmpty) { return .grid }
        return slots.first.map(CameraScreen.channel) ?? .connecting
    }
}
