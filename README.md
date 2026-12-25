<div align="center">
  <img src="docs/assets/icon-256.png" alt="" width="112" height="112">

# Reolens

Your Reolink cameras, as a real Apple app.<br>
For Mac, iPhone, iPad, Apple TV and Apple Watch.

[TestFlight](https://testflight.apple.com/join/c815tbVE) · [reolens.io](https://reolens.io) · [Help](https://reolens.io/support)

</div>

<picture>
  <source srcset="docs/assets/site/live-dark.jpg" media="(prefers-color-scheme: dark)">
  <img src="docs/assets/site/live-light.jpg" alt="The cameras of the demo home live in a grid on the Mac">
</picture>

<sub>The demo home that comes with the app.</sub>

See every camera at once, find what happened, and get alerts with a picture.
Reolens talks straight to your cameras on your own network: no Reolens server,
no account, no tracking.

## Install

Get it from [TestFlight](https://testflight.apple.com/join/c815tbVE). It's
free. You need macOS 27 on a Mac with Apple silicon, iOS 27 or iPadOS 27, and a
Reolink camera, hub or recorder.

## Read more

- [Features](docs/FEATURES.md): everything Reolens does
- [Command line and AI agents](docs/cli-mcp.md), and the [Local API](docs/api/README.md) behind them
- [Watching from away](docs/remote-connectivity.md), without opening your network
- [What's new](CHANGELOG.md) and [what's next](docs/ROADMAP.md)
- [Security](SECURITY.md) and [privacy](https://reolens.io/privacy)
- [Help build it](CONTRIBUTING.md), and [how it's built](docs/ARCHITECTURE.md)

## Build it yourself

```sh
git clone https://github.com/jestatsio/reolens.git
cd reolens
./Scripts/build-app.sh run
```

That builds the Mac app and needs Xcode 27. The rest is in
[CONTRIBUTING.md](CONTRIBUTING.md).

<sub>[MIT license](LICENSE). Reolens is an independent app and isn't made or
endorsed by Reolink, which owns that trademark. What it knows about the cameras
comes from Reolink's public documents and from the
[reolink_aio](https://github.com/starkillerOG/reolink_aio) and
[neolink](https://github.com/thirtythreeforty/neolink) projects.</sub>
