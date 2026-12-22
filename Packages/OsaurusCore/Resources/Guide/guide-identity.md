---
title: Identity and Access Keys
summary: The identity behind your agents' addresses and the revocable access keys of the local server.
order: 175
---

# Identity and Access Keys

ORBITA gives every participant — you, each agent, and each device — a cryptographic address. External clients authenticate with signed, revocable keys instead of shared passwords, and nothing depends on a central server.

## The pieces

- **Master Address** — your root identity, generated on your first device and stored in iCloud Keychain behind Face ID / Touch ID. All authority flows from it.
- **Agent Addresses** — each agent can be assigned its own address derived from the master and the device it was created on. Assign, rotate, or revoke them under Settings… (⌘,) → Identity; rotation and revocation automatically invalidate keys issued for the old address.
- **Device ID** — a hardware-bound identity (Secure Enclave attestation) proving which physical device is making a request. Every device gets its own on first launch, including devices that picked up your identity from iCloud or a recovery phrase.

## Backup and recovery

- Your identity has a 24-word recovery phrase. Open it any time with **View recovery phrase** in Settings… (⌘,) → Identity, then copy, save, or print it. It is the only way to rebuild your master key if the Keychain entry is lost.
- Identity → **Danger Zone** has explicit **Switch to a Previous Identity**, **Restore From Recovery Phrase** and **Reset Identity** flows. Your identity is never silently replaced.
- Your identity lives in one iCloud Keychain slot, so creating a new identity on any Mac replaces it on every Mac. To undo that, each Mac keeps its own copy of every identity it has created, restored or used. **Switch to a Previous Identity** opens **Previous Identities**: choose **Unlock to compare** to see which identity this Mac's agents and access keys were made with, then **Switch**. Switching changes the identity on every Mac signed in to the same iCloud Keychain. When the Identity view detects that your agents belong to an earlier identity, its banner offers **Switch back** directly.
- The copies never leave the Mac and survive **Reset Identity**; remove one with its trash button (**Forget**). An identity replaced before this feature shipped, or never used on this Mac, can only come back with its recovery phrase.

## Access keys (osk-v1)

- Portable tokens (`osk-v1.…`) that let external tools and MCP clients authenticate against your ORBITA server without biometrics.
- **Master-scoped** keys grant access to all agents; **agent-scoped** keys work only for one agent (cross-agent requests are rejected).
- Expiration options: 30 days, 90 days, 1 year, or never (explicit opt-in only). The full key is shown once and never stored — only metadata (label, prefix, dates) is kept.
- Generate master-scoped keys under Server → Access Keys; agent-scoped keys come from the agent's row in the Identity view. Revocation takes effect immediately, no server restart needed.

## Notes

- Identity is optional for local, in-app use — it matters when you expose the server to other apps or devices on your network.
- All key material lives in the Keychain; nothing is uploaded anywhere.
