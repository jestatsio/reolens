# AppTVOS — Apple TV viewer library

Everything in the Reolens Apple TV app except its `@main` shell
(`AppiOS/TVOS/TVApp.swift`). It depends only on `ReolinkAPI` and
`ReolinkStreaming`, **never on `AppShared`**, which doesn't build for tvOS.

## Scope

Live view only: a grid of cameras, and one camera full screen. No
recordings, PTZ or settings. Those stay on iPhone, iPad and Mac. No
notifications either: tvOS can't keep a connection open in the background.

## How it gets the cameras

tvOS has no iCloud Drive, so the TV can't read the `cameras.json` file that
the other apps share. iCloud Keychain doesn't reach it either. Both the
camera list and the passwords come from CloudKit:

1. The iPhone or Mac app writes one `CameraCredential` record per camera to
   the user's private CloudKit database, if the user turned sharing on. The
   password, and the camera's name, address and user name, are in encrypted
   fields.
2. `TVCloud.fetch` reads every record.
3. `TVCameraStore` keeps them **in memory only** (AGENTS.md §4) and decides
   what the screen shows. It clears them when the user signs out of iCloud
   or changes accounts. A record from 0.10 has a password but no camera
   details, so it isn't shown.
   It looks again about once a minute, also while a picture is open, and
   every 10 seconds while there are no cameras.
4. `TVCloud.channels` signs in to every shared camera to learn whether it's a
   Home Hub or NVR. If it is, each of its cameras gets its own tile. The
   repeat asks a camera again if it has new details, couldn't be reached or
   answered with an error. One that refused the password is left alone,
   because cameras lock an account after a few refused sign-ins. It is asked
   again after Try Again, or when the app opens at least five minutes later.
5. `TVLiveFullscreenView` plays live video with
   `ReolinkStreaming.LiveVideoPlayer`. After a failure it starts over by
   itself after 10 seconds, but never after a refused password. That waits for
   new details or Try Again, also after Home or an iCloud account change. A
   camera that doesn't answer the login is tried once more by itself, one
   minute later. After that, only Try Again, new details or a picture start
   this anew, or opening the camera again. Going Home and back then sends no
   further login.

The record format is shared code: `Sources/ReolinkAPI/CameraCredential.swift`.
The iPhone and Mac apps don't write the camera details yet, only the
password. They start once the `camera` field is in CloudKit Production
(task 5 in `docs/0.11.0-stage-8-plan.md`). Until then the TV finds no cameras.

## Testing

`swift test --filter AppTVOSTests` runs on a Mac, with no iCloud account and
no network. A few tests talk to a made-up camera on 127.0.0.1. The iCloud
requests in `TVCloud`, and the screens, need a real Apple TV.
The app target is `ReolensTVOS`, generated from
`AppiOS/project.yml` by XcodeGen.
