---
title: Privacy Policy
description: What Reolens stores, where it is kept and how you delete it.
---

# Privacy Policy

Last changed: December 24, 2026. This policy covers Reolens 0.10.4 and 0.11, and this website.

Reolens is an app for Reolink cameras. It is made by [J&E Stats](https://jestats.io) ("we") and is not affiliated with Reolink.

## In short

- You need no account with us, and there are no ads and no analytics in the app.
- Video comes straight from your cameras to your device. We run no server for it.
- Your camera list and some settings sync through your own iCloud. We have no access to them.
- The app sends us nothing. Apple may give us crash reports and usage figures, as described [below](#what-apple-gives-us).

## Your cameras

Reolens connects to the cameras and recorders on your network. Live video, recordings and pictures come from them straight to your device. Away from home, they travel over the connection you set up yourself, such as a VPN.

To sign in, Reolens sends your user name and password to the camera or recorder they belong to.

The microphone is on only while you talk through a camera. The sound goes to that camera, and Reolens doesn't save it. Reolens can add pictures and clips to your photo library when you ask it to. It can't look at the photos you already have.

## Passwords

On your Mac, iPhone and iPad, Reolens keeps camera passwords in the Keychain. An encrypted backup of the device can contain them too. They go to your other devices only if you turn on one of these:

- **Sharing through iCloud Keychain.** Your other devices with the same Apple Account get the passwords. Apple encrypts iCloud Keychain end to end.
- **Sharing with Apple TV**, in versions that offer it. The passwords, and what else your Apple TV needs to reach the cameras, are stored encrypted in your private iCloud database.

Both are off unless you turn them on.

## In your iCloud

If you use iCloud, Reolens keeps the following in your own iCloud account. Apple stores it and [describes how it is protected](https://support.apple.com/en-us/102651). We can't open it.

- **Your camera list:** each camera's name, address, user name and device ID, with its connection and display settings. It never contains a password.
- **Bookmarks:** the camera, the time, what was detected, the name of the recording and your note. The video itself isn't uploaded.
- **Small settings:** for example, which cameras are muted.
- **Live Activities:** on iPhone and iPad, a technical ID from Apple for each Live Activity, with the ID of its camera.
- **Alerts, only if you set up a Mac to send them to your other devices:** the camera's name, what was detected, the time and often a picture. The Mac's name, its version of Reolens and when it was last online are stored as well.

Alerts stay in your iCloud until you delete them. There is one exception: from version 0.11 on, a Mac that you set up to watch your cameras all the time deletes alerts that are more than 30 days old. It does this about once a day, for the cameras in its list.

Version 0.11 can also describe alerts in words. This is off unless you turn it on. Your own devices write the descriptions with Apple's on-device model. If your Mac adds one to an alert, it is stored encrypted.

The app sends no pictures and no text to an AI service.

## On your device

Reolens keeps some things on each device so that it works quickly and can show you what happened:

- preview pictures of your cameras and of recent events
- a log of up to 1,000 notifications and a daily summary for up to 30 days
- a list of the recordings of about the last 30 days, and your last 10 searches
- recordings you download or bookmark
- a log of up to 500 errors
- in version 0.11, descriptions of alerts for up to 30 days, if you turned them on

A backup of your device can contain some of this. The error log leaves your device only if you copy it and send it to someone yourself.

When you open a camera, Reolens tells Apple's Handoff and Spotlight its name, so that you can get back to it quickly or continue on another of your devices.

## Other programs on your network

On a Mac, Reolens can let other programs use your cameras, for example a script or a home automation system. This is called the Local API. It is off unless you turn it on, and every program needs an access token that you give it. You decide whether only programs on this Mac may connect or others on your network too.

Depending on the token, a program can see pictures, recordings and camera details, or control the cameras. What it does with them is up to that program, not to Reolens. This includes AI assistants: if you connect one that runs online, the pictures and details it asks for go to its provider.

## What Apple gives us

**TestFlight:** While you use a test version, Apple collects crash logs and usage information and shares them with us. You can't turn this off while testing. We also get the feedback you send through TestFlight, including screenshots and comments. [Apple explains the details](https://www.apple.com/legal/privacy/data/en/test-flight/).

**App Store:** If you have chosen to [share data with app developers](https://support.apple.com/en-us/108971), Apple gives us crash reports and usage figures.

We use these only to find problems and improve Reolens.

## How to delete your data

- **A camera:** Remove it in Reolens. This deletes it from the camera list, and deletes its preview pictures and its password on this device and in iCloud Keychain. Another device that had its own copy of the password keeps that copy. Alerts, bookmarks and log entries of the camera stay until you delete them as described here.
- **Shared passwords:** If you turn off sharing through iCloud Keychain, the shared passwords stay in iCloud Keychain, so that your other devices keep working. A camera's password is deleted there when you remove the camera. If you turn off sharing with Apple TV, those passwords are deleted from iCloud.
- **The camera list, bookmarks and alerts in iCloud:** Close Reolens on all your devices first, because a running app can save its list again. On iPhone or iPad, open Settings, tap your name, then iCloud, then Storage. Choose Reolens and delete its data. On a Mac, open System Settings, click your name, then iCloud, then Manage. This deletes them for your other devices too. Passwords in iCloud Keychain are not part of it. [Apple shows the steps](https://support.apple.com/en-us/108922).
- **Logs:** You can clear the notification log and the error log in Reolens.
- **Everything on a device:** Remove your cameras first if you no longer want them on any device, because passwords in the Keychain can stay after an app is deleted. Then delete the app. On a Mac, some files can stay in your Library folder.

We have nothing of yours to delete, apart from what you or Apple sent us as described above.

## This website

reolens.io sets no cookies and has no ads, no analytics and no tracking code. Its pages load nothing from other websites.

The site is hosted by GitHub and delivered by Cloudflare. As with any website, they receive your IP address, the address of the page you open and technical details about your browser. Your browser may also tell Cloudflare when a page fails to load. Their own policies apply: [GitHub](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement), [Cloudflare](https://www.cloudflare.com/privacypolicy/).

## Changes and questions

If this policy changes, we update this page and the date at the top. [Earlier versions are on GitHub](https://github.com/jestatsio/reolens/commits/main/docs/privacy.md).

If you have a question, [open an issue on GitHub](https://github.com/jestatsio/reolens/issues). Issues are public, so please leave out anything private. The [support page](support.md) says how to report a security problem privately.
