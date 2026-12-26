# App Store Connect Submission Packet — iOS & iPadOS (`0.11.0`)

Internal submission guide for Reolens's first public App Store release (iPhone and iPad solo first; bundle ID `com.reolens.Reolens`). Excluded from GitHub Pages via `docs/_config.yml`.

---

## 1. App Information & Version Metadata (iOS / iPadOS)

| Field | Value | Limit / Check |
|---|---|---|
| **App Name** | `Reolens` | 7 / 30 chars (no third-party trademarks) |
| **Subtitle** | `Your home cameras, live` | 23 / 30 chars (no third-party trademarks) |
| **Primary Category** | `Photo & Video` | — |
| **Secondary Category** | `Utilities` | — |
| **Copyright** | `2026 J&E Stats` | — |
| **Privacy Policy URL** | `https://reolens.io/privacy` | Must return HTTP 200 before clicking Add for Review |
| **Support URL** | `https://reolens.io/support` | Must return HTTP 200 before clicking Add for Review |
| **Marketing URL** | *(leave blank during initial review)* | Set `https://reolens.io` once PR #184 goes live (current site still advertises TestFlight beta / iOS 26+) |
| **Pricing** | `Free` | Owner selects available countries/regions |

### Promotional Text (133 / 170 chars)

```text
Watch your cameras live, browse motion alerts with snapshots, and follow a whole day in one player. Free, with no account and no ads.
```

### Keywords (97 / 100 bytes — zero third-party trademarks)

```text
security,ip camera,nvr,rtsp,cctv,surveillance,motion,alert,recording,timeline,ptz,doorbell,viewer
```

*(Deliberately excludes `reolink`, `baichuan`, and any competitor brand names per Guidelines 2.3.7 and 5.2.1.)*

### Description (iOS / iPadOS — paste verbatim)

```text
Reolens is an independent app for Reolink cameras, hubs, and recorders on iPhone and iPad. It connects directly to devices on your own network—no account, no cloud relay, no ads, and no tracking.

WATCH LIVE
View every camera in an adaptive grid, or tap any feed for full-screen live video with pinch-to-zoom and Picture-in-Picture. On iPad, open cameras in dedicated windows side by side. Pan, tilt, zoom, focus, and use two-way talk where your camera supports them.

ACTIVITY & RECORDINGS
Activity collects motion and AI detection alerts across all of your cameras with snapshots. Recordings lets you browse clips by day, search across recent days on-device, bookmark clips for offline viewing, and save snapshots and clips directly to Photos.

FOLLOW THE ACTION
Watch motion events move across your home in a single player. Follow the Action plays clips from one camera to the next in chronological order wherever movement occurred next.

WIDGETS & LIVE ACTIVITIES
Keep an eye on your cameras from the Home Screen, Lock Screen, and Control Center with snapshot, multi-camera, last-motion, and overnight-digest widgets. Live Activities keep active motion alerts visible on the Lock Screen and Dynamic Island.

PRIVATE BY DESIGN
- No developer account, no third-party servers, no ads, and no analytics.
- Live video, audio, and recordings travel directly between your cameras and your device.
- Your camera list and display preferences sync through your own iCloud Drive.
- Camera passwords stay in your device's Keychain by default; iCloud Keychain sharing is strictly opt-in.

TRY IT WITHOUT A CAMERA
Launch Reolens and tap Try a Demo to explore live feeds, Activity, Recordings, and Follow the Action using built-in sample cameras.

WHAT YOU NEED
- iPhone or iPad running iOS 27 or iPadOS 27 or later.
- A compatible Reolink camera, NVR, or Home Hub reachable on your local network (or over your own VPN when away from home).

Reolens is an independent third-party app made by J&E Stats and is not affiliated with, sponsored by, or endorsed by Reolink. Reolink is a trademark of its respective owner.
```

---

## 2. App Privacy ("Data Not Collected")

Select **No, we do not collect data from this app** in App Store Connect → App Privacy. Under [Apple's App Privacy definition](https://developer.apple.com/app-store/app-privacy-details/), data is only "collected" when transmitted off the device in a way that allows the developer or a third-party partner to access it.

| Data | Where it goes | Why it is not "collected" |
|---|---|---|
| Live video, two-way audio, recordings, snapshots | Directly between the user's own camera and device on LAN/VPN | No developer or third-party server ever receives it. |
| Camera list, bookmarks, muted cameras, alerts | User's own private iCloud Drive / CloudKit private DB | Encrypted and stored in the user's Apple Account; J&E Stats cannot access it. |
| Camera passwords | Device-local Keychain (or opt-in iCloud Keychain) | Never leaves the user's device or personal iCloud Keychain. |
| Local diagnostics log, search history, recording index | On-device storage only | Leaves the device only if the user manually copies and shares it. |
| Crash reports & aggregate install counts | Apple App Store / TestFlight opt-in diagnostics | Apple-provided platform metrics do not require developer App Privacy disclosure. |
| Location, contacts, identifiers, purchases, tracking | Not used | Absent from the app; `NSPrivacyTracking` is `false`. |

Required Reason API manifests (`PrivacyInfo.xcprivacy`) are bundled in `Reolens.app`, `ReolensiOSWidgets.appex`, and `ReolensiOSNotificationService.appex` declaring `UserDefaults` (`CA92.1`, `1C8F.1`) and `FileTimestamp` (`C617.1`).

---

## 3. Age Rating (`4+`)

- All violence, mature, profanity, gambling, alcohol/tobacco/drugs, medical, and horror questions: **None**.
- Unrestricted web access: **No**.
- User-generated content shared with other users / social messaging: **No** (two-way audio speaks only to the user's own local camera).
- Advertising / contests / location sharing: **No**.
- Expected rating: **4+**.

---

## 4. Export Compliance Facts

`ITSAppUsesNonExemptEncryption` is intentionally not hardcoded yet so you can settle the export compliance declaration in App Store Connect (and then set the key if exempt):

- **Standard OS encryption:** HTTPS/TLS and Apple CloudKit via system frameworks.
- **Standard algorithms via Apple frameworks:** AES-128-CFB and MD5 via CommonCrypto and CryptoKit (`Sources/ReolinkBaichuan/Wire/Encryption.swift`), required solely to authenticate with and decode local camera traffic.
- **Legacy local protocol scrambling:** Fixed-key 8-byte XOR scrambling (`BCEncrypt`, public key in source) expected by older camera firmware during local LAN login.
- **Decision for owner:** Confirm on Apple's Export Compliance form whether the fixed-key XOR local protocol requires standard encryption documentation or qualifies as exempt under Apple's [export compliance guidance](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/).

---

## 5. App Review Information & Review Notes (paste verbatim)

**Sign-in required:** No (the app includes a built-in Demo Home requiring no account or hardware).

```text
HOW TO TEST WITHOUT CAMERA HARDWARE (DEMO HOME)
Reolens connects to local IP cameras on a user's home network, so we included a self-contained Demo Home with procedural sample video so you can test every screen without hardware:

1. Launch Reolens on iPhone or iPad to see "Welcome to Reolens".
2. Tap "Try a Demo".
3. Live tab: view the 4 live sample camera feeds (Front Door, Driveway, Backyard, Garage). Tap Driveway to open the single-camera detail view and camera controls.
4. Activity tab: browse sample motion and AI detection alerts with thumbnails.
5. Recordings tab: browse sample daily recordings and tap "Follow the Action" (toolbar button) to test the multi-camera chronological motion player. Tap Close when finished.
6. Settings tab: shows the Demo notice alongside direct Privacy Policy and Support links and the non-affiliation notice.
7. Tap "Leave Demo", then tap "Skip Setup", and open Settings -> About to inspect the full Privacy Policy link, Support link, version info, and trademark/non-affiliation notice.

INDEPENDENT CLIENT & LOCAL NETWORKING (GUIDELINES 4.1, 5.2.1, 5.2.2)
Reolens is an independent, open-source third-party client made by J&E Stats and is not affiliated with, sponsored by, or endorsed by Reolink. It connects strictly over the user's own local network (LAN or user-managed VPN) directly to camera hardware the user owns using standard and local camera protocols (HTTP/HTTPS, RTSP, local port 9000). Reolens never connects to Reolink cloud servers, accounts, or third-party web services.

PERMISSIONS & BACKGROUND MODES
- Local Network & NSAllowsLocalNetworking: Local IP cameras and recorders on home networks frequently serve plain HTTP or self-signed HTTPS. Reolens connects only to camera addresses the user explicitly discovers or adds.
- Background Audio (UIBackgroundModes: audio): Supports Picture-in-Picture and continuous live audio monitoring from a user's camera when switching apps.
- Remote Notifications (UIBackgroundModes: remote-notification): Receives silent CloudKit pushes from the user's own private iCloud database so motion alerts stay synchronized across the user's Apple devices without any developer server.
- Microphone & Add-Only Photos: Microphone is used solely for push-to-talk audio to the user's camera; Photos uses add-only permission solely when the user saves a snapshot or clip to Photos.
```

---

## 6. Verified App Store Screenshots (`build-shots/app-store/`)

Regenerate anytime with `bash Scripts/ios-store-shots.sh` (validated by `sips` for exact dimensions and `hasAlpha=no`):

### iPhone 6.9" Display (`1320 × 2868`, JPEG, no alpha)
1. `build-shots/app-store/01-iphone-live.jpg` — Live multi-camera grid
2. `build-shots/app-store/02-iphone-camera.jpg` — Single camera detail view with PTZ & talkback controls
3. `build-shots/app-store/03-iphone-activity.jpg` — Activity motion alert feed with snapshots
4. `build-shots/app-store/04-iphone-recordings.jpg` — Recordings daily summary and clip grid
5. `build-shots/app-store/05-iphone-follow.jpg` — Follow the Action multi-camera timeline player

### iPad 13" Display (`2752 × 2064` landscape, JPEG, no alpha)
1. `build-shots/app-store/01-ipad-live.jpg` — Split-view sidebar and Live multi-camera grid
2. `build-shots/app-store/02-ipad-camera.jpg` — Single camera view with floating controls over video
3. `build-shots/app-store/03-ipad-activity.jpg` — Activity motion alert feed
4. `build-shots/app-store/04-ipad-follow.jpg` — Follow the Action multi-camera timeline player

---

## 7. Owner Submission Checklist (Ordered)

1. **CloudKit Production schema (required before tagging):** In [CloudKit Console](https://icloud.developer.apple.com) for `iCloud.com.reolens.Reolens` → Production → Schema, confirm `MotionEvent.aiDescription` (String, **Encrypted**), `MotionEvent.timestamp` (Queryable & Sortable), `HubStatus.canDescribe` (Int64), and `CameraCredential.camera` (Bytes, **Encrypted**) are deployed.
2. **Merge the live-site compliance PR into `main`:** Confirm GitHub Pages deploys and all three return HTTP 200:
   - `https://reolens.io/` (headline says `"A native app for your Reolink cameras."`, not `"One Reolink app..."`)
   - `https://reolens.io/privacy`
   - `https://reolens.io/support`
   Also verify Cloudflare settings for `reolens.io` (Web Analytics off, AI Labyrinth off, Always Use HTTPS on).
3. **Merge this compliance PR into `rc/0.11`**, complete your real-device smoke check, and push the release tag (e.g., `v0.11.0-beta.3` for final beta check, then `v0.11.0` for submission) so `.github/workflows/release.yml` archives, signs, and uploads the hardened iOS build to App Store Connect.
4. **Configure iOS `0.11.0` in App Store Connect:**
   - Select the newly uploaded iOS build and answer the Export Compliance prompt (Section 4).
   - Paste App Information, Subtitle, Promotional Text, Keywords, Description, URLs, and Copyright from Section 1.
   - Upload the 5 iPhone (`1320 × 2868`) and 4 iPad (`2752 × 2064`) screenshots from `build-shots/app-store/` (Section 6).
   - Complete App Privacy (`Data Not Collected`, Section 2) and Age Rating (`4+`, Section 3).
   - Confirm Agreements and EU Digital Services Act (DSA) trader status under Business.
   - Paste App Review Notes from Section 5 and enter your Reviewer Contact details (name, phone, email).
   - Set **Version Release** to **Manually release this version** so approval waits until you are ready to flip PR #184 and publish the GitHub Release.
5. **Click Add for Review.**
