# Features

What Reolens does, by topic. The [README](../README.md) has the short
version, [CHANGELOG.md](../CHANGELOG.md) the history.

Mac, iPhone and iPad have the same features unless a line says otherwise.
[Apple TV and Apple Watch](#apple-tv-and-apple-watch) show a part of them.

## Getting started

- **Setup leads to live video.** Reolens looks for Reolink cameras, hubs and
  NVRs on your network and lists them by name. Choose several, and it signs
  in to all of them with one password.
- **Cameras with their web access off work, too.** Newer firmware ships that
  way. Reolens then uses the camera's own protocol (Baichuan, port 9000) for
  live video, talk, alerts and moving the camera. Recordings, still pictures
  and the camera's own settings need web access.
- **A demo home** shows the app with invented cameras. It needs no camera
  and saves nothing.
- **A camera that moved** to another address keeps its name, password and
  settings with "Change Address…".

## Live

- **All cameras at once,** in an adaptive grid, with one large picture, or
  2 × 2 to 5 × 5. Drag to rearrange, and rotate a camera that hangs sideways.
- **Hardware-decoded video** (H.264 and H.265), with zoom up to 4x. On iPhone
  and iPad also Picture in Picture.
- **Controls over the video** that fade out: one round pad moves the camera
  in up to eight directions, next to zoom, focus and talk. If a camera says
  what it can do, only those controls are shown.
- **Talk** through cameras that have a speaker.
- **Battery cameras** wake when you open them.
- **Windows.** Any camera opens in its own window on Mac and iPad. On a
  folded iPhone with iOS 27.1, video is on one half and the controls on the
  other.

## Recordings

- **Each day as pictures,** sorted by the time of day, for one camera or all
  of them, with one calendar and one filter for people, vehicles, animals
  and more.
- **A clip opens large.** Its details are beside it on the Mac, and one tap
  away on iPhone and iPad. Its timeline marks every detection.
- **Search in your own words:** "vehicles yesterday at the driveway". Fixed
  rules on your device read the type, date and camera.
- **Follow the Action** plays one camera after another, wherever
  something moved next, over a shared timeline.
- **Bookmarks** keep a clip on your device for watching offline.
- **Save or share** a clip as an MP4.

## Alerts and activity

- **Alerts with a picture** when a camera sees a person, vehicle, animal or
  other motion. A tap opens the recording, or live video for a new alert.
- **Always-on Mac.** One switch lets a Mac that stays on watch your cameras
  and send alerts to your iPhone and iPad, through your own private iCloud.
- **Activity** lists the alerts, also those that were held back and why.
  Filter them by camera, by status, or by where they came from.
- **You choose** which cameras alert you, and what for. A daily summary counts
  the alerts this device got the day before.
- **Schedules and privacy zones** in each camera's settings: when it records,
  when motion counts, and which parts of the picture are blacked out, live
  and in recordings.

## AI Descriptions (Beta)

Off until you turn it on. Apple's model on your own Mac, iPhone or iPad then
describes in a sentence what an alert or an open clip shows. No picture goes
to a cloud model. The sentences are also in search and today's summary, and
they can be found in Spotlight.

It needs a device with Apple Intelligence. What is stored where is in
[SECURITY.md](../SECURITY.md).

## Around the system

- **Widgets:** several cameras, one camera, the last motion and the daily
  summary. A control in Control Center opens a camera.
- **Live Activities** on iPhone and iPad while a camera sees motion, on
  iPhone also in the Dynamic Island.
- **Shortcuts and Siri:** open a camera, show today's events, mute a camera's
  alerts.
- **iCloud** keeps your camera list and layout the same on all your devices.
  Passwords stay on each device unless you turn on "Share camera passwords".

## Apple TV and Apple Watch

- **Apple TV** plays a camera you choose live, full screen. It gets the cameras
  from your iPhone, iPad or Mac when "Share camera passwords" is on.
- **Apple Watch** shows the latest picture of each camera and the motion of the
  last 24 hours, sent by your iPhone. It doesn't connect to a camera.

## For developers (Mac)

Turn on **Developer Mode** in Settings > Advanced first.

- **Local API:** list cameras, take snapshots, move a camera, search and
  save recordings, watch live, and follow alerts as they happen. It stays on
  that Mac unless you open it to your network, and needs a token. It can also
  call up saved positions and start patrols. See [docs/api](api/README.md).
- **`reolens-cli`** does the same in Terminal. `reolens-cli mcp-server` offers
  it to Claude Code, Codex, Cursor and other AI agents, except for alerts as
  they happen. An agent can get a token that only lists cameras and takes
  snapshots, and recordings only if you allow it. See [cli-mcp.md](cli-mcp.md).
