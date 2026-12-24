---
title: Sync Between Your Devices
summary: ORBITA has no device sync; everything stays on this Mac. How to move chats to another Mac.
order: 172
---

# Sync Between Your Devices

ORBITA does not sync chats between devices. Every chat is saved as a plain JSON file in the local archive on this Mac (`~/.orbita/conversations`), and nothing is sent to other Macs, to a phone, to a relay or to a cloud service.

- **Moving chats to another Mac**: Storage → Export writes the `conversations` folder; copy it into the other Mac's `~/.orbita/conversations`.
- **Calling ORBITA from another device on your network**: turn on Server → Server Settings → Connection → **Expose to Network** and create an access key. That is the API, not chat sync.
