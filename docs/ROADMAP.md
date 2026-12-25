# Roadmap

What may come after 0.11, and what won't. The order can change with what
people ask for. What has shipped is in [CHANGELOG.md](../CHANGELOG.md), the
plan for 0.11 in [0.11.0-plan.md](0.11.0-plan.md).

## Left out of 0.11

- **Lights and siren.** Each needs a model of the camera's command that was
  tested on a real camera. Then the app, the Local API, `reolens-cli` and the
  AI agent tools get it together. Image settings, users, Wi-Fi and firmware
  updates of a camera are in the same group.
- **Doorbell calls.**
- **HomeKit.** It needs a certification that Reolens doesn't have.
- **Several recordings side by side,** playing the same moment.
- **Full setup on Apple TV.** Today the cameras come from another device.
- **Alerts for AI agents.** The MCP server only answers questions. Alerts as
  they happen are in the Local API and in `reolens-cli events`.
- **Signed downloads of `reolens-cli`.** They need a Developer ID certificate.
  Until then, the first start needs one extra command.
- **Snapshots, recordings and settings of cameras with their web access off.**
  Live video, talk, alerts and moving the camera work today.

## Under consideration

- **Save several recordings at once.**
- **Your own keyboard shortcuts** on the Mac.

## Always in progress

- **Accessibility:** VoiceOver, the largest text sizes and contrast on every
  screen.
- **Time to first video.** How to measure it is in
  [perf-baselines](perf-baselines/README.md). Measurements on real devices
  are still missing.
- **Test coverage.** `Scripts/coverage-gate.sh` stops a change that lowers one
  of the four main libraries by more than one percentage point.
- **Smaller files.** `CameraStore`, `EventNotifier` and `CameraSession` are
  the largest ones left.

## Won't do

- **Telemetry.** Diagnostics stay on the device
  ([AGENTS.md](../AGENTS.md) §5).
- **Other camera brands.** Reolens is made for Reolink.
- **Servers of our own.** Alerts between devices use the user's private
  iCloud. This also rules out real push updates for Live Activities.
- **Access from outside through us or an open port.** Use an overlay network
  such as Tailscale, see [remote-connectivity.md](remote-connectivity.md).
