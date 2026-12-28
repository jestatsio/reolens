---
title: Activity and daily summary
description: The list of all alerts, also those that were held back and why, and a summary of the day before.
demo: true
---

# Activity and daily summary

**Activity** lists your alerts by day, each with a picture, the camera and the time.
{: .intro}

{% include pic.html src="activity-light.jpg" dark="activity-dark.jpg" alt="The Activity list on iPhone with the cameras of the demo home" w=1320 h=2868 class="phone" %}

## Open an alert

Tap one to see its recording. If it's less than a minute old, you see live video. New alerts appear by themselves.

An alert of a battery camera has a picture only if you've already looked at that recording, because Reolens doesn't wake the camera for it.

A hand beside an alert means that you tapped it when it arrived. A cloud means that your always-on Mac sent it.

## Filter the list

You can filter by camera, by what was seen (**Seen**), by where the alert came from (**Source**), and by what happened to it (**Status**):

| Status | Why |
|---|---|
| Delivered | You got it |
| Too Soon After Another | The same camera had alerted you about the same thing within 30 seconds |
| Not Allowed by the System | Reolens isn't allowed to send notifications |
| Camera Muted | Alerts of this camera are off |
| Event Type Muted | This event type is off |
| Motion Alerts Off | Alerts for plain motion are off |
| Detection Alerts Off | Alerts for what the camera recognizes are off |
| All Alerts Off | Alerts are off altogether |
| Couldn't Be Shown | The system didn't accept it |

The source is **This Device**, **Your Always-on Mac**, the **Daily Summary** or a test alert.

Activity keeps up to 1,000 alerts, and only on this device. **Clear All…** in the … menu empties the list here. It doesn't delete any recordings.

## Daily summary

Once a day, Reolens can tell you what happened the day before: the number of events, the busiest hour, and how many there were for each camera and kind.

Turn it on in **Settings > Alerts > Daily Summary** and choose the hour. **Show Yesterday's Summary** opens it at any time.

The summary counts the events that this device knows of. An iPhone that was rarely open and has no always-on Mac behind it counts only a part of the day.
