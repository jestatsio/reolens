---
title: Troubleshooting
description: What to do when a camera doesn't connect, alerts don't arrive, recordings are missing or video stutters.
---

# Troubleshooting

Find what you see, and try the steps in order.
{: .intro}

## A camera doesn't connect

Open the camera. Reolens says what went wrong, and **Try Again** tries once more. If it takes long, you see “Still connecting…”.

If a camera is offline or never connects, first check that it has power, and that your device is on the same network and not on a guest Wi-Fi. If you're not at home, see [Away from home](/docs/away-from-home).

| Reolens says | What to do |
|---|---|
| Something about the camera's web access or a new address | In the Reolink app, turn on HTTP or HTTPS in the camera's network settings under **Advanced > Port Settings**, and turn off **Privacy Mode** there. A firmware update can switch web access off. If the address changed, choose **Change Address…** |
| The camera didn't answer in time | Check its power and Wi-Fi. Your router may have given it a new address: compare it in the Reolink app, then choose **Change Address…** |
| The address wasn't found | Check it for a typing mistake |
| The device isn't on the network | Turn on Wi-Fi, or connect to your VPN |
| Local network access is off | See [below](#reolens-cant-find-any-camera) |
| The password was rejected | Choose **Update Password…** |
| The account is locked | Too many wrong passwords. Wait a few minutes. Other apps with the old password can cause this, too |
| Too many apps or devices are signed in | Close the Reolink app and other programs that use the camera, wait a minute, then try again |
| The certificate changed | Expected if you reset the camera or replaced it. Remove it and add it again. If you didn't, find out why first |
| An answer Reolens can't read | The firmware may have changed something. Please [report it](/support) with the model and firmware version |

If nothing helps, unplug the camera or hub, wait ten seconds and plug it in again.

## Reolens can't find any camera

- **Check the permission.** On iPhone and iPad: **Settings > Privacy & Security > Local Network**. On the Mac: **System Settings > Privacy & Security > Local Network**. Reolens has to be on.
- **Check the network.** A VPN, a guest Wi-Fi or a separate network for smart devices can hide your cameras.
- **Type the address.** Choose **Enter Address Manually…**. See [Add your cameras](/docs/add-cameras#type-an-address).

## “No password on this device”

Passwords stay on each device. Choose **Enter Password…**, or turn on [Share camera passwords](/docs/icloud#share-camera-passwords) on the device that has them.

## Alerts don't arrive

1. Open **Activity**. If the alert is there, its [status](/docs/activity#filter-the-list) says why you didn't see it.
2. In **Settings > Alerts**, check the permission, the main switch, the event types and the camera.
3. Check that no Focus is on, and look at the camera's [detection schedule](/docs/camera-settings#detection-schedule).

If alerts only come while Reolens is open, you need an [always-on Mac](/docs/always-on-mac). If you have one:

1. Is the Mac on, awake, online and logged in, with Reolens in the menu bar?
2. Do both devices use the same Apple Account?
3. Is **Get alerts from your Mac** on, on your iPhone or iPad?
4. On the Mac, choose **Send a Test Alert to Other Devices**.
5. If it doesn't arrive, look at **Settings > Advanced > Push Diagnostics** on the iPhone.
6. Quit Reolens on the Mac and open it again.

## Too many alerts

Turn off plain motion in **Settings > Alerts > Event Types**, or lower the camera's sensitivity in the Reolink app.

## Recordings are missing

See [If something is missing](/docs/recordings#if-something-is-missing).

## Video stutters or stops

- Watch a single camera instead of the live grid.
- Look at the camera's Wi-Fi strength in the Reolink app. Move it closer to the router, or use a cable.
- Watch clips in low quality.
- If you're away from home, check that your VPN has a direct connection. See the [full guide](/remote-connectivity#troubleshooting).

## A battery camera shows an old picture

That's on purpose. Reolens doesn't wake it for the grid. Open the camera to see it live.

## Settings of a camera are missing

Its web access is off, or its firmware doesn't offer that setting to other apps. See [Cameras with their web access off](/docs/add-cameras#cameras-with-their-web-access-off).

## My devices show different cameras

Check that all of them use the same Apple Account and that iCloud Drive is on. Then open **Settings > iCloud & Passwords**. If it offers **Use This Account**, choose that.

## Still stuck?

[Report it on GitHub](/support), and leave out passwords and addresses. **Settings > Advanced > Diagnostics** can copy a list of recent errors for you. Read it before you paste it.
