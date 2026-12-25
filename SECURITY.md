# Security policy

Reolens handles live video feeds from users' own security cameras and
the credentials needed to authenticate to those cameras. We take
security reports seriously.

## Reporting a vulnerability

**Please do not file a public GitHub issue for security problems.**

Use one of these private channels instead:

1. **GitHub Security Advisories (preferred).** Open a draft advisory:
   https://github.com/jestatsio/reolens/security/advisories/new
   This keeps the discussion private until a fix is published.
2. **Email.** `security@reolens.io`. Include "Reolens security" in
   the subject. If you want to PGP-encrypt, ask in your first message
   and we'll share a key.

What to include in your report:

- A clear description of the issue and its impact (what an attacker
  could achieve).
- Reproduction steps. Minimum viable repro: app version, OS version,
  Reolink device model + firmware version, and the exact actions
  that trigger the vulnerability.
- Suggested mitigation if you have one (welcome but not required).

## Response timeline

- **48 hours** — first acknowledgment that we received the report.
- **7 days** — initial triage with a CVSS-style severity assessment
  and a rough fix timeline.
- **30 days** — fixed and released for issues we've confirmed as
  reproducible, unless the fix requires upstream coordination (e.g.
  a Reolink firmware change) — in which case we'll tell you the new
  ETA.

We'll keep you posted at each step and credit you in the
[`CHANGELOG.md`](CHANGELOG.md) entry for the fix, unless you'd rather
stay anonymous.

## What we consider a security issue

In scope:

- Credential exposure (host, username, password, session token) via
  logs, crash reports, sync, telemetry, or any output Reolens
  produces.
- Authentication bypass against Reolink devices.
- Local-network attacks against the app itself (e.g. malformed RTSP
  packets crashing the player, certificate-validation bypasses).
- Privilege escalation on the host OS via the app's entitlements.
- Tampering with the App Store distribution.
- Privacy regressions: Reolens making network calls to anywhere other
  than your Reolink devices, iCloud, or Apple's own services. While it
  looks for cameras, it also asks each address on the local network,
  without a login.
- iCloud sync schema regressions that would expose camera passwords
  to other devices, without the user having turned on sharing.
- **App Group container leakage (0.5.0).** Widgets and the Live
  Activity extension read snapshots and recent motion-event metadata
  from `group.com.reolens.Reolens`. Any path that lets data outside
  of (a) recent snapshot JPEGs, (b) recent motion-event metadata,
  (c) daily digest records, (d) the alert log, (e) the recording search
  index, (f) AI descriptions, or (g) small settings and delivery notes
  shared with the notification extension into that container, or that
  lets the widget or Live Activity extension write *back* to it, is in
  scope.
- **CloudKit motion-event relay regressions.** The relay publishes
  to the user's private CloudKit database. Any change that increases
  the per-record payload beyond the documented `MotionEvent` /
  `MotionEventRecordID` shape, that bypasses the per-camera rate
  limit, or that publishes after the multi-account guard has fired
  is in scope.
- **AI description leakage (0.11.0).** A description says what the
  picture of an alert or a clip shows. Any path that puts the text
  anywhere other than (a) the encrypted field
  `MotionEvent.aiDescription` in the user's private CloudKit database,
  (b) `event-descriptions.v1.json` in the App Group, (c) Spotlight's
  index on the device, (d) the Mac's Local API, for a client with its
  token, or (e) the alert and the screens that show it, is in scope. So is a picture that leaves the
  device to be described, a description that a locked device shows in
  search, and text that stays on a device after AI Descriptions was
  turned off, once the app has run there. Alerts that were already
  delivered are the exception: they keep their text until they are
  cleared.
- **Apple Watch and Apple TV (0.11.0).** The Watch app gets names,
  times, what was detected and small pictures only. Apple TV keeps passwords in memory only. A
  password, address or user name that reaches the Watch, or that the TV
  writes to a file, `UserDefaults` or a log, is in scope.
- **Live Activity push token leakage (0.5.1).**
  `LiveActivityPushTokenRegistry` persists per-activity APNs tokens
  to the iCloud Drive ubiquity container
  (`live-activity-tokens_v1.json`), or to `Documents/Reolens` on the
  device when iCloud Drive is off. Tokens are tied to specific
  Activity IDs and rotate when iOS tears down and rebuilds the
  activity. Any path that (a) logs the raw token at any level,
  (b) writes the token outside these designated files, or (c)
  serializes anything beyond `activityID + cameraID + pushTokenHex
  + issuedAt` is in scope. Token storage anywhere else
  (e.g. into `cameras.json`, `UserDefaults`, or the App Group) is
  a regression.
- **Background bookmark-download payload widening (0.5.1).** The
  background URLSession at identifier `com.reolens.bookmarkDL`
  downloads recording clips to
  `Application Support/Reolens/bookmarks/<bookmarkID>.mp4`. The
  source URL embeds the user's CGI token; if the
  `task.taskDescription` (used to bind a task back to a bookmark
  on relaunch) ever carries anything other than the bookmark UUID,
  or if downloaded files land outside the designated directory, or
  if cellular access is allowed without the explicit
  `BackgroundDownloadPreferences.allowCellular` opt-in being true,
  that's in scope.
- **Per-camera notification-mute state.**
  `com.reolens.mutedCameraNotifications` is a synced `[UUID-string]`
  set. Any path that carries additional fields (e.g. timestamps,
  hostnames) or that publishes anything beyond a UUID list is in
  scope. The `NSUbiquitousKeyValueStore` value is plaintext-readable
  by anyone signed into the same Apple ID — by design — but it must
  never carry credentials or hostnames.

Out of scope:

- Issues in Reolink firmware itself — report those to Reolink.
- Issues that require a malicious app already running on the user's
  device with the same entitlements as Reolens.
- Theoretical issues without a concrete impact assessment (e.g. "you
  should use longer keys").
- Social engineering of the maintainers.

## Architectural baseline

Reolens enforces these properties at the architectural level. A bug
report alleging any of them is broken is automatically in scope:

1. **By default, camera passwords never leave the device.** They live
   in Keychain with `kSecAttrSynchronizable: false`; they are not written to
   `cameras.json`, `UserDefaults`, logs at any level, or any network
   payload other than signing in to the specific Reolink device. An
   encrypted backup or a direct transfer to a new device takes them
   along. The user can opt in to one exception, off by
   default: "Share camera passwords". It shares them with the user's
   iPhone, iPad and Mac through iCloud Keychain, and with their Apple TV
   through encrypted fields in their private iCloud (CloudKit) database.
   The Apple TV copy also has each camera's name, address and user name,
   encrypted too. Turning it off keeps the passwords on the device,
   leaves the shared copies in iCloud Keychain, and deletes the Apple TV
   copy. That needs a connection. If it fails, Settings offers Remove.
   The switch is for one device: another one that still shares uploads
   the Apple TV copy again.
2. **iCloud sync carries metadata only.** `cameras.json` contains
   display name, host, port, username, how the camera is reached, its
   Reolink UID, its certificate fingerprint and display settings such as
   grid layout, channel order and rotations — never a password.
3. **No third-party analytics, no remote crash reporting.** The app
   talks to your Reolink devices, iCloud, and Apple's TestFlight /
   App Store. While it looks for cameras, it also asks each address on
   the local network, without a login. That's it.
4. **Drag and intent payloads carry IDs, never credentials.** The
   `com.reolens.channelDrag`, `com.reolens.deviceDrag`, and App
   Intents `OpenCameraIntent` and `OpenControlCameraIntent` paths all
   transport only UUIDs / channel integers.
5. **Widget / Live Activity extensions are filesystem-only.** They
   have no `com.apple.security.network.client` entitlement and no
   Keychain access. Their only data source is the
   `group.com.reolens.Reolens` App Group container, which is
   device-local and never CloudKit-synced. AGENTS.md §16 codifies
   the full constraint set.
6. **On-device-only AI.** AI descriptions, off by default, use Apple's
   on-device model, on the user's own Mac, iPhone or iPad. The picture
   is never sent to a cloud model, including Apple's Private Cloud
   Compute. An alert's sentence reaches the user's other devices in an
   encrypted field of their private CloudKit database. A clip's sentence
   never goes to iCloud. On a Mac, a client of the Local API with its
   token can read both. Nothing else in the app uses a model.
7. **Live Activity push channel is opt-in-by-OS.**
   `pushType: .token` tells iOS to issue a push token for the
   activity; the OS decides whether to honor it. Reolens has no
   server and sends no pushes, and the registry is only for diagnostics.
   The app itself updates the activity, from the camera's own events or
   from an alert that the always-on Mac sent through iCloud.

What the camera's own protocols can't protect: with HTTP, the web login
sends the password unencrypted over the local network. HTTPS protects the web
connection, and Reolens checks the camera's certificate there. It doesn't
cover live video (RTSP) or Reolink's own protocol on port 9000. Those send a
hash instead of the password, and a device in the camera's place could use it
to guess a weak one. Use a long password for your cameras.

See [`AGENTS.md`](AGENTS.md) for the full engineering principles.

## Disclosure

Once a fix is released:

- The fix lands in a tagged release with the security note in
  `CHANGELOG.md`.
- The GitHub Security Advisory is published with the CVE if one was
  assigned.
- Reporters who consent are credited by name (or handle, or
  anonymously, as preferred).

## Supported versions

| Release | Minimum system                                             | Status                                                      |
|---------|------------------------------------------------------------|-------------------------------------------------------------|
| 0.11.x  | macOS 27 / iOS 27 / iPadOS 27 / tvOS 26 / watchOS 11       | **Current.** Receives all security fixes and feature work.  |
| 0.4.x   | macOS 14 / iOS 18 / iPadOS 18                              | **Security backports only**, for systems before 26.         |
| other   | various                                                    | End of life. No backports.                                  |

Security fixes for 0.10.x ended with the release of 0.11.0. A security fix that applies to 0.4.x lands on `main` first and is then brought to a release branch made from the last 0.4 tag.

Outside this support matrix, we will not backport.
