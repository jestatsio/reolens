---
title: Add your cameras
description: Let Reolens find the Reolink cameras, hubs and recorders on your network, or type an address.
---

# Add your cameras

Reolens finds the Reolink cameras, hubs and recorders on your network and lists them by name.
{: .intro}

## Before you start

- The camera or hub is switched on and set up.
- Your device is on the same network. A guest Wi-Fi is usually separate, so don't use that.
- You know the camera's user name and password. That is the one you chose in the Reolink app for the device itself, not the login of a Reolink account. The user name is usually `admin`.

## Let Reolens find them

1. Choose **Add Camera**. On the Mac and iPad it's at the bottom of the sidebar. On iPhone, open **Live**, then the … menu and **Manage Cameras**.
2. If your iPhone or iPad asks whether Reolens may find devices on your local network, choose **Allow**.
3. Choose the cameras you want. Each one shows up as soon as it's found. Cameras you already have say “Added”.
4. Continue to **Sign In**, and type the user name and password.
5. Choose **Add Camera**, or **Add Hub**.

If several cameras share a password, choose them together and type it once. Add cameras with another password separately, in a second round.

<p class="note">Add a hub or recorder, not the cameras behind it. Its cameras come with it, under the hub’s name.</p>

## Type an address

If a camera doesn't show up, choose **Scan Again** first. A camera on another part of your network may never be found this way. Then choose **Enter Address Manually…** and fill in:

- **Address**: the camera's IP address, such as `192.168.1.20`. The Reolink app shows it in the camera's network information, and so does your router.
- **Name**: anything you like. You can leave it empty.
- Under **Advanced**, the port and **Use HTTPS**. Leave them alone unless you changed them on the camera.

## When the password is wrong

Reolens checks the password before it saves a camera. A wrong one is reported right there. After several wrong tries a camera can lock its login. Wait a few minutes, then try again.

## When a camera can't be reached

You can still choose **Add Anyway**, for example when it's switched off. Reolens keeps trying and connects when the camera is back.

## Cameras with their web access off

Newer Reolink firmware often comes with the camera's web access (HTTP and HTTPS) turned off. Reolens then uses the camera's own protocol. This works:

- live video and talk
- alerts
- moving the camera

This doesn't: recordings, still pictures and the camera's own settings. To get them, open the Reolink app and turn on HTTP or HTTPS in the camera's network settings, under **Advanced > Port Settings**. If there is a **Privacy Mode** for ports, turn it off.

## Where your password goes

Into the Keychain of this device. It stays there unless you turn on [Share camera passwords](/docs/icloud).
