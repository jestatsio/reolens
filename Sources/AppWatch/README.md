# AppWatch — Reolens companion watchOS library

The Watch app shows what the iPhone sends it: a list of cameras with their
latest pictures, and motion events from the last 24 hours. It never talks to
a camera, and stores nothing.

## Where the data comes from

The iPhone app builds one [`WatchPayload`](../ReolinkAPI/WatchPayload.swift)
and sends it with WatchConnectivity's `updateApplicationContext`, under
`WatchPayload.contextKey`. The system keeps the latest package and delivers it
when the Watch app next runs, and each package replaces the one before, so a
removed camera disappears without a delete message.

The package holds names, times, detection labels and small JPEG pictures.
**Never add a password, address, user name or hardware id.** `encoded()` keeps
it under `WatchPayload.sizeLimit` by dropping pictures from the end of the
list; every camera stays.

Notifications reach the Watch without any of this: iOS forwards them.

## The Xcode target

`ReolensWatch` is defined in [project.yml](../../AppiOS/project.yml) and
links the `AppWatch` product from [Package.swift](../../Package.swift).
To build it:

```sh
cd AppiOS && xcodegen generate && cd ..
xcodebuild -project AppiOS/ReolensiOS.xcodeproj -scheme ReolensWatch \
  -destination 'generic/platform=watchOS' CODE_SIGNING_ALLOWED=NO build
```

- **Not embedded in the iPhone app yet.** An embedded Watch app needs its
  own signing profile, and iPhone releases would fail without one.
- **No capabilities.** The target has no entitlements file.

A simulator can't show a filled list: nothing can send to it.

## Not included

Live video, recording playback and complications.

## Files

- `WatchModel.swift` — the latest package, and which events are recent.
- `WatchReceiver.swift` — the `WCSession` delegate that feeds the model.
- `WatchRootView.swift` — owns the model and starts the receiver.
- `WatchCameraListView.swift` — camera rows: picture, name, last motion.
- `WatchLiveView.swift` — one camera's latest picture.
- `WatchRecordingsView.swift` — the "Recent Events" list.
