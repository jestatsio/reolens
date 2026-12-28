---
title: Away from home
description: What works when you're not at home, and how to watch your cameras from elsewhere without opening your network.
---

# Away from home

Alerts reach you anywhere. To watch your cameras from elsewhere, connect to your home network first.
{: .intro}

## What works without any setup

If you have an [always-on Mac](/docs/always-on-mac) at home, its alerts arrive on your iPhone and iPad wherever you are. They come through your own iCloud.

Live video and recordings don't. Reolens gets those straight from your cameras, and your cameras are on your home network.

## Watch from elsewhere

Use a VPN that brings your iPhone, iPad or Mac into your home network. We recommend Tailscale, which is free for personal use. In short:

1. Create a Tailscale account.
2. Install Tailscale on something that stays on at home, such as an Apple TV or your router, and let it share your home network.
3. Approve that once on Tailscale's website.
4. Install Tailscale on your iPhone, iPad or Mac and sign in with the same account.

In Reolens there's nothing to change. Your cameras keep their addresses.

**[The full guide](/remote-connectivity)** has every step for Apple TV, common routers, network storage, Raspberry Pi and Mac, and help if it doesn't work. If your router already offers a VPN, such as WireGuard, you can use that instead.

<p class="note">Please don’t forward ports from the internet to your cameras. That makes them reachable for everybody, and cameras are a favorite target.</p>

## Save data on the go

- Keep still pictures in the grid, and leave **Live Previews** off in **Settings > Viewing**.
- Watch clips in low quality.
- Leave **Download on Cellular** off.
