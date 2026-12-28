# AGENTS.md — Reolens engineering principles

This file is the source of truth for how to work on Reolens. It applies to humans and to agentic coding tools (Claude Code, Codex, Cursor, etc.) — both should read it before making changes.

Reolens is a Reolink camera client for Mac, iPad and iPhone, with companion apps for Apple TV and Apple Watch. It streams live video over RTSP from cameras the user owns, exposes recordings and PTZ, and syncs the camera list across the user's own Apple devices via iCloud Drive.

Minimum systems since 0.11.0: macOS 27, iOS 27, iPadOS 27, tvOS 26 and watchOS 11. Older systems stay on 0.10. Code for a later system than that, such as iOS 27.1, goes behind `if #available`, never `#if`.

The product is small, opinionated, and trust-sensitive. People install it because they want a clean, native, ad-free way to look at their own cameras. Every change should reinforce that.

---

## 1. Platform parity is the default

Any user-visible feature shipped on one Apple platform must work on the others. macOS, iPadOS, and iPhone are not tiers — they are equal targets. If a feature is genuinely platform-only (e.g. menu-bar mode, which is macOS-only because iOS has no menu bar), it must be a documented carve-out with rationale in the relevant view/file's header comment.

When you add a feature, ship it everywhere or open a tracking issue for the missing platform in the same PR.

**Documented carve-outs (current as of 0.11.0):**

- App distribution — both platforms ship through the App Store / TestFlight under ONE multiplatform record (shared bundle id `com.reolens.Reolens`). 0.7.0 retired the macOS Developer-ID DMG + Sparkle auto-updater; the Mac app now updates via the App Store like iOS. No carve-out — distribution is uniform. See `.github/workflows/release.yml` + `Scripts/build-mac.sh` / `build-ios.sh`.
- Picture-in-Picture — iOS / iPadOS only (no macOS analog).
- Menu-bar mode + Launch at Login — macOS only.
- **Always-on Mac (added in 0.7.0 as "Reolens Hub", one switch since 0.11.0)** — macOS only. The app calls it Always-on Mac everywhere; "Hub" stays in code and for Reolink's Home Hub. iPhone/iPad/Apple TV can't hold a persistent background camera connection, so one Mac acts as the listener that publishes motion events to the user's private CloudKit database; the other platforms consume those events. One explicit per-Mac switch (`AlwaysOnMacSwitch`) covers four parts: the `HubEngine` (`AppPreferences.runAsHub`: connect every camera + CloudKit heartbeat), sending the alerts to the other devices, the menu bar icon, and the login item (the sandbox-safe `SMAppService.mainApp`) that restarts it after a reboot. A setup from 0.10 with only some of them on reads "Partly set up" and offers Finish; nothing changes by itself. The engine keeps running after the window closes. The App Store build ships **no** headless `SMAppService.agent` LaunchAgent — a login agent that relaunches the binary itself isn't App Store compatible, so the always-on-while-logged-out tier was dropped when the Mac app moved to the App Store. There is still no Reolens server — CloudKit-under-the-user's-own-iCloud remains "the server" (AGENTS.md §5). See `Sources/AppShared/Alerts/HubEngine.swift` (cross-platform, testable reconcile logic) and `App/Hub/HubController.swift` (macOS lifecycle shell).
- **Folded screen (added in 0.11.0)** — iPhones that fold only, from iOS 27.1. `FoldedScreen` puts video on one half and controls on the other.
- **iOS Live Activities + Dynamic Island** — iOS / iPadOS only (ActivityKit has no macOS equivalent; macOS users see the menu-bar mode + desktop widget instead). Added in 0.5.0; 0.5.1 widened to hub-grouped semantics + APNs push-token registration (`pushType: .token`).
- **Widgets** — ship on both platforms (Home Screen / Lock Screen / Control Center on iOS, desktop widgets on macOS). No carve-out needed for widgets themselves.
- **AI descriptions (added in 0.11.0)** — Mac, iPhone and iPad show them. The always-on Mac writes them for alerts, because it sees every alert while the other devices sleep. Without a Mac that can, each device with Apple Intelligence describes the alerts it sees itself. A clip without a description gets one when the user opens it, also on that device. Off until the user turns them on. §5 has the privacy rules. Nothing else uses a model: `EventSummarizer` writes the daily summary from the counts, because the model invented details, and recording search uses none, because its guesses hid recordings.
- **Apple TV** — live video only: tvOS can't keep a camera connection in the background, and has no iCloud Drive. `Sources/AppTVOS/README.md` says how it gets its cameras. `AppTVOS` never imports `AppShared`.
- **Apple Watch** — names, times, what was detected and small pictures that the iPhone hands over (`WatchPayload`), and no connection to a camera. Never add a password, address, user name or hardware ID to that package. `AppWatch` never imports `AppShared`.
- **Local HTTP API (added in 0.9.0)** — macOS only, opt-in, off by default. A clean, versioned `/v1` REST + SSE API over the user's cameras (`docs/api/`). The contract (`ReolensCore`) and in-process adapter (`AppShared/API/LiveCameraAPI`) ship on **every** platform, so parity holds at the API level; only the *persistent host* (`ReolensServer` via `App/LocalAPI/LocalAPIController`) is macOS-first — iPhone/iPad can't hold a background listener, exactly like the Hub. Hand-rolled on `NWListener` to preserve the zero-dependency posture (no Vapor/Hummingbird; `dependencies: []` stays). LAN-bound (loopback + RFC-1918) and bearer-token-authed (token in Keychain, device-local, via `LocalAPITokenStore`); never the public internet — §5 still holds, the server runs on the user's own Mac. Its switch is in Settings > Advanced. Requires `com.apple.security.network.server` (added to `App/Reolens.appstore.entitlements`; the unsandboxed `swift build` / ad-hoc dev binary needs no entitlement to bind).
- **`reolens-cli` + MCP server (added in 0.10.0)** — macOS artifact only, same carve-out shape: the libraries (`ReolensClient`, `ReolensMCP`, `ReolensCLIKit`) are Foundation-only over `ReolensCore` and compile on every platform, so parity holds at the contract level; only the *executable* is a Mac download (Apple silicon binary on each GitHub Release via `Scripts/build-cli.sh`), because a terminal/stdio surface has no iPhone analog. The CLI/MCP processes are *clients* of the Mac app's Local API and hold only its bearer token (`REOLENS_API_TOKEN`) — camera passwords never enter them (§4). The official `reolink/reolink-cli` binaries are proprietary/EULA with unpublished source, so nothing is vendored or shelled out to; see `docs/0.10.0-plan.md` + `docs/cli-mcp.md`.

## 2. Native libraries on each platform

Don't bridge `NSView` into iOS or `UIView` into macOS. Don't import AppKit on iOS or UIKit on macOS. The established pattern is:

- One SwiftUI surface in shared code.
- Two thin platform adapters (`NSViewRepresentable` for macOS, `UIViewRepresentable` for iOS) when SwiftUI alone isn't enough.
- A shared model below the adapters.

See `Sources/ReolinkStreaming/Player/LiveVideoView.swift` for the canonical example. Keep the number of `#if os(...)` blocks low. If you find yourself reaching for a conditional compile, first try: protocol-driven split, environment-driven branching, or moving the platform-specific code behind a thin representable.

**Cross-platform image bridging (0.5.0):** `Sources/AppShared/Recordings/Pictures/PlatformImage.swift` has a `PlatformImage` typealias (`NSImage` on macOS, `UIImage` on iOS) with a small `jpegData(quality:)` extension. Reach for the same typealias pattern before adding a fresh `#if`.

**Liquid Glass:** glass is for what floats above content: toolbars, sidebars, tab bars, menus, sheets, short messages, and controls on video. Lists, rows, cards and settings are plain, and glass never sits on glass. Use the standard toolbar, menu, sheet, `List` and `Form`, and the system draws the glass. Our own glass goes through `Sources/AppShared/ReolensGlass.swift`: `reolensCameraControl` for controls on video, `reolensGlassBadge` for names on pictures, `reolensGlassToast` for short messages.

**Multi-window scenes (0.5.0):** the `ReolensScene` enum + `WindowGroup(for: ReolensScene.self)` declared on both `ReolensApp` and `ReolensiOSApp` is the only path for opening a camera in its own window. Reuse `CameraSceneHost` (macOS) / `CameraSceneHostiOS` (iOS) for additional scene types rather than spinning up an ad-hoc `WindowGroup`.

## 3. Cameras are sensitive

Treat every change as touching live video feeds, authentication, and the user's home network.

- Any PR that modifies authentication, RTSP, credential storage, or networking must explicitly call out the security implications in its description.
- Run the `security-reviewer` agent before any release tag.
- Never log credentials, hostnames, or auth tokens at any level (`info`, `debug`, `verbose`).
- Never include credentials in crash reports, error messages shown to the user, or diagnostic exports.

## 4. Credentials are device-local by default

Passwords live in `Keychain` with `kSecAttrAccessibleWhenUnlocked`. By default they **do not** sync across devices. This is by design.

The camera list (`cameras.json`) **does** sync via iCloud Drive (see `Sources/AppShared/Sync/ICloudCameraStorage.swift`). Camera metadata — host, port, username, display name, grid layout, channel order — is synced. Passwords are not, unless the user has explicitly opted in (see below).

Don't blur this line:

- Never write a password to `UserDefaults`, `cameras.json`, or any other persisted store. The only exception is the encrypted CloudKit copy below.
- Never write a password to a log.
- Sharing passwords across devices is an **explicit opt-in**, "Share camera passwords", never a silent change. Surface the trade-off in the UI.

### Share camera passwords (one switch since 0.11.0)

Settings > iCloud & Passwords > "Share camera passwords" (`PasswordSharing`) is the only path that shares passwords. Off by default. It covers two copies, each with the key it had in 0.10:

- **iCloud Keychain** for the user's iPhone, iPad and Mac: `Sources/AppShared/Sync/Keychain.swift` (`syncEnabled` reads `com.reolens.iCloudKeychainSync`) and `CameraStore.iCloudKeychainSyncEnabled`.
- **The encrypted CloudKit copy** for Apple TV, which has no iCloud Drive and no iCloud Keychain sync for apps: `TVCredentialSync`, key `com.reolens.tvOSCredentialSync`. It holds each camera's password and what the TV needs to connect (`CameraCredential.Camera`), and is uploaded again after each change.

| Saved Apple TV value | At launch and every hour | In Settings |
|---|---|---|
| none | Uploads nothing | Off |
| `true` | Uploads | On |
| `false` | **Uploads nothing.** A saved `false` never deletes at launch | "Old copy in iCloud", with Remove |

With each value, the records of cameras the user removed are deleted then, if that is still waiting. Turning the switch off and Remove delete the whole Apple TV copy. Another device that still shares uploads its cameras again. Removing a camera deletes its record, also if sharing is off on that device. Without a connection, its ID waits under `com.reolens.tvOSCredentialRemovals` for the next hour or launch. A setup from 0.10 with only one of the two reads "Partly set up" and offers Finish.

iCloud Keychain behavior:

- **Off (default):** writes set `kSecAttrSynchronizable: false`. Reads try the local copy first, then the synced one. Turning sync off copies each password to this device and leaves the iCloud copy, so other devices keep working.
- **On:** writes set `kSecAttrSynchronizable: true`, then remove the local copy. Reads try the synced copy first. The user's existing local-only passwords are migrated to the synced side via `Keychain.migrate(accounts:toSync:)` so the toggle isn't ambient — it takes effect immediately. When both copies exist and differ, the newer one is kept. A refused switch-on leaves sharing off and the local copies in place.
- A synced copy is deleted only when its camera is removed. A refused write deletes nothing.

Don't add a per-camera choice. It is one switch for the whole device.

### Per-camera notification mute (added in 0.5.1)

Per-camera notification on/off is a separate, much narrower opt-out from Share camera passwords. The semantic is:

- Default: every camera notifies.
- The user can flip individual cameras off (e.g. an indoor camera during the day).
- State syncs across the user's devices via `NSUbiquitousKeyValueStore` (the "mute set") so the choice is consistent — muting on Mac mutes on iPad.

This is allowed to be per-camera because the data is non-credential and the user-experience requirement (silence one room without silencing everything) doesn't have a one-flag analog. `CameraNotificationPreferences` is the single source of truth; the `EventNotifier.notify(...)` dispatch path consults it off the main actor through `isNotificationsEnabledOffMainActor(for:)` so busy hubs don't hop the MainActor on every alarm event.

## 5. Privacy

- No third-party analytics. None.
- No remote crash reporting that captures screen contents, network payloads, or PII.
- The app must function fully without any network call to non-Reolink hosts. The only exceptions are Apple's own services (iCloud, TestFlight, App Store) and the search for cameras, which asks each address on the local network, without a login.
- No telemetry pings. No A/B testing infrastructure. No silent background fetches to our servers — there are no "our servers."

If you find yourself wanting to add a network call, ask whether it can be avoided. If it cannot, document why in the PR.

**Shared App-Group container (0.5.0).** The WidgetKit extension and the Live Activity extension read snapshots + recent motion-event metadata from a *device-local* App Group container at `group.com.reolens.Reolens`. The container holds:

- `LatestSnapshots.plist` — per-camera last snapshot + last-motion timestamp.
- `MissingCameras.plist` — since when a camera with a snapshot or an event is missing from the list. After 7 days its data goes.
- `RecentMotionEvents.plist` — the alerts of the last 49 hours, at most 2,000, and always the newest 50. The daily summary counts them. `SharedContainer.kept` decides what stays.
- `snapshots/<cameraID>_ch<channel>.jpg` — small jpegs for widget reads.
- `activity-assets/<eventID>.jpg` — Live Activity trigger frames, purged at 4 h.
- `notifications.v1.json` and `recording-index.v1.json` — the alert log and the index for recording search (§7). Only the main app reads them.
- `event-descriptions.v1.json` — AI descriptions, kept 30 days. Deleted when AI Descriptions is turned off.

This container is **never CloudKit-synced** and the widget / activity extensions have **no network entitlement** (App Groups grant filesystem-only access). Widgets MUST NOT read Keychain entries. AGENTS.md §16 codifies the lifecycle.

**AI descriptions (0.11.0).** One short sentence about the picture of an alert or an opened clip. They follow these rules:

- Only Apple's on-device model (`OnDeviceModel`). Never the Private Cloud Compute model, which would send the picture to Apple.
- `DescriptionRule` is the only place that decides whether an answer may be shown. Nothing about age, sex, ethnicity, identity or crime.
- An alert's text leaves the device only in the encrypted field `MotionEvent.aiDescription` of the user's private CloudKit database, and in the Mac's Local API for a client with its token. Read and write the field only through `record.encryptedValues`. A clip's text never goes to iCloud. On a Mac, the Local API gives it to a client with its token, like an alert's.
- On a device it is in `event-descriptions.v1.json` and, for search, in Spotlight's index on the device (`EventSpotlight`), and in the alert itself, which the system keeps in Notification Center and may show on a paired Watch. Nowhere else: not in `UserDefaults`, `cameras.json`, a widget, a Live Activity, a log, an error or Diagnostics.
- Off means off. Turning the switch off deletes the saved text and takes it out of Spotlight, on the user's other devices once Reolens runs there and iCloud has told them. Alerts already delivered keep their text until they are cleared. The copy in iCloud stays until an always-on Mac deletes it 30 days after the alert.
- Tests never call the model, and never the real Spotlight.

**Demo home (0.11.0).** The demo shows made-up cameras from clips in the app. It never opens a connection, never writes outside memory, and never uses a `.shared` store. A new use of a `.shared` store must be listed in `DemoDoorsTests.doors`.

## 6. Shared logic lives in `AppShared`

The `AppShared` library target holds all state management, persistence, networking, domain models, and cross-platform business logic. UI may diverge per platform. Logic must not.

If you find yourself about to write the same function twice (once in `App/`, once in `AppiOS/`), stop and put it in `AppShared` instead. The Sources/ libraries are the right shape — `ReolinkAPI`, `ReolinkStreaming`, `ReolinkBaichuan`, `AppShared` — extend them rather than duplicating.

`Sources/AppShared` is sorted into feature folders: `Cameras`, `Live`, `Recordings`, `Alerts`, `Settings`, `Sync`, `Setup`, `Watch`, `API` and `AppIntents`.

**0.6.0 actor / store split.** The 0.5.x release accumulated a 775-LOC `CameraStore` god object and a 1,430-LOC macOS `RecordingsView` whose 12+ `@State` variables were duplicated in the 789-LOC iOS twin. 0.6.0 split that into focused, single-responsibility components — when adding a new feature, look at the existing pieces before extending `CameraStore` or the per-platform views:

- **`RecordingsLoader`** (`Sources/AppShared/Recordings/RecordingsLoader.swift`) — `@MainActor @Observable` class that owns the per-camera Recordings tab's network state (files, sub-files, alarm-video entries, month statuses, event log). Has a generation-counter cancellation guard so rapid date flips never publish stale results, and three-tier memoized `effectiveDetections(for:)`. `RecordingsView` delegates to it rather than holding the state itself.
- **`RecordingIndex`** (`Sources/AppShared/Recordings/RecordingIndex.swift`) — cross-day actor for the NL-search window. Same shape as `NotificationHistory` (actor + lazy file-backed JSON + atomic write). Idempotent per-(camera, day) ingest; fed from `RecordingsLoader.reload()` as a side-effect so no new network traffic is required.
- **`PollManager`** (`Sources/AppShared/Cameras/PollManager.swift`) — depth-counted polling lifecycle that used to live inline in `CameraSession`. Use `pausingBackgroundPolling(_:)` (throwing or non-throwing) when a user-initiated CGI op must not race the motion-state poll.
- **`AppPreferences`** (`Sources/AppShared/Settings/AppPreferences.swift`) — UserDefaults-backed prefs (`developerMode`, `showCameraNameOnFeed`, `lastViewedCameraID`) with injectable `UserDefaults` for test isolation. `CameraStore` embeds one and proxies the legacy property names so existing consumers don't change.
- **`CameraKeychainStore`** (`Sources/AppShared/Sync/CameraKeychainStore.swift`) — Keychain reads/writes/deletes + iCloud sync toggle + sync-mode migration. Owns the observable `passwordSaveError`. Public `MigrationResult` type mirrors the package-private `Keychain.MigrationResult`.
- **`CameraListPersistence`** (`Sources/AppShared/Sync/CameraListPersistence.swift`) — iCloud-backed JSON encode/decode boundary with an injectable `Backend` protocol for tests. `CameraStore`'s `load()` / `save()` / `reloadFromStorageIfChanged()` forward through it. A list that can't be read throws and is never saved over; `UnreadableCameraListView` tells the person.
- **`RecordingsView`** and **`AllRecordingsView`** (`Sources/AppShared/Recordings/`) — one set of recordings screens for Mac, iPad and iPhone since 0.11.0. `RecordingActions` does what a person can do with a clip, `ClipPlayback` plays one, and `FollowPlayer` plays one camera after another, with at most two clips open.
- **`AppHome`** (`Sources/AppShared/Setup/AppHome.swift`) — decides once per launch what the main window shows: setup, What's New, the demo or the app.
- **`BookmarkAutoDownloader.reconcile(across:)` / `enqueueIfMissing(...)` / `removeBookmark(_:)`** — the full bookmark lifecycle is centralized here. New deletion sites *must* route through `removeBookmark` so the URLSession-cancel + clip-file delete + JSON-store remove always happen together.

If you're tempted to add a 13th `@State` variable to `RecordingsView`, or a 14th setter to `CameraStore`, that's a signal the right move is to extend the relevant carve-out instead.

## 7. Backward-compatible sync schema

`cameras.json` is read by every Reolens install signed in to the same iCloud account, including older versions that haven't updated yet. Schema changes must be:

- **Forward-compatible reading**: older apps must tolerate unknown fields (Swift's `Codable` does this by default — don't break it with custom decoders).
- **Backward-compatible writing**: new versions must continue to populate any field older versions require, or the user's other devices will misbehave.
- **Migrated, not mutated**: when an existing field's semantics change, version the field name (e.g. `order_v2`) rather than overloading the old one.

When you bump the schema, write the migration in the PR description.

**Retired in 0.11.0:** the UserDefaults key `com.reolens.launchAtLogin`. macOS itself says whether Reolens is a login item (`SMAppService.mainApp.status`), so a saved copy could only be wrong. Don't reuse the name.

**0.5.0 introductions and their `_v1` markers:**

- `bookmarks_v1.json` — recording bookmarks (per-camera) added in 0.5.0. Stored in the per-camera iCloud Drive directory; references only, no media.
- `MaskSettings` / `MaskArea` — privacy-zone wire model for `GetMask` / `SetMask`. Lives under `Sources/ReolinkAPI/Models/Mask.swift`; tied to Reolink firmware, not a versioned format on our side, but `Sources/AppShared/Settings/PrivacyZoneEditorModel.swift` stores the editor's working set in `UserDefaults` keyed by `com.reolens.privacyZones.<deviceID>.<channel>` — bump that key prefix on any breaking shape change.
- `LatestSnapshots.plist` and `RecentMotionEvents.plist` (in the App Group) carry implicit schema versioning via the Codable types in `Sources/AppShared/SharedContainer.swift`. Add new optional fields freely; never rename or remove an existing field without bumping the file name.

**0.5.1 introductions:**

- `live-activity-tokens_v1.json` — APNs push tokens per in-flight Live Activity. Stored in the iCloud Drive ubiquity container (`Documents/live-activity-tokens/`). Schema is a `[String: Token]` dict keyed by `Activity.id`; bump the suffix on any breaking shape change. **0.7.0:** this index in the user's own iCloud Drive is for diagnostics only, not server fuel — there is no APNs provider and never will be (a true Live Activity push needs a `.p8`-signed server, forbidden by §5). The Live Activity "relay" is the receiver updating its own activity locally when the Hub's `MotionEvent` arrives (`LiveActivityRelayUpdater`); the local Baichuan-event-driven path keeps running regardless.
- `com.reolens.collapsedHubs` (`NSUbiquitousKeyValueStore` key) — `[String]` of UUIDs for currently-collapsed sidebar hub groups. Empty set is the default "every hub expanded" state. UserDefaults mirror for offline / no-iCloud devices.
- `com.reolens.mutedCameraNotifications` (`NSUbiquitousKeyValueStore` key) — `[String]` of UUIDs for cameras the user has silenced. Default empty = every camera notifies.
- `com.reolens.bookmarkDL.allowCellular` (`UserDefaults` key) — bool, default false. **Device-local only** (no iCloud sync) — cellular plans differ device-to-device, so per-device is the safer default.
- `com.reolens.showCameraNameOnFeed` (`UserDefaults` key) — bool, default false (badges hidden). Per-channel `CameraEntry.hiddenAppBadgeChannels` (in synced `cameras.json`) overrides per-channel; the global is device-local because the feature reads as a display preference.

**0.6.0 introductions:**

- `notifications.v1.json` — rolling 1,000-record notification log inside the App Group. Device-local only (`AGENTS.md §5`). Versioned by file name; bump the suffix on any breaking field change. `NotificationHistory` actor handles read/write with atomic side-path-then-rename.
- `recording-index.v1.json` — cross-day metadata index for the 30-day NL-search window. Lives in the App Group container, device-local. The `RecordingIndex` actor follows the same versioned-codable + atomic-write pattern as `NotificationHistory`.
- `RecordingBookmark.sourceFileName: String?` — new optional field on the existing `bookmarks_v1.json` schema. Forward-compat: legacy bookmark files without the field decode to `nil`. The launch-time `BookmarkAutoDownloader.reconcile(across:)` uses this to re-enqueue background downloads without needing a Search to find the source file; legacy bookmarks resolve themselves on next interaction.
- `CameraEntry.homeKitEnabled: Bool` — additive field in synced `cameras.json`. Forward-compat decode-and-default-false. Encode only when true so the JSON payload stays clean.
- `com.reolens.developerMode`, `com.reolens.showCameraNameOnFeed`, `com.reolens.lastViewedCameraID` (`UserDefaults` keys) — now read/written via the new `AppPreferences` carve-out from `CameraStore`. The key names stay the same so existing prefs migrate transparently. `lastViewedCameraID` is device-local; since 0.11 every platform reopens that camera at launch.
- Reolink wire types `RecordingScheduleSettings` and `MotionScheduleSettings` decode **both** observed firmware shapes (`schedule.table` canonical + `scheduleTable.mainStream` legacy) and always emit the canonical shape on write. Adding a future variant means extending `CodingKeys` + the custom `init(from:)` fall-back chain — never break the existing two paths.

**0.9.0 introductions:**

- `CameraEntry.controlTransport: ControlTransport?` — additive optional field in synced `cameras.json` (`.http` / `.https` / `.baichuan`, `nil` = auto/unknown). Forward-compat decode-and-ignore; an unrecognized future enum string decodes to `nil` (`try? decodeIfPresent`), so older apps tolerate a newer transport value. Encoded only when set, so an un-probed camera produces no `controlTransport` key and iCloud-sync diffs stay clean vs. a pre-0.9.0 `cameras.json`. Persisted after a successful Baichuan fallback so a web-API-off camera reconnects straight over port 9000 (GitHub #76). Non-credential, non-hostname metadata — never logged with a host.

**0.10.0 introductions:**

- No `cameras.json` change. The CLI/MCP release deliberately adds no synced state: CLI configuration is process environment only (`REOLENS_API_URL`, `REOLENS_API_TOKEN`, `REOLENS_CAMERA` — device-local by nature, never persisted by the app).
- `CameraDiagnostics.connectionStatus` / `.controlTransport` tightened from `String` to the `CameraConnectionStatus` / `CameraControlTransport` enums with identical raw values — the `/v1` wire shape is unchanged (and now matches `docs/api/openapi.yaml`, which already declared the enums); only the Swift type broke, pre-1.0.

**0.11.0 introductions:**

- No `cameras.json` change. `com.reolens.startedCameraList` (`UserDefaults` key), bool, default false. **Device-local only.** True once this device found no camera list and saved a new one. It ends when another list is joined with ours, or when ours comes back with a change from another device, but only if that arrives while the app is running; a list that is already there at launch doesn't end it. While it's true, a list that names none of our cameras is joined instead of taken over (`CameraStore`).
- `com.reolens.setupProgress` and `com.reolens.whatsNewSeen` (`UserDefaults` keys): where setup is, and the last version whose What's New was shown. **Device-local only**, so each device offers its own setup.
- `com.reolens.aiDescriptions.enabled`: the switch for AI descriptions, one bool in `NSUbiquitousKeyValueStore` with a copy in the App Group's `UserDefaults` for the notification extension. A missing iCloud value changes nothing, because reading it as off would delete saved text when someone signs out of iCloud. `com.reolens.aiDescriptions.lastFetch` is **device-local**.
- `alerts.shown` in the App Group's `UserDefaults`, **device-local**, Mac only: title, camera and time of the last 50 alerts, so the app and the notification extension don't both show one event (`DuplicateAlert`).
- `event-descriptions.v1.json` in the App Group, **device-local**. `EventDescription` in `EventDescriptions.swift` is its shape: add optional fields only.
- CloudKit: `MotionEvent.aiDescription` (encrypted string) and `HubStatus.canDescribe` (0 or 1). Both must be in the Production schema before a build that writes them reaches anyone. `AlertCleanup` on the always-on Mac deletes `MotionEvent` records 30 days after the alert, only for cameras in its own list.
- `com.reolens.hasScannedNetwork` (`UserDefaults` key), bool, default false. **Device-local only.** True once a scan for cameras has finished, so the system's Local Network question is answered. Until then, iPhone and iPad scan only after a tap (`AddCameras`).
- No `cameras.json` change. `com.reolens.tvOSCredentialRemovals` (`UserDefaults` key), list of camera IDs. **Device-local only.** Removed cameras whose `CameraCredential` record may still be in iCloud. The CloudKit field `CameraCredential.camera` is encrypted JSON of `CameraCredential.Camera`: add optional fields only, never rename or remove one.
- When two devices save `cameras.json` at once, iCloud keeps the lists that lost as unresolved `NSFileVersion`s, or as `cameras 2.json` if both devices had just created the file. `CameraListPersistence` joins them by camera ID and marks a version as resolved (or deletes the renamed file) only after the joined list is saved. The age of a list doesn't matter, because the file can be the outdated one, so a removed camera may come back once (or at every launch, while a renamed file can't be deleted). A camera at an address, port and username that is already in the list isn't added again. The one in the file stays, with its ID, so a device that knew it under the other ID asks for the password again. Every read and every save must go through `CameraListPersistence`. A list that can't be read stays unresolved, so never call `NSFileVersion.removeOtherVersionsOfItem`.

Bump the suffix on any breaking field change in a future minor release; never overload an existing `_v1` field's semantics.

## 8. Swift 6 concurrency

- Use actors for shared mutable state.
- Mark cross-isolation types `Sendable`.
- Use structured concurrency (`async let`, `TaskGroup`) over unstructured `Task {}` when possible.
- Don't write `DispatchQueue.main.async` in new code. Use `@MainActor` annotations or `MainActor.run { }`.

## 9. Accessibility

- Every interactive element has a VoiceOver label.
- All text supports Dynamic Type. No hardcoded `.font(.system(size: 14))`-style absolutes for body text.
- No information conveyed by color alone — pair color with icon, label, or text weight.
- Gestures must have a non-gesture alternative. If long-press enters reorder mode, there's also a toolbar button. If drag reorders, there's also a Move Up / Move Down menu item.
- Respect `@Environment(\.accessibilityReduceMotion)` — replace bouncy/jiggle animations with static cues when it's true.

## 10. Performance

- Default to the sub-stream in grids; only main-stream when a tile is focused or expanded to single view.
- Never decode more streams than visible tiles. Pause off-screen streams.
- Be conservative on thermal/battery — RTSP decode is expensive. On iOS, surface `ProcessInfo.processInfo.thermalState` if we ever throttle.
- Profile before optimizing. Measure with Instruments, not vibes.

## 11. Logging

- `os.Logger` only. No `print()` in shipped code. (Tests may use `print` for debugging during development, but don't commit them.)
- Choose log levels deliberately: `.debug` for developer-only signal, `.info` for user-relevant events, `.error` for failures the user might see, `.fault` for invariant violations.
- Subsystems should be the bundle ID; categories should describe the subsystem (e.g. `category: "RTSP"`, `category: "iCloudSync"`).
- Credentials, tokens, full URLs with auth, or hostnames the user explicitly enters: never logged.
- **Use `LogRedaction.redact(_:)`** for any URL going through unified logging. Don't `\(url.absoluteString, privacy: .public)` — RTSP URLs embed `user:password@host`, and CGI URLs embed `token=` / `user=` / `password=` query params. The helper drops userInfo and sensitive query items while preserving the LAN host + path for diagnosis.
- **User-visible error strings must never carry URLs.** Internal log line gets the redacted URL with `privacy: .public`; user-facing message gets a status code or short error name only.
- **Raw protocol payloads** (`GetChannelstatus` / `GetEvents` JSON, Baichuan `findAlarmVideo` reply bodies, RTSP DESCRIBE / SDP bodies, hex dumps of TX/RX frames) carry hardware UIDs and other fingerprinting data — gate behind `CameraStore.developerModeIsOn`, emit at `.debug`, and mark the payload itself `privacy: .private`. Operational metadata (status code, length, count) can stay `.public` for support purposes.
- **Hostnames and subnet prefixes** are LAN-fingerprint material — `privacy: .private` for IP / hostname interpolations even though the log line stays at `.info`. Apple's unified-logging redaction handles the elision in sysdiagnose / Console.app exports.

## 12. Testing

- Use Swift Testing (`import Testing`, `@Test`, `#expect`). New tests should not be XCTest.
- 80% coverage **long-term target** on `AppShared`, `ReolinkAPI`, `ReolinkStreaming`, and `ReolinkBaichuan`. The 0.5.0 release introduced `Scripts/coverage-gate.sh` and wired it into CI. **0.6.0 flipped the gate to enforced** with a different strategy: per-target *baselines* in `Scripts/coverage-baselines.txt` rather than a single global 80% floor. CI now blocks on coverage *regression* against the baseline (with a 1 pp slack); intentional regressions require running `COVERAGE_FORCE_UPDATE_BASELINE=1 ./Scripts/coverage-gate.sh` locally and committing the updated baselines file. The 80% goal is still tracked in the script header — baselines ratchet upward as new tests land. **0.6.0 baseline is ~340 tests across 68 suites** (AppShared 13.81%, ReolinkAPI 56.47%, ReolinkStreaming 23.70%, ReolinkBaichuan 32.70%). The bar moves on every new feature.
- **XCUITest harness (added in 0.6.0)** — `AppiOS/UITests/ReolensiOSUITests.swift` covers the high-risk navigation journeys (the four tabs, Activity, Live → Add Camera, Settings → Alerts). CI runs it in an iPhone Pro Max simulator, and a failure blocks merging. New journeys should land here when they cover regressions a unit test couldn't catch.
- No real network in tests. Use fixture servers (`URLProtocol` stubs, in-process HTTP servers) or protocol-injected fakes. A simulator shares the network of its Mac, and Add Camera and setup can scan it by themselves. So launch the app with `-ReolensUITestMode 1` in every UI test and every automated run, which turns off the scan and the Bonjour search that checks the Local Network permission. It doesn't stop the app from connecting to a camera that is saved or typed, so use only made-up cameras at 127.0.0.1.
- Each test gets a fresh instance — `init`/`deinit`, no shared mutable state.
- Tests give `UserDefaults` a path in a throwaway folder, never a name: a named suite leaves a file in the developer's `~/Library/Preferences`.
- Tests must be deterministic. If a test depends on timing, it's wrong.

## 13. Versioning

- SemVer. `MAJOR.MINOR.PATCH`.
- macOS (`App/Info.plist`) and iOS (`AppiOS/project.yml`) `MARKETING_VERSION` must stay aligned. A 0.3.0 release means both platforms ship 0.3.0 — never 0.3.0 on macOS and 0.2.9 on iOS. **CI-enforced** as of 0.5.0 via `Scripts/check-versions.sh`, which runs in both `ci.yml` (on every PR) and `release.yml` (as the first step before signing).
- Every release lands as a `## [X.Y.Z]` section in `CHANGELOG.md` following Keep-a-Changelog, with `Added` / `Changed` / `Fixed` / `Removed` subsections.

## 14. Commit & PR conventions

- Conventional commits: `feat:`, `fix:`, `refactor:`, `docs:`, `test:`, `chore:`, `perf:`, `ci:`.
- Subject line under 70 characters. Body explains the *why*.
- PRs reference the originating issue when there is one.
- PRs touching auth, network, credentials, or sync MUST include a "Security" section explicitly stating what was reviewed.

## 15. Agent usage

Default to delegating to subagents for parallel exploration. Specifically:

- `planner` — new features, refactors, anything where the design isn't obvious.
- `tdd-guide` — bug fixes, write the failing test first.
- `code-reviewer` — after writing code, before committing.
- `security-reviewer` — before tagging any release, plus any PR touching auth/network/credentials.
- `Explore` — broad codebase research that would take more than 3 lookups.

Subagents protect the main context window and parallelize work. Use them.

## 16. Widgets & Live Activities (added in 0.5.0)

The WidgetKit and ActivityKit extensions are special-purpose bundles with significantly tighter constraints than the main app. Codifying the rules here so they don't get bent by accident.

**Data flow:**

- Extensions read from the App-Group container `group.com.reolens.Reolens` only — see [Sources/AppShared/SharedContainer.swift](Sources/AppShared/SharedContainer.swift) for the canonical I/O paths.
- The main app writes; extensions read. Atomically. Never the other way around.
- The container is **device-local**, never CloudKit-synced. Cross-device widget consistency relies on each device's main app publishing locally; nothing fans out via iCloud.

**Forbidden inside widget / activity extensions:**

- No network. The extensions don't have a `com.apple.security.network.client` entitlement (App Group access is filesystem-only).
- No Keychain reads — both because we don't want widgets touching credentials and because synchronizable Keychain items aren't reachable from extension processes anyway.
- No CloudKit. No camera traffic. No Reolink RTSP / CGI. If the extension needs data, the main app pre-publishes it.
- No `print()` or `os_log` of host names, IPs, or credentials — same logging rules as the main app (§11), enforced by review.

**Live Activity lifecycle (updated in 0.5.1):**

- One activity **per hub** (not per camera). A fresh fire on the **same hub** *merges* into the existing activity — dedup `aiTags`, bump `coalescedCount`, refresh `lastUpdatedAt`. Activities never stack; previous-per-camera replacement semantics from 0.5.0 are gone.
- 8-hour stale-date window (was 4h in 0.5.0). `SharedContainer.purgeStaleActivityAssets()` still runs on every activity start to keep the trigger-frame directory bounded.
- `Activity.request(... pushType: .token)` opts the activity in to APNs push updates; iOS hands us a token via `for await tokenData in activity.pushTokenUpdates`, which `MotionEventActivityController` forwards to `LiveActivityPushTokenRegistry`. **0.7.0:** those tokens are for diagnostics only — Reolens has no push provider (§5). Activities are updated by the local `update(...)` path: the device's own Baichuan events, and — new in 0.7.0 — relayed `MotionEvent`s from the Hub, applied locally by `LiveActivityRelayUpdater` in the silent-push handler. `EventNotifier.liveActivityBridge` must be assigned at launch (`AppDelegate.didFinishLaunchingWithOptions`) or no activity starts at all.
- `relevanceScore` is recency-decayed (linear over the stale window) so Dynamic Island prefers the currently-active hub when multiple activities are running.

**Why this matters:** widgets and Live Activities run in user-visible OS-managed surfaces (Home Screen, Lock Screen, Dynamic Island). A leaked URL or credential here is visible system-wide. The constraints above are deliberate and non-negotiable. AGENTS.md §3, §5, §11 all apply double in this directory.

---

## How to add to this file

This is a living document. If you find yourself making the same judgment call twice, codify it here. Keep entries short and concrete. The goal is fewer, sharper rules — not exhaustive checklists.
