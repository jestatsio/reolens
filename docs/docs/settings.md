---
title: Every setting explained
description: All settings of Reolens by group, what each one does and how it's set at first.
---

# Every setting explained

On the Mac, open settings with <kbd>⌘,</kbd> and use the search field to find one. On iPad, **Settings** is in the sidebar, on iPhone it's a tab.
{: .intro}

## Cameras

A page for each camera and hub. See [Camera settings, privacy zones and schedules](/docs/camera-settings).

## Alerts

| Setting | What it does |
|---|---|
| Allow Alerts | Asks your device for permission to send notifications |
| Alerts | Turns all alerts on or off |
| Send a Test Alert | Sends one to this iPhone or iPad |
| Event Types | What you want to be alerted about |
| Cameras | Which cameras alert you, on all your devices |
| Daily Summary | A summary of the day before, at the hour you choose |
| Show Last Summary, Make One Now | Opens the latest summary, or makes one right away |

More in [Set up alerts](/docs/alerts) and [Daily summary](/docs/activity#daily-summary).

## Always-on Mac

| Setting | Where | What it does |
|---|---|---|
| Always-on Mac | Mac | This Mac watches your cameras, sends alerts to your other devices, stays in the menu bar and opens at login |
| Cameras Watched | Mac | Shows which cameras it's watching |
| Send a Test Alert to Other Devices | Mac | Should arrive within 30 seconds |
| Get alerts from your Mac | iPhone, iPad | Turns those alerts on or off for this device |

More in [Always-on Mac](/docs/always-on-mac).

## AI Descriptions

One switch, off at first. More in [AI Descriptions](/docs/ai-descriptions).

## Viewing

| Setting | At first | What it does |
|---|---|---|
| Live Previews | Off | The grid starts with live video instead of still pictures. Uses more power and network |
| Show Camera Names | Off | Reolens shows the name and what was detected on top of live video |
| Playback Quality | Low | The quality a clip starts in |
| Download on Cellular (iPhone, iPad) | Off | Bookmarks also download without Wi-Fi |

## iCloud & Passwords

| Setting | At first | What it does |
|---|---|---|
| Share camera passwords | Off | Your other devices and Apple TV get the passwords through your iCloud |
| Use This Account | Only after a change | Goes on with the new Apple Account |

More in [iCloud and passwords](/docs/icloud).

## Advanced

| Setting | What it does |
|---|---|
| Developer Mode | Shows more settings for developers, such as the Local API |
| Diagnostics | A list of recent errors on this device. **Copy diagnostic bundle** copies it for a [problem report](/support), **Clear log** empties it. Nothing is sent by itself |
| Push Diagnostics | Shows whether alerts from an always-on Mac can reach this device |

With Developer Mode on, the Mac also has:

| Setting | At first | What it does |
|---|---|---|
| Local API | Off | Lets scripts and other programs use your cameras through Reolens |
| Address | Port 8443 | Where the API answers |
| This Mac Only | On | Other devices on your network can't use the API |
| Full access token, snapshot-only token | | Copy one for the program that uses the API. **Regenerate** makes the old one useless |
| Also Allow Recordings | Off | The snapshot-only token can search and download recordings, too |

More in [Local API](/api/) and [Command line and AI agents](/cli-mcp).

## About

What's New, **Run Setup Again**, version and build, and links to the source code, the privacy policy and [support](/support).
