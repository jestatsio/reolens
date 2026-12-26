---
title: Privacy Policy
description: What Reolens stores, where it is kept and how you delete it.
---

# Privacy Policy

Last changed: December 24, 2026. This policy covers Reolens 0.10.5 and 0.11, and this website.

Reolens is an app for Reolink cameras. It is made by [J&E Stats](https://jestats.io) ("we") and is not affiliated with Reolink.

## In short

- You need no account with us, and there are no ads and no analytics in the app.
- Video comes straight from your cameras to your device. We run no server for it.
- Your camera list and some settings sync through your own iCloud. We have no access to them.
- The app sends us nothing. What Apple passes on to us is described [below](#what-apple-gives-us).

## Your cameras

Reolens connects to the cameras and recorders on your network. Live video, recordings and pictures come from them straight to your device. Away from home, they travel over the connection you set up yourself, such as a VPN.

When you add a camera, Reolens can ask the devices on your local network whether they are Reolink cameras. It sends no password for this.

To sign in, Reolens sends your user name and password to the camera or recorder they belong to. Not every camera connection is encrypted, so use networks you trust, or a VPN.

The microphone is on only while you talk through a camera. The sound goes to that camera, and Reolens doesn't save it.

On iPhone and iPad, Reolens adds pictures and clips to your photo library when you ask it to. It can't look at the photos you already have there. On a Mac, it saves pictures in a folder named Reolens inside your Pictures folder, and clips where you choose. It doesn't open your other pictures.

## Passwords

On your Mac, iPhone and iPad, Reolens keeps camera passwords in the Keychain. An encrypted backup of the device can contain them too. Apart from that, they go to your other devices only if you turn on one of these:

- **Sharing through iCloud Keychain.** Your other devices with the same Apple Account get the passwords. Apple encrypts iCloud Keychain end to end.
- **Sharing with Apple TV**, in versions that offer it. The passwords, and what else your Apple TV needs to reach the cameras, are stored encrypted in your private iCloud database.

Both are off unless you turn them on.

## In your iCloud

If you use iCloud, Reolens keeps the following in your own iCloud account. Apple stores it and [describes how it is protected](https://support.apple.com/en-us/102651). We can't open it.

- **Your camera list:** each camera's name, address, user name and device ID, with its connection and display settings. It never contains a password.
- **Bookmarks:** the camera, the time, what was detected, the name of the recording and your note. The video itself isn't uploaded.
- **Small settings:** for example, which cameras are muted.
- **Live Activities:** on iPhone and iPad, a technical ID from Apple for each Live Activity, with the ID of its camera.
- **Alerts, only if you let a Mac send them to your other devices:** the camera's name, what was detected, the time and often a picture.
- **A Mac that watches your cameras all the time, if you set one up:** its name, its version of Reolens, when it was last online and what it does with alerts. This stays after you turn it off.

For each alert, Apple also sends your iPhone and iPad a notification with only the words "Motion detected". Your device then gets the rest from your iCloud and shows it.

Alerts stay in your iCloud until you delete them. There is one exception: from version 0.11 on, a Mac that watches your cameras all the time and sends alerts deletes those that are more than 30 days old. It does this about once a day, for the cameras in its list.

Version 0.11 can also describe alerts in words. This is off unless you turn it on. Your own devices write the descriptions with Apple's on-device model. If your Mac adds one to an alert, it is stored encrypted.

The app sends no pictures and no text to an AI service.

## On your device

Reolens keeps some things on each device so that it works quickly and can show you what happened:

- preview pictures of your cameras and of recent events
- a log of up to 1,000 notifications, and up to 30 daily summaries
- a list of the recordings of about the last 30 days, and your last 10 searches
- recordings you watch, download or bookmark
- a log of up to 500 errors
- in version 0.11, descriptions of alerts for up to 30 days, if you turned them on

A backup of your device can contain some of this. The error log leaves your device only if you copy it and send it to someone yourself.

Reolens tells Apple's Handoff, Spotlight, Siri and Shortcuts the names of your cameras. This lets you open a camera from there or continue on another of your devices.

## Other programs on your network

On a Mac, Reolens can let other programs use your cameras, for example a script or a home automation system. This is called the Local API. It is off unless you turn it on, and every program needs an access token that you give it. You decide whether only programs on this Mac may connect or others on your network too. The connection isn't encrypted, so open it only to a network you trust.

Depending on the token, a program can see pictures, recordings and camera details, or control the cameras. What it does with them is up to that program, not to Reolens. This includes AI assistants: if you connect one that runs online, the pictures and details it asks for go to its provider.

## What Apple gives us

**TestFlight:** While you use a test version, Apple collects crash logs and usage information and shares them with us. We see your device's model, its system version and language, an identifier for it, and how often you installed and opened the app. If we invited you by email, we also see your name and email address. You can't turn this off while testing.

If you send feedback, we get your comments and screenshots, along with technical details such as your time zone and mobile carrier. Feedback can carry your name and email address too. [Apple lists everything it shares](https://www.apple.com/legal/privacy/data/en/test-flight/).

**App Store:** Apple gives us totals, such as the number of downloads. If "Share With App Developers" is on in your device's settings, we also get crash reports and usage figures.

We use these only to find problems and improve Reolens.

## How to delete your data

- **A camera:** Remove it in Reolens. This deletes it from the camera list, and deletes its password on this device and in iCloud Keychain. Pictures and recordings of it that Reolens keeps on this device can stay until you delete the app. Its alerts and bookmarks stay in your iCloud, and another device that had its own copy of the password keeps that copy.
- **Passwords in iCloud Keychain:** If you turn off this sharing, the shared passwords stay there, so that your other devices keep working. A camera's password is deleted there when you remove the camera.
- **Passwords for Apple TV:** They stay in your iCloud, also after you remove a camera, until you turn off sharing with Apple TV. That deletes them all.
- **Logs:** You can clear the notification log, the error log and your last searches in Reolens.
- **Everything on a device:** Remove your cameras first if you no longer want them on any device, because passwords in the Keychain can stay after an app is deleted. Then delete the app. On a Mac, some files can stay in your Library folder. Pictures and clips you saved yourself stay where you saved them.

### Your data in iCloud

1. Remove your cameras in Reolens. Without its camera list, Reolens can no longer delete their passwords. If a Mac watches your cameras all the time, turn that off too.
2. Quit Reolens on all your devices. On a Mac, choose Quit Reolens, because it can keep running after you close its window. A running app can save its data again.
3. On iPhone or iPad, open Settings, tap your name, then iCloud, then Storage. Choose Reolens and delete its data. On a Mac, open System Settings, click your name, then iCloud, then Manage. Choose Reolens and delete its data there.

This deletes the camera list, bookmarks and alerts for all your devices. Passwords in iCloud Keychain are not part of it.

If you used Reolens before you used iCloud, it can bring back its first camera list the next time you open it. In that case, remove those cameras in Reolens again.

We have nothing of yours to delete, apart from what Apple passes on to us and what you write to us through TestFlight or GitHub.

## This website

reolens.io sets no cookies and has no ads, no analytics and no tracking code. Its pages load nothing from other websites.

The site is hosted by GitHub and delivered by Cloudflare. As with any website, they receive your IP address, the address of the page you open and technical details about your browser. Your browser may also tell Cloudflare when a page fails to load. Their own policies apply: [GitHub](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement), [Cloudflare](https://www.cloudflare.com/privacypolicy/).

## Changes and questions

If this policy changes, we update this page and the date at the top. [Earlier versions are on GitHub](https://github.com/jestatsio/reolens/commits/main/docs/privacy.md).

If you have a question, [open an issue on GitHub](https://github.com/jestatsio/reolens/issues). Issues are public, so please leave out anything private. The [support page](support.md) says how to report a security problem privately.
