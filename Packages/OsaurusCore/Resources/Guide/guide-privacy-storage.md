---
title: Privacy, Storage, and Encryption
summary: Where your data lives, at-rest encryption, backups, and what (if anything) leaves your Mac.
order: 170
---

# Privacy, Storage, and Encryption

ORBITA is local-first: chats, memory, agents, and config all live under `~/.orbita/` on your Mac.

## What leaves your Mac

- Nothing conversation-related, unless you connect a cloud provider (then your prompts go to that provider) or enable server network exposure.
- ORBITA collects no usage analytics, sends no crash reports and never updates itself. Two small public files are read from osaurus.ai only when needed: the description an MCP service reads when you sign in to it, and the current Codex version when you use Codex.
- Privacy & Security also offers a Privacy Filter that scrubs sensitive text before cloud sends, using patterns and your own custom rules; it does not recognize people's names or street addresses by itself. Its Detection Rules ship international presets — national ID, tax, health and bank number formats for 100+ countries plus global finance, network and secret patterns. Presets for your Mac's locale region are on from the first launch; pick more countries under Privacy & Security → Detection Rules → My Regions.
- To see exactly what did leave, open Main window → Insights: every model request, web search, URL fetch, MCP call and channel delivery is logged with a Local/Cloud badge, destination, bytes, and (for model requests) whether the Privacy Filter redacted anything. Retention and whether prompt/response bodies are stored: Settings → Privacy & Security → Activity Log. See the Insights topic.

## Storage layout

- `~/.orbita/conversations/` (chats), `memory/memory.sqlite`, `agents/<uuid>/db.sqlite`, `activity/activity.sqlite` (the Insights activity log), `skills/`, `config/*.json`, attachments as content-addressed blobs.
- Local models are not here: Ollama and LM Studio keep them in their own folders.

## Instances

An Instance is a separate ORBITA environment with its own chats, agents, settings, setup state, and saved keys. Use one to try a fresh setup or keep a test configuration apart from your everyday one. Instances were called Spaces in earlier versions; Spaces is now the name of the widget boards in the main window (see the Getting Started topic).

- Manage Instances from the Dock: right-click the ORBITA icon → **Instance:** followed by the current Instance's name. From there you can switch Instances, choose **New Instance…**, **Rename This Instance…**, **Reset This Instance…** (wipes only that Instance and reopens setup), **Delete Instance**, or **Show Instance in Finder**.
- Switching, creating, resetting, or deleting the current Instance restarts ORBITA. Only one Instance runs at a time.
- The **Default Instance** is `~/.orbita/` and can't be renamed or deleted. Other Instances live in `~/.orbita-instances/<id>/data/`, with their saved preferences beside it.
- Each Instance gets its own Keychain entries (identity, sign-in, and API keys). Keys in a non-Default Instance stay on this Mac and never sync through iCloud Keychain.
- Shared across Instances: the models in Ollama and LM Studio, macOS permissions (Accessibility, Notifications, and so on), and the app language.
- A Factory Reset run inside a non-Default Instance resets only that Instance.

## Encryption

- Default: plaintext SQLite protected by macOS FileVault. If you don't use FileVault, backups of `~/.orbita` are readable.
- Opt-in at-rest encryption: Settings… (⌘,) → Privacy & Security → Data & Storage → **Encrypt Local Data at Rest (SQLCipher)**. Migration runs both ways.
- The encryption key lives in this device's Keychain only (not iCloud-synced). Losing the key means losing the data — export a plaintext backup first.
- **Rotate Storage Key** is available while encryption is on.

## Backup and recovery

- Privacy & Security → Data & Storage → **Export Plaintext Backup** copies databases, attachments, and config to a folder you choose (decrypting if needed). Do this before a macOS reinstall or Mac migration.
- **Stores Needing Attention** lists degraded stores with **Retry** / **Reset…**; Reset quarantines the file to `~/.orbita/quarantine/` — nothing is deleted.

## Secrets

API keys and tokens are always stored in the macOS Keychain, never in JSON config, and never pass through chat text.
