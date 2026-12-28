---
title: Install Reolens
description: Which devices and cameras Reolens works with, and how to install it on Mac, iPhone, iPad, Apple TV and Apple Watch.
---

# Install Reolens

Reolens is free. You don't need an account.
{: .intro}

## What you need

| Device | System |
|---|---|
| Mac with Apple silicon | macOS 27 |
| iPhone | iOS 27 |
| iPad | iPadOS 27 |
| Apple TV | tvOS 26 |
| Apple Watch, with Reolens on its iPhone | watchOS 11 |

Devices on version 26 of macOS, iOS or iPadOS stay on Reolens 0.10. These docs describe 0.11, so some things look different there.

You also need a Reolink camera, hub or recorder that is already set up and on your home network. A brand-new camera has to be set up once in the Reolink app.

## Mac, iPhone, iPad and Apple TV

{% if site.app_store != "" %}[Get Reolens in the App Store]({{ site.app_store }}). One download covers all of these devices, and updates arrive by themselves.{% else %}Reolens comes through TestFlight, Apple's app for trying apps before they are in the App Store.

1. Install TestFlight from the App Store on the device.
2. Open the [Reolens invitation]({{ site.testflight }}) on it and choose **Accept**.
3. Choose **Install** next to Reolens.

On Apple TV, use the same Apple Account as on the device where you accepted the invitation. Reolens then shows up in TestFlight on the TV. New versions arrive through TestFlight, too.{% endif %}

## Apple Watch

Install Reolens on the iPhone first. Then open the Watch app on the iPhone, find Reolens in the list of available apps and choose **Install**. If your iPhone installs watch apps automatically, it's already there.

## The first launch

Reolens opens with three choices:

- **Set Up** leads you from finding a camera to its live video, then to alerts and to watching away from home.
- **Try a Demo** opens a demo home with invented cameras. You can look around everywhere, and nothing you change is kept. The banner at the top has **Leave Demo**.
- **Skip Setup** goes straight to the app.

You can start setup again at any time in **Settings > About > Run Setup Again**.

<p class="note">Already use Reolens on another device with the same Apple Account? Then your camera list comes with you. Reolens shows “Your Cameras Are Here” and asks for each password once, unless you <a href="/docs/icloud">share your passwords through iCloud</a>.</p>

## Permissions Reolens asks for

| Permission | What for | When |
|---|---|---|
| Local Network | Finding and reaching your cameras. Without it, nothing connects. | The first time Reolens looks for cameras |
| Notifications | Alerts | When you press **Allow Alerts** |
| Microphone | Talking through a camera | The first time you talk |
| Photos | Saving clips and snapshots on iPhone and iPad | The first time you save one |

If you said no by mistake, change it in the system's settings. On iPhone and iPad they are under **Settings > Apps > Reolens**, on the Mac under **System Settings > Privacy & Security** and **Notifications**.
