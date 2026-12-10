---
title: Sync Between Your Devices
summary: ORBITA has no device sync; chats stay on this Mac. How to use an iPhone with it instead.
order: 172
---

# Sync Between Your Devices

ORBITA does not sync chats between devices. Every chat is saved as a plain JSON file in the local archive on this Mac (`~/.osaurus/conversations`), and nothing is sent to other Macs, to a relay or to a cloud service.

- **Using an iPhone**: pair one iPhone with this Mac in Settings… (⌘,) → Sharing → **Mobile** using the 6-digit code.
- **Reaching an agent from elsewhere**: Settings… (⌘,) → Sharing → Access → **Remote Access**, or a guest link.
- **Moving chats to another Mac**: Storage → Export writes the `conversations` folder; copy it into the other Mac's `~/.osaurus/conversations`.
- **Models**: downloads always come straight from Hugging Face; there is no sharing of model files between nearby Macs.
