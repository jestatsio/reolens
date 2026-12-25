import Foundation
import ReolinkAPI
import ReolinkBaichuan
import ReolensCore
import OSLog

private let log = Logger(subsystem: "com.reolens.app", category: "api")

/// In-process implementation of `CameraAPI`, backed by the existing
/// `CameraStore` / `CameraSession` stack. This is the single source of truth
/// that the app's own surfaces and the HTTP facade (`ReolensServer`) both call.
///
/// Holds the `@MainActor` `CameraStore` (implicitly `Sendable`). All camera
/// work runs on the main actor — where the store and sessions live — and
/// suspends at the CGI-actor boundary, matching how the rest of the app drives
/// these types. Per-camera operations connect the session on demand.
public struct LiveCameraAPI: CameraAPI {
    private let store: CameraStore
    private let descriptions: EventDescriptions
    private let listed = ListedRecordings()

    public init(store: CameraStore, descriptions: EventDescriptions = .shared) {
        self.store = store
        self.descriptions = descriptions
    }

    // MARK: Devices & channels

    public func cameras() async throws -> [CameraResource] {
        // The list reflects current state without forcing a connect on every
        // camera (that would hammer the whole fleet). Per-camera endpoints
        // connect on demand.
        try await MainActor.run {
            try requireCameraList()
            return store.orderedCameras().map { entry in
                Self.cameraResource(entry: entry, session: store.sessions[entry.id])
            }
        }
    }

    public func camera(_ id: CameraID) async throws -> CameraResource {
        let session = try await connectedSession(id)
        return await MainActor.run {
            Self.cameraResource(entry: session.entry, session: session)
        }
    }

    public func channels(_ id: CameraID) async throws -> [ChannelResource] {
        let session = try await connectedSession(id)
        return try await loadChannels(session)
    }

    // MARK: Media

    public func snapshot(_ id: CameraID, channel: Int) async throws -> ImagePayload {
        let session = try await connectedSession(id)
        let data = try await fetchSnapshot(session, channel: channel)
        return ImagePayload(bytes: data, contentType: "image/jpeg")
    }

    public func streamRef(_ id: CameraID, channel: Int, quality: StreamQuality) async throws -> StreamRef {
        let session = try await connectedSession(id)
        return await MainActor.run {
            // The MJPEG/HLS URLs are filled in by the HTTP facade (it knows its
            // own externally-visible base URL); the direct RTSP URL embeds
            // credentials and is deliberately omitted in v1.
            let codec = session.entry.preferredCodec == .h265 ? "h265" : "h264"
            return StreamRef(quality: quality, codec: codec)
        }
    }

    // MARK: Control

    public func ptz(_ id: CameraID, channel: Int, _ command: PTZCommand) async throws {
        let session = try await connectedSession(id)
        await session.ptz(
            channel: channel,
            op: ResourceMapping.ptzOp(command.op),
            speed: command.speed ?? 32,
            presetID: command.presetID
        )
    }

    public func reboot(_ id: CameraID) async throws {
        let session = try await connectedSession(id)
        // Best-effort: a reboot tears down the control connection, so a
        // transport error right after dispatch is the expected outcome, not a
        // failure. `connectedSession` already verified the camera is reachable
        // and authenticated, so reaching here means the command was sent.
        try? await session.client.sendIgnoringValue(Commands.reboot())
    }

    // MARK: Recordings

    public func recordings(_ id: CameraID, channel: Int, _ query: RecordingQuery) async throws -> RecordingPage {
        let session = try await connectedSession(id)
        let clips = try await searchRecordings(session, channel: channel, query: query)
        // Off the main actor: a month of clips and descriptions takes a while to match.
        return Self.page(of: clips, from: await descriptions.all(), cameraID: await session.entry.id, channel: channel, query: query)
    }

    public func recordingDownload(_ id: CameraID, channel: Int, _ recording: RecordingID, to destination: URL) async throws {
        // A hub serves any clip by name alone. Without this, someone could
        // approve one camera and be shown another.
        let camera = UUID(uuidString: id)?.uuidString ?? id   // `id` may differ in case
        guard await listed.contains(recording, camera: camera, channel: channel) else {
            throw APIError.notFound("That clip isn't in this camera's search results. Search its recordings first.")
        }
        let session = try await connectedSession(id)
        do {
            // shortcut: like the app's own downloads, this can't reach a camera
            // that only speaks HTTPS with a self-signed certificate. Pin TLS in
            // RecordingDownloader when that matters.
            let token = try await session.client.login().name
            let url = await session.streamURLs.recordingDownload(source: recording, token: token)
            let file = try await PlayableRecordingTransferable.fullDownload(from: url, camera: session.entry.id)
            try FileManager.default.copyItem(at: file, to: destination)
        } catch {
            throw Self.mapUpstream(error)
        }
    }

    // MARK: Settings

    public func settings(_ id: CameraID, channel: Int) async throws -> ChannelSettings {
        let session = try await connectedSession(id)
        return await readSettings(session, channel: channel)
    }

    public func updateSettings(_ id: CameraID, channel: Int, _ patch: ChannelSettingsPatch) async throws -> ChannelSettings {
        let session = try await connectedSession(id)
        return try await writeSettings(session, channel: channel, patch: patch)
    }

    // MARK: Live events & system

    public func events(_ filter: EventFilter) -> AsyncStream<EventResource> {
        AsyncStream { continuation in
            let task = Task {
                let upstream = await MotionEventStream.shared.subscribe()
                for await event in upstream {
                    let resource = Self.eventResource(event)
                    if filter.matches(resource) {
                        continuation.yield(resource)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func health() async throws -> SystemHealth {
        try await MainActor.run {
            try requireCameraList()
            let cams = store.cameras
            let online = cams.reduce(into: 0) { count, entry in
                if store.sessions[entry.id]?.status == .connected { count += 1 }
            }
            return SystemHealth(
                apiVersion: APIVersion.current,
                appVersion: Self.appVersion,
                cameraCount: cams.count,
                onlineCount: online,
                hubRunning: store.preferences.runAsHub
            )
        }
    }

    // MARK: Diagnostics

    public func diagnostics(_ id: CameraID) async throws -> CameraDiagnostics {
        try await MainActor.run {
            let uuid = try listedCamera(id)
            // Read current state without forcing a connect — diagnostics
            // reflect the existing session, they don't start one.
            return Self.makeDiagnostics(id: id, session: store.sessions[uuid])
        }
    }

    /// Map a session's live state onto the diagnostics resource. `@MainActor`
    /// because it reads session state; all fields stay credential/host-free
    /// (AGENTS.md §3 — `lastError` is the already-sanitized user-facing reason).
    @MainActor
    static func makeDiagnostics(id: CameraID, session: CameraSession?) -> CameraDiagnostics {
        let connectionStatus: CameraConnectionStatus
        let lastError: String?
        switch session?.status {
        case .connected?:          connectionStatus = .connected;    lastError = nil
        case .connecting?:         connectionStatus = .connecting;   lastError = nil
        case .error(let reason)?:  connectionStatus = .error;        lastError = reason
        case .disconnected?, nil:  connectionStatus = .disconnected; lastError = nil
        }
        let online = session?.status == .connected
        let transport: CameraControlTransport?
        if online, let session {
            transport = session.usingBaichuanControl
                ? .baichuan
                : (session.credentials.useHTTPS ? .https : .http)
        } else {
            transport = nil
        }
        return CameraDiagnostics(
            id: id,
            connectionStatus: connectionStatus,
            controlTransport: transport,
            online: online,
            channelCount: session?.liveChannels.count ?? 0,
            eventCount: session?.aiEventLog.count ?? 0,
            lastError: lastError
        )
    }

    // MARK: - Session resolution

    /// Throws while the camera list can't be read, so that no client takes
    /// the cameras for removed.
    @MainActor
    private func requireCameraList() throws {
        if store.camerasAreMissing { throw APIError.server(UnreadableCameraListView.message) }
    }

    @MainActor
    private func listedCamera(_ id: CameraID) throws -> UUID {
        try requireCameraList()
        guard let uuid = UUID(uuidString: id), store.cameras.contains(where: { $0.id == uuid }) else {
            throw APIError.cameraNotFound(id)
        }
        return uuid
    }

    /// Resolve a connected session for `id`, connecting on demand. Throws a
    /// typed `APIError` for unknown cameras, missing credentials, or
    /// unreachable devices.
    @MainActor
    private func connectedSession(_ id: CameraID) async throws -> CameraSession {
        let uuid = try listedCamera(id)
        guard let session = store.session(for: uuid) else {
            throw APIError.upstreamUnreachable("No stored password for this camera")
        }
        if session.status != .connected {
            await session.connect()
            guard session.status == .connected else {
                throw await session.client.loginRefusal.map(Self.mapUpstream) ?? APIError.upstreamUnreachable()
            }
        }
        return session
    }

    // MARK: - Mapping helpers (MainActor — read live session state)

    @MainActor
    private static func cameraResource(entry: CameraEntry, session: CameraSession?) -> CameraResource {
        let info = session?.deviceInfo
        let online = session?.status == .connected
        let liveCount = session?.liveChannels.count ?? 0
        let channelCount = liveCount > 0 ? liveCount : (info?.channelNum ?? 1)
        return CameraResource(
            id: entry.id.uuidString,
            displayName: entry.displayName,
            kind: ResourceMapping.deviceKind(info),
            model: info?.model,
            firmwareVersion: info?.firmVer,
            channelCount: channelCount,
            online: online,
            host: entry.host
        )
    }

    @MainActor
    private func loadChannels(_ session: CameraSession) async throws -> [ChannelResource] {
        // One ability fetch for the whole device covers ptz/talk per channel.
        let ability = try? await session.client
            .send(Commands.getAbility(username: session.credentials.username), as: AbilityEnvelope.self)
            .Ability
        var result: [ChannelResource] = []
        for ch in session.liveChannels {
            // Best-effort per-channel AI support. The CGIClient serializes
            // these on the wire, so they don't overload a sensitive hub.
            let aiState = try? await session.client.send(Commands.getAiState(channel: ch.channel), as: AIStateValue.self)
            let capabilities = ChannelCapabilities(
                ptz: Self.abilityFlag(ability, key: "ptzCtrl", channel: ch.channel),
                talk: Self.abilityFlag(ability, key: "talk", channel: ch.channel),
                ai: aiState.map(ResourceMapping.aiSupport) ?? []
            )
            let battery = session.batteryByChannel[ch.channel].map {
                BatteryInfo(
                    percent: $0.percent,
                    charging: $0.chargeStatus.lowercased() == "charging",
                    pluggedIn: $0.isPluggedIn
                )
            }
            result.append(ChannelResource(
                id: ch.channel,
                name: ch.name,
                online: ch.isOnline,
                isDualLens: session.isDualLens(channel: ch.channel),
                isBatteryPowered: session.isBatteryPowered(channel: ch.channel),
                battery: battery,
                capabilities: capabilities
            ))
        }
        return result
    }

    private static func abilityFlag(_ ability: Ability?, key: String, channel: Int) -> Bool {
        guard let ability else { return false }
        if let cap = ability.channelCapability(key, channel: channel) {
            return cap.permit > 0
        }
        return ability.has(key)
    }

    @MainActor
    private func fetchSnapshot(_ session: CameraSession, channel: Int) async throws -> Data {
        do {
            return try await session.client.snapshotData(channel: channel)
        } catch {
            throw Self.mapUpstream(error)
        }
    }

    @MainActor
    private func searchRecordings(_ session: CameraSession, channel: Int, query: RecordingQuery) async throws -> [RecordingResource] {
        let uid = session.liveChannels.first { $0.channel == channel }?.uid
        var askDevice = true
        var found: [RecordingID: RecordingResource] = [:]   // a clip can span midnight
        for day in try Self.days(from: query.from, to: query.to) {
            do {
                let envelope = try await session.searchLine.run {
                    try await session.client.send(
                        Commands.search(channel: channel, onlyStatus: false, streamType: "main", start: day.start, end: day.end),
                        as: SearchEnvelope.self
                    )
                }
                let clips = try await Self.labeled(
                    envelope.SearchResult.File ?? [], day: day, channel: channel, uid: uid,
                    source: session, needed: Self.needsTriggers(query), askDevice: &askDevice
                )
                for clip in clips where found[clip.id]?.triggers.isEmpty != false { found[clip.id] = clip }
            } catch {
                throw Self.mapUpstream(error)
            }
        }
        await listed.add(found.keys, camera: session.entry.id.uuidString, channel: channel)
        return Array(found.values)
    }

    /// One page of the clips that match, newest first.
    static func page(
        of clips: [RecordingResource], from saved: [EventDescription], cameraID: UUID, channel: Int, query: RecordingQuery
    ) -> RecordingPage {
        var items = clips.sorted { ($0.start, $0.id) > ($1.start, $1.id) }
        let types = Set(query.types ?? [])
        if !types.isEmpty { items = items.filter { !types.isDisjoint(with: $0.triggers) } }
        func described(_ clips: [RecordingResource]) -> [RecordingResource] {
            Self.described(clips, from: saved, cameraID: cameraID, channel: channel, query: query)
        }
        if query.text != nil { items = described(items) }
        let offset = Self.decodeCursor(query.cursor)
        let limit = min(max(query.limit ?? 200, 1), 1000)
        let pageItems = Array(items.dropFirst(offset).prefix(limit))
        let nextOffset = offset + pageItems.count
        let nextCursor = nextOffset < items.count ? Self.encodeCursor(nextOffset) : nil
        return RecordingPage(items: query.text == nil ? described(pageItems) : pageItems, nextCursor: nextCursor)
    }

    /// Adds the saved text of an alert inside each clip, the first that matches
    /// `text` if there are several, then keeps the clips that match. The model
    /// never runs for an API request.
    static func described(
        _ clips: [RecordingResource], from saved: [EventDescription], cameraID: UUID, channel: Int, query: RecordingQuery
    ) -> [RecordingResource] {
        clips.compactMap { clip in
            var clip = clip
            let texts = saved.texts(cameraID: cameraID, channel: channel, from: clip.start, to: clip.end)
            clip.description = texts.first { query.matches(description: $0, triggers: clip.triggers) }
            return query.matches(description: clip.description, triggers: clip.triggers) ? clip : nil
        }
    }

    /// Whether a clip without triggers could be left out by mistake: a type is
    /// asked for, or `text` has the name of one.
    static func needsTriggers(_ query: RecordingQuery) -> Bool {
        query.types?.isEmpty == false
            || !SearchWords.set(query.text ?? "").isDisjoint(with: DetectionKind.allCases.map(\.rawValue))
    }

    /// One day's clips with what triggered them. Many hubs leave that out of
    /// `Search`, so this asks for their alarm clips too, like the app's
    /// Recordings screen. If that fails, clips are listed without labels, unless
    /// labels are `needed`: then "no person clips" would be a wrong answer.
    @MainActor
    static func labeled(
        _ files: [SearchFile],
        day: DateInterval,
        channel: Int,
        uid: String?,
        source: any RecordingsDataSource,
        needed: Bool,
        askDevice: inout Bool
    ) async throws -> [RecordingResource] {
        var alarmVideos: [BaichuanAlarmVideoFile] = []
        if askDevice, files.contains(where: { $0.triggers.isEmpty }) {
            do {
                alarmVideos = try await source.findAlarmVideos(channel: channel, start: day.start, end: day.end, channelUID: uid)
            } catch {
                log.info("No alarm clips for channel \(channel): \(ConnectErrorDetail.codes(for: error), privacy: .public)")
                if needed {
                    throw APIError.upstreamUnreachable("The camera didn't say what triggered its recordings. Try again, or search without a type such as person.")
                }
                askDevice = false   // or every further day waits for the same timeout
            }
        }
        return files.compactMap { file in
            ResourceMapping.recording(file, triggers: RecordingsLoader.detections(
                for: file, channel: channel, alarmVideos: alarmVideos, liveEvents: source.currentAIEventLog
            ))
        }
    }

    /// The window split at local midnights, because the app only ever searches a
    /// device one day at a time.
    static func days(from: Date, to: Date, calendar: Calendar = Calendar(identifier: .gregorian)) throws -> [DateInterval] {
        guard from <= to else { throw APIError.badRequest("from must not be after to") }
        guard to.timeIntervalSince(from) <= 31 * 86_400 else { throw APIError.badRequest("Search at most 31 days at a time") }
        var days: [DateInterval] = []
        var start = from
        while start <= to {
            guard let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: start)) else { break }
            days.append(DateInterval(start: start, end: max(start, min(to, midnight.addingTimeInterval(-1)))))
            start = midnight
        }
        return days
    }

    @MainActor
    private func readSettings(_ session: CameraSession, channel: Int) async -> ChannelSettings {
        var name = session.liveChannels.first(where: { $0.channel == channel })?.name
        var osd: OSDSettings?
        if let envelope = try? await session.client.send(Commands.getOsd(channel: channel), as: OsdEnvelope.self) {
            osd = OSDSettings(
                showName: envelope.Osd.osdChannel?.isEnabled,
                showDate: envelope.Osd.osdTime?.isEnabled
            )
            if let osdName = envelope.Osd.osdChannel?.name, !osdName.isEmpty { name = osdName }
        }
        let notificationsEnabled = CameraNotificationPreferences.shared
            .isNotificationsEnabled(for: session.entry.id, channel: channel)
        return ChannelSettings(name: name, osd: osd, notificationsEnabled: notificationsEnabled)
    }

    @MainActor
    private func writeSettings(_ session: CameraSession, channel: Int, patch: ChannelSettingsPatch) async throws -> ChannelSettings {
        if let enabled = patch.notificationsEnabled {
            CameraNotificationPreferences.shared.setNotificationsEnabled(enabled, for: session.entry.id, channel: channel)
        }
        if patch.osd != nil || patch.name != nil {
            // Read-modify-write the device OSD block so we only touch the
            // requested fields.
            if var osd = try? await session.client.send(Commands.getOsd(channel: channel), as: OsdEnvelope.self).Osd {
                if let showName = patch.osd?.showName { osd.osdChannel?.isEnabled = showName }
                if let showDate = patch.osd?.showDate { osd.osdTime?.isEnabled = showDate }
                if let newName = patch.name {
                    if osd.osdChannel == nil {
                        osd.osdChannel = OsdSettings.OsdItem(enable: 1, name: newName)
                    } else {
                        osd.osdChannel?.name = newName
                    }
                }
                do {
                    try await session.client.sendIgnoringValue(Commands.setOsd(osd))
                } catch {
                    throw Self.mapUpstream(error)
                }
            }
        }
        return await readSettings(session, channel: channel)
    }

    // MARK: - Pure helpers

    static func eventResource(_ event: MotionEventStream.Event) -> EventResource {
        let kind: EventKind
        let detection: DetectionKind?
        var description: String?
        switch event.kind {
        case .motionStart:
            kind = .motionStart
            detection = nil
        case .motionStop:
            kind = .motionStop
            detection = nil
        case .ai(let tag):
            kind = .ai
            detection = ResourceMapping.detection(fromReolinkTag: tag)
        case .described(let tag, let text):
            kind = .described
            detection = ResourceMapping.detection(fromReolinkTag: tag)
            description = text
        }
        return EventResource(
            id: UUID().uuidString,
            cameraID: event.cameraID.uuidString,
            channel: event.channel,
            kind: kind,
            detection: detection,
            timestamp: event.timestamp,
            description: description
        )
    }

    static func encodeCursor(_ offset: Int) -> String {
        Data(String(offset).utf8).base64EncodedString()
    }

    static func decodeCursor(_ cursor: String?) -> Int {
        guard let cursor,
              let data = Data(base64Encoded: cursor),
              let text = String(data: data, encoding: .utf8),
              let value = Int(text) else { return 0 }
        return max(0, value)
    }

    static func mapUpstream(_ error: any Error) -> APIError {
        if let apiError = error as? APIError { return apiError }
        if error.localizedDescription == RecordingDownloader.notAVideo {
            return .upstreamUnreachable(RecordingDownloader.notAVideo)
        }
        switch ConnectFailureMessage.classify(error) {
        case .authRejected: return .unauthorized("The camera rejected the stored credentials")
        case .accountLocked: return .unauthorized(ConnectFailureMessage.text(for: error))
        default: return .upstreamUnreachable()
        }
    }

    private static let appVersion: String? =
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
}

/// Which clips a search has listed, per camera, since the API started.
actor ListedRecordings {
    private var ids: [String: Set<RecordingID>] = [:]

    func add(_ recordings: some Sequence<RecordingID> & Sendable, camera: CameraID, channel: Int) {
        ids["\(camera)/\(channel)", default: []].formUnion(recordings)
    }

    func contains(_ recording: RecordingID, camera: CameraID, channel: Int) -> Bool {
        ids["\(camera)/\(channel)"]?.contains(recording) == true
    }
}
