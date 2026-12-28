import SwiftUI
import ReolinkAPI
import ReolinkBaichuan
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// One camera's settings: what the camera itself stores, and what Reolens does with it.
///
/// Shared across macOS, iPadOS, and iPhone, as the Settings pane of
/// `ChannelDetailView` and as the camera's page in Settings > Cameras. `Form { .formStyle(.grouped) }` renders natively
/// on each platform.
public struct ChannelSettingsView: View {
    let session: CameraSession
    let channel: ChannelStatus

    @Environment(CameraStore.self) private var store
    @State private var osd: OsdEdits?
    /// The last save of `osd`. The next one waits for it.
    @State private var osdSave: Task<Void, Never>?
    @State private var supportedAITypes: [DetectionType] = []
    @State private var isLoading = false
    @State private var isSaving = false
    /// What went wrong, under the control that failed.
    @State private var pictureError: String?
    @State private var zonesError: String?
    /// 0.5.0 Theme C2 — local working set of motion privacy zones.
    /// Populated lazily on view appear; `apply` pushes them back to
    /// the camera through the existing `SetOsd` privacy-mask param.
    @State private var privacyZones = PrivacyZoneEditorModel()
    @State private var privacyZonesDirty = false
    /// A swipe on the picture draws a zone instead of scrolling the page, so only on request.
    @State private var isEditingZones = false
    /// 0.5.1 — backdrop image rendered behind the privacy-zone
    /// editor so the user is drawing on top of the actual camera
    /// frame rather than a black rectangle. Loaded from
    /// `CameraPreviewService`'s snapshot cache; if nothing is cached
    /// we fetch a fresh `cmd=Snap` (waking the camera first when
    /// it's battery-powered, mirroring `CameraPreviewImage.refresh`).
    @State private var privacyBackground: PrivacyZoneBackgroundImage?
    @State private var isLoadingPrivacyBackground = false
    @State private var openSchedule: Schedule?

    private enum Schedule: String, Identifiable {
        case recording = "Recording Schedule", motion = "Detection Schedule"
        var id: Self { self }
    }

    public init(session: CameraSession, channel: ChannelStatus) {
        self.session = session
        self.channel = channel
    }

    public var body: some View {
        Form {
            CameraSection(cameraID: session.entry.id, channel: channel)
            pictureSection
            if !supportedAITypes.isEmpty {
                Section("Detection") {
                    ForEach(supportedAITypes, id: \.self) { Label($0.label, systemImage: $0.systemImage) }
                }
            }
            privacyZonesSection
            Section("Schedules") {
                Button("Recording Schedule…", systemImage: "calendar") { openSchedule = .recording }
                Button("Detection Schedule…", systemImage: "bell.badge") { openSchedule = .motion }
            }
            deviceSection
        }
        .formStyle(.grouped)
        // 0.5.0 fix — key the load on the (camera, channel) pair so
        // switching cameras in the sidebar re-fetches OSD + AI
        // capability instead of leaving the previous camera's values
        // on screen. SwiftUI cancels the prior `.task` when the id
        // changes, then runs this body again with a fresh
        // implicit context.
        .task(id: SettingsLoadID(deviceID: session.entry.id, channel: channel.channel)) {
            // Reset per-channel state so the user sees a fresh
            // "Loading…" rather than the previous camera's values
            // while the new fetch is in flight.
            supportedAITypes = []
            privacyZones = PrivacyZoneEditorModel()
            privacyZonesDirty = false
            privacyBackground = nil
            zonesError = nil
            isEditingZones = false
            loadPrivacyZones()                       // local cache
            // Kick the snapshot load in parallel with the OSD / AI
            // fetches; it's an independent network call so there's
            // no reason to serialize. Detached so the OSD fetch
            // below doesn't have to wait on a slow `cmd=Snap`.
            let backgroundLoad = Task { await loadPrivacyBackground() }
            await loadOsd()
            await loadSupportedAITypes()
            await loadPrivacyZonesFromCamera()       // camera truth (if supported)
            _ = await backgroundLoad.value
        }
        // Sheets, because this screen isn't always in a navigation stack. On the
        // Mac a pushed page had no way back.
        .sheet(item: $openSchedule) { schedule in
            NavigationStack {
                ScrollView {
                    switch schedule {
                    case .recording: RecordingScheduleView(session: session, channel: channel)
                    case .motion: MotionScheduleView(session: session, channel: channel)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .navigationTitle(schedule.rawValue)
                .toolbarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { openSchedule = nil } }
                }
            }
            #if os(macOS)
            .frame(width: 560, height: 560)
            #endif
        }
    }

    // MARK: - Sections

    private var pictureSection: some View {
        Section("On the Picture") {
            if osd != nil {
                osdToggles
            } else if isLoading {
                HStack { ProgressView().controlSize(.small); Text("Loading…") }
            }
            if let pictureError { problem(pictureError) }
            Toggle(isOn: Binding(
                get: { !store.isAppBadgeHidden(deviceID: session.entry.id, channel: channel.channel) },
                set: { store.setAppBadgeHidden(!$0, deviceID: session.entry.id, channel: channel.channel) }
            )) {
                Text("Show Reolens Badges")
                if !store.showCameraNameOnFeed { Text("Turn on Show Camera Names in Viewing first.") }
            }
            .disabled(!store.showCameraNameOnFeed)
        }
    }

    private var privacyZonesSection: some View {
        Section {
            ZStack(alignment: .topTrailing) {
                PrivacyZoneEditorView(
                    model: Binding(get: { privacyZones }, set: { newValue in
                        privacyZones = newValue
                        privacyZonesDirty = true
                    }),
                    backgroundImage: privacyBackground,
                    isEditing: isEditingZones
                )
                .frame(maxWidth: .infinity)
                if isLoadingPrivacyBackground, privacyBackground == nil {
                    ProgressView("Loading the picture…")
                        .controlSize(.small)
                        .padding(8)
                        .background(.background, in: .rect(cornerRadius: 8))
                        .padding(8)
                }
            }
            LabeledContent("Zones", value: "\(privacyZones.zones.count) of \(PrivacyZoneEditorModel.maxZones)")
            Toggle(isOn: $isEditingZones) {
                Text("Edit Zones")
                if isEditingZones { Text("Drag on the picture to draw a zone, or drag a zone to move it.") }
            }
            if isEditingZones {
                // For everybody who can't draw on the picture.
                Button("Add Zone in the Middle") {
                    // Beside the last one, or it would hide that one.
                    let place = 0.3 + 0.05 * Double(privacyZones.zones.count)
                    privacyZones.add(PrivacyZone(x: place, y: place, width: 0.3, height: 0.3))
                    privacyZonesDirty = true
                }
                .disabled(privacyZones.zones.count >= PrivacyZoneEditorModel.maxZones)
            }
            HStack {
                Button("Reset") {
                    privacyZones = PrivacyZoneEditorModel()
                    privacyZonesDirty = true
                }
                .accessibilityLabel("Reset Privacy Zones")
                .disabled(privacyZones.zones.isEmpty)
                Spacer()
                if privacyZonesDirty { Text("Not saved yet").foregroundStyle(.secondary) }
                Button("Save") { Task { await persistPrivacyZones() } }
                    .accessibilityLabel("Save Privacy Zones")
                    .buttonStyle(.borderedProminent)
                    .disabled(!privacyZonesDirty || isSaving)
            }
            // Two buttons in one row of an iPhone form both react to a tap on the row otherwise.
            .buttonStyle(.borderless)
            if let zonesError { problem(zonesError) }
        } header: {
            Text("Privacy Zones")
        } footer: {
            Text("Blacks out parts of the picture, live and in recordings.")
        }
    }

    private var deviceSection: some View {
        Section("Device") {
            if let type = channel.typeInfo, !type.isEmpty { LabeledContent("Type", value: type) }
            if let info = session.deviceInfo {
                LabeledContent("Model", value: info.model ?? "—")
                LabeledContent("Firmware", value: info.firmVer ?? "—")
                LabeledContent("Hardware", value: info.hardVer ?? "—")
            }
            LabeledContent("Battery powered", value: session.isBatteryPowered(channel: channel.channel) ? "Yes" : "No")
            if let battery = session.batteryByChannel[channel.channel] {
                LabeledContent("Battery level", value: "\(battery.percent)%")
                LabeledContent("Charge status", value: batteryChargeLabel(for: battery))
                if let t = battery.temperatureC {
                    LabeledContent("Battery temperature", value: "\(t) °C")
                }
            }
            if store.developerMode {
                // Some firmware doesn't say that a camera has two lenses.
                Toggle("Dual lens", isOn: Binding(
                    get: {
                        store.isDualLensOverride(deviceID: session.entry.id, channel: channel.channel)
                            || channel.isDualLens
                    },
                    set: { store.setDualLensOverride($0, deviceID: session.entry.id, channel: channel.channel) }
                ))
            }
        }
    }

    private func problem(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
    }

    // MARK: - Privacy zones

    /// The saved picture, for the privacy-zone editor. Nil when it may be turned
    /// another way than the camera sees, because a zone drawn on it would then
    /// cover another part: when the user turned the video, and with two lenses,
    /// whose video the app turns.
    private var savedBackground: PrivacyZoneBackgroundImage? {
        let id = session.entry.id, pictures = CameraPreviewService.shared
        guard !session.isDualLens(channel: channel.channel), rotation == 0,
              pictures.savedTurn(cameraID: id, channel: channel.channel) == 0 else { return nil }
        return pictures.cachedData(cameraID: id, channel: channel.channel)
            .flatMap(Self.makeBackground)
    }

    private var rotation: Int { store.rotation(for: session.entry.id, channel: channel.channel) }

    /// The picture that zones are drawn on. A new one from the camera itself,
    /// because only that is sure to be as the camera sees it. Waking a battery
    /// camera costs battery, so for those the saved one comes first.
    private func loadPrivacyBackground() async {
        if session.isBatteryPoweredOrAsleep(channel: channel.channel), let savedBackground {
            privacyBackground = savedBackground
            return
        }
        isLoadingPrivacyBackground = true
        defer { isLoadingPrivacyBackground = false }
        // Wake battery / asleep cameras before hitting cmd=Snap.
        // Mirrors the prepare-for-fetch path that
        // `CameraPreviewImage` uses; without it the snap endpoint
        // returns nothing or a long-stale frame.
        if session.isBatteryPoweredOrAsleep(channel: channel.channel),
           let baichuan = session.baichuanClient {
            do {
                _ = try await baichuan.wakeBatteryCamera(channelID: UInt8(channel.channel))
            } catch {
                // 0.6.1 H-1 — categorize through AppError so the
                // BaichuanError(NWError(...)) chain's LAN-IP-bearing
                // string never reaches `AppErrorRecord.detail`.
                AppErrorRecorder.recordAsync(
                    AppError.categorizeBaichuanFailure(error),
                    context: "channelSettings.snapshotRefresh"
                )
            }
        }
        var bytes: Data?
        if let url = await session.snapshotURL(channel: channel.channel) {
            bytes = await CameraPreviewService.shared.refresh(
                snapshotURL: url, cameraID: session.entry.id, channel: channel.channel, turn: rotation
            )
        }
        privacyBackground = bytes.flatMap(Self.makeBackground) ?? savedBackground
    }

    /// Decode raw JPEG bytes into the cross-platform
    /// `PrivacyZoneBackgroundImage` wrapper. The wrapper is a thin
    /// `NSImage` / `UIImage` shim — there is no SwiftUI `Image`
    /// initializer that accepts raw `Data`, so we go through the
    /// platform image type before re-wrapping.
    nonisolated private static func makeBackground(from data: Data) -> PrivacyZoneBackgroundImage? {
        #if canImport(UIKit)
        guard let img = UIImage(data: data) else { return nil }
        return PrivacyZoneBackgroundImage(uiImage: img)
        #elseif canImport(AppKit)
        guard let img = NSImage(data: data) else { return nil }
        return PrivacyZoneBackgroundImage(nsImage: img)
        #else
        return nil
        #endif
    }

    /// Composite identity used by `.task(id:)` so switching cameras
    /// OR channels both retrigger the OSD / AI fetch. The previous
    /// `.task` (no id) only ran once per `ChannelSettingsView`
    /// instance, which SwiftUI reuses across the sidebar's tab
    /// switches.
    private struct SettingsLoadID: Hashable {
        let deviceID: UUID
        let channel: Int
    }

    /// Reolink's `GetEvents` command on Home Hub Pro returns the channel's
    /// current AI alarm state, with `support: 0|1` per category indicating
    /// which detection types this specific camera supports. Surface that as
    /// informational capability tags.
    private func loadSupportedAITypes() async {
        let now = Date()
        let cmd = Commands.getEvents(channel: channel.channel, start: now.addingTimeInterval(-60), end: now)
        do {
            let raw = try await session.withBackgroundPollingPaused {
                try await session.client.sendCapturingRaw(cmd)
            }
            guard let obj = try JSONSerialization.jsonObject(with: raw) as? [[String: Any]],
                  let value = obj.first?["value"] as? [String: Any] else { return }
            var supported: [DetectionType] = []
            if let ai = value["ai"] as? [String: Any] {
                for (key, sub) in ai {
                    if let dict = sub as? [String: Any],
                       (dict["support"] as? Int) == 1,
                       let d = DetectionType.fromReolinkString(key) {
                        supported.append(d)
                    }
                }
            }
            if let md = value["md"] as? [String: Any], (md["support"] as? Int) == 1 {
                supported.append(.motion)
            }
            if let visitor = value["visitor"] as? [String: Any], (visitor["support"] as? Int) == 1 {
                supported.append(.visitor)
            }
            supportedAITypes = supported.sorted { $0.rawValue < $1.rawValue }
        } catch {
            // Probe failure isn't fatal — just leave the section hidden.
        }
    }

    @ViewBuilder
    private var osdToggles: some View {
        let binding = Binding<OsdSettings>(
            get: { osd?.shown ?? OsdSettings(channel: channel.channel) },
            set: { osd?.shown = $0 }
        )
        Toggle("Show Camera Name", isOn: Binding(
            get: { binding.wrappedValue.osdChannel?.isEnabled ?? false },
            set: { newValue in
                var copy = binding.wrappedValue
                var item = copy.osdChannel ?? OsdSettings.OsdItem(enable: 0)
                item.isEnabled = newValue
                copy.osdChannel = item
                binding.wrappedValue = copy
                save(copy)
            }
        ))
        if let name = osd?.shown.osdChannel?.name {
            LabeledContent("Name on the Picture") {
                TextField("Name on the Picture", text: Binding(
                    get: { name },
                    set: { newValue in
                        var copy = binding.wrappedValue
                        var item = copy.osdChannel ?? OsdSettings.OsdItem(enable: 1)
                        item.name = newValue
                        copy.osdChannel = item
                        binding.wrappedValue = copy
                    }
                ), onCommit: {
                    save(binding.wrappedValue)
                })
                .labelsHidden()
                .multilineTextAlignment(.trailing)
            }
        }
        Toggle(isOn: Binding(
            get: { binding.wrappedValue.osdTime?.isEnabled ?? false },
            set: { newValue in
                var copy = binding.wrappedValue
                var item = copy.osdTime ?? OsdSettings.OsdItem(enable: 0)
                item.isEnabled = newValue
                copy.osdTime = item
                binding.wrappedValue = copy
                save(copy)
            }
        )) {
            Text("Show Date and Time")
            Text("The camera draws these, so they are in recordings too.")
        }
        if isSaving {
            HStack { ProgressView().controlSize(.small); Text("Saving…").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func loadOsd() async {
        // 0.5.0 fix — was `guard osd == nil else { return }` which
        // short-circuited every reload after the first camera. The
        // sidebar reuses the ChannelSettingsView for every camera by
        // identity (SwiftUI sees the same view type), so switching
        // cameras left the previous camera's OSD on screen
        // indefinitely. The `.task(id:)` below now keyes on
        // `(session.entry.id, channel.channel)` so the load re-fires
        // on every camera switch; here we explicitly clear before
        // re-fetching so the user sees a "Loading…" spinner rather
        // than the stale toggles.
        osd = nil
        pictureError = nil
        isLoading = true
        defer { if !Task.isCancelled { isLoading = false } }
        // One that is still on its way changes what the camera answers.
        await osdSave?.value
        // Another camera is on screen by now, and loads its own.
        guard !Task.isCancelled else { return }
        do {
            let env = try await session.withBackgroundPollingPaused {
                try await session.client.send(
                    Commands.getOsd(channel: channel.channel),
                    as: OsdEnvelope.self
                )
            }
            osd = OsdEdits(env.Osd)
        } catch {
            guard !Task.isCancelled else { return }
            pictureError = CamerasSettings.message(for: error, saving: false)
        }
    }

    /// Sends the settings to the camera. When it refuses, the switches show again what
    /// the camera has.
    private func save(_ settings: OsdSettings) {
        guard let edits = osd?.id else { return }
        osd?.startSaving()
        osdSave = Task { [osdSave] in
            await osdSave?.value
            let error = await persist(settings)
            // Another camera is on screen by now.
            guard osd?.id == edits else { return }
            osd?.finishSaving(settings, worked: error == nil)
            pictureError = error.map { CamerasSettings.message(for: $0, saving: true) }
        }
    }

    private func persist(_ settings: OsdSettings) async -> (any Error)? {
        isSaving = true
        defer { isSaving = false }
        do {
            try await session.withBackgroundPollingPaused {
                try await session.client.sendIgnoringValue(Commands.setOsd(settings))
            }
            return nil
        } catch {
            return error
        }
    }

    private func batteryChargeLabel(for info: BaichuanBatteryInfo) -> String {
        if info.isCharging { return "Charging" }
        if info.isPluggedIn { return "Plugged in (\(info.chargeStatus))" }
        return info.chargeStatus.capitalized
    }

    /// 0.5.0 Theme C2 — write the working privacy-zone set back to
    /// the camera via `SetMask`, and also persist locally so the
    /// editor's state survives the next launch (the camera doesn't
    /// store the exact rectangle metadata in an addressable way that
    /// roundtrips perfectly across firmware versions). The local
    /// copy is the source of truth for the editor's display; the
    /// camera roundtrip is what actually masks the video.
    ///
    /// Firmware variability: not every Reolink build implements
    /// `SetMask`. `rspCode = -9` (notSupport) is treated as a soft
    /// failure: the zones still persist locally and `zonesError`
    /// surfaces a clear notice. Anything else — bad-credentials,
    /// session-expired, transport — surfaces as a hard error and
    /// the dirty flag stays so the user can retry.
    fileprivate func persistPrivacyZones() async {
        isSaving = true
        defer { isSaving = false }
        let key = "com.reolens.privacyZones.\(session.entry.id.uuidString).\(channel.channel)"

        // Local copy first — never silently lose work.
        do {
            let data = try JSONEncoder().encode(privacyZones.zones)
            UserDefaults.standard.set(data, forKey: key)
        } catch {
            zonesError = "Couldn't save the zones on this device."
            return
        }

        // Build the camera-side mask payload. Zones already live in
        // normalized 0…1 space; Reolink `MaskArea` uses the same
        // origin (top-left) and units.
        let areas = privacyZones.zones.map { zone in
            MaskArea(x: zone.x, y: zone.y, w: zone.width, h: zone.height)
        }
        let mask = MaskSettings(channel: channel.channel, enable: areas.isEmpty ? 0 : 1, area: areas)
        do {
            try await session.withBackgroundPollingPaused {
                try await session.client.sendIgnoringValue(Commands.setMask(mask))
            }
            privacyZonesDirty = false
            zonesError = nil
        } catch ReolinkClientError.commandFailed(_, let cgi) where cgi.rspCode == CGIErrorCode.notSupport.rawValue {
            // Firmware doesn't implement SetMask. Local persistence
            // already happened — surface the limitation but treat
            // the zones as "saved (local only)".
            privacyZonesDirty = false
            zonesError = "This camera can't black out zones. They are saved on this device only."
        } catch {
            zonesError = CamerasSettings.message(for: error, saving: true)
        }
    }

    fileprivate func loadPrivacyZones() {
        let key = "com.reolens.privacyZones.\(session.entry.id.uuidString).\(channel.channel)"
        guard let data = UserDefaults.standard.data(forKey: key),
              let zones = try? JSONDecoder().decode([PrivacyZone].self, from: data) else { return }
        privacyZones = PrivacyZoneEditorModel(zones: zones)
        privacyZonesDirty = false
    }

    /// 0.5.0 Theme C2 — pull privacy zones from the camera via
    /// `GetMask`. Falls back to the local UserDefaults copy when
    /// firmware doesn't implement the command, or when transport
    /// fails. Called from the same `.task(id:)` that loads OSD +
    /// AI capabilities so the panel reflects the camera's truth
    /// (when available) rather than the device-local cache.
    fileprivate func loadPrivacyZonesFromCamera() async {
        do {
            let env = try await session.client.send(
                Commands.getMask(channel: channel.channel),
                as: MaskEnvelope.self
            )
            let zones = env.Mask.area.map { area in
                PrivacyZone(x: area.x, y: area.y, width: area.w, height: area.h)
            }
            privacyZones = PrivacyZoneEditorModel(zones: zones)
            privacyZonesDirty = false
        } catch {
            // Firmware doesn't support, or transport failed. The
            // local UserDefaults copy (loaded by `loadPrivacyZones`)
            // is already in place — no UI churn.
        }
    }
}

/// What the switches under "On the Picture" show, and what the camera last confirmed.
struct OsdEdits {
    /// Tells the settings of one visit from those of the next camera.
    let id = UUID()
    var shown: OsdSettings
    private var confirmed: OsdSettings
    private var saving = 0

    init(_ settings: OsdSettings) {
        shown = settings
        confirmed = settings
    }

    mutating func startSaving() { saving += 1 }

    /// Goes back only after the last save. An earlier one that failed is part of the
    /// next, which sends everything.
    mutating func finishSaving(_ settings: OsdSettings, worked: Bool) {
        saving -= 1
        if worked { confirmed = settings } else if saving == 0 { shown = confirmed }
    }
}
