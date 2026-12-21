# Apple Apps (built-in tools)

Osaurus ships native tools for **Calendar, Reminders, Contacts, Notes, Mail, Messages, Maps & Location, Music, and Shortcuts**. They live in `Packages/OsaurusCore/AppleApps/`, need no plugin, and are turned on **per custom agent**. Nothing is on by default.

The former `osaurus.calendar`, `osaurus.reminders`, `osaurus.contacts`, `osaurus.notes`, `osaurus.mail`, `osaurus.messages`, `osaurus.maps`, and `osaurus.music` plugins from [osaurus-tools](https://github.com/osaurus-ai/osaurus-tools) are superseded by these built-ins (see [Migration](#migration-from-the-plugins)). There is no Weather tool; WeatherKit was removed.

## Turning an app on

Agents → *your custom agent* → **Abilities → Tools**. Each Apple app is a group in the tool picker, listed above the plugin and MCP groups. The group's master checkbox — or any row switch, marked **Per app** — flips all of that app's tools together; individual tools are not toggled separately. The Create Agent sheet's **Customize…** picker takes the same set.

Turning an app on asks macOS for its permission right away:

| App | macOS grant asked on enable | Notes |
|---|---|---|
| Calendar | Calendars (Full Access) | EventKit |
| Reminders | Reminders (Full Access) | EventKit |
| Contacts | Contacts | Contacts.framework |
| Notes | Automation → Notes | AppleScript |
| Mail | Automation → Mail | AppleScript |
| Messages | Full Disk Access **and** Automation → Messages | Reading is `chat.db`; sending is AppleScript. Full Disk Access has no prompt — grant it in System Settings. |
| Maps & Location | Location | `location_current` waits for the dialog (up to 120 s) instead of failing while it is on screen |
| Music | Automation → Music | AppleScript |
| Shortcuts | none | `/usr/bin/shortcuts` CLI; individual shortcuts may prompt on their own |
| Documenti ed email (ORBITA, `office`) | Automation → Mail | Only `email_compose` needs it; the document tools need no grant |

A denied grant does **not** flip the switch back. The group header shows a **Permission needed** badge; clicking it re-asks for any grant macOS can still prompt for and then opens the System Settings pane for whatever is still missing (Full Disk Access, or an Automation grant that was previously denied). The same grants are listed under Settings → Privacy & Security → Permissions.

## The off switch is authoritative

When an app is off for an agent, that agent cannot reach its tools by any path:

- The system-prompt composer strips the app's tools in **both** automatic and manual tool modes. Manual picks and session-loaded tools do not bypass it.
- The manual picker never stores Apple tool names; `AgentManager` strips them on save.
- `capabilities_discover` never returns Apple tools, and `capabilities_load` refuses them with a message naming the switch to flip — there is no discover → load loop.
- `ToolRegistry.execute` refuses an Apple tool unless the *current* agent has the owning app enabled. A call with no agent context is refused.
- All Apple tool names are on the external-surface deny list: hidden from `GET /mcp/tools`, `403 tool_not_exposable` from `POST /mcp/call`, and rejected in `/agents/{id}/run`. Runs started by an inbound channel message, and agents any external run hands work to, are external too.
- The one carve-out is **Trust Allowlisted Senders** (Settings → Channels → Telegram, Slack, Discord, iMessage or WhatsApp → Receiving; off by default). Runs from that account's allowlisted senders, and their children, may call Apple tools. The off switch and per-tool policy above still apply, and a tool that resolves to `ask` is refused because no one is there to approve it. The always-approve sends and deletes below therefore never run from a channel. Email, n8n and custom HTTP never get the carve-out. See `AGENT_CHANNEL_SECURITY.md` → Personal Tools on Channel Runs.
- MCP providers, plugins, and sandbox tools cannot register a tool whose name collides with a built-in Apple tool; the registration is logged and dropped.

## Approval

Writes follow the normal per-tool permission policy (`ask` by default; **Allow for This Conversation** covers the rest of the conversation). Two classes always show an approval card, every call, regardless of that policy:

- **Sending**: `messages_send`, and `mail_compose` / `mail_reply` when `send: true`.
- **Deleting**: `calendar_delete_event` and `reminders_delete`.

"Regardless of that policy" is enforced in `ToolRegistry.execute`, not in the UI: a per-call tool's effective policy is forced to `ask` before the policy switch (`deny` still wins), so neither the Tools catalog menu nor `tools.policies: {messages_send: auto}` in a declarative document can make a send silent. The catalog hides **Auto** for the unconditional per-call tools; for `mail_compose` / `mail_reply`, `auto` covers drafts only. The `osaurus_config` plan card says so when a document sets one of these to `auto`.

`notes_open` activates Notes and steals focus, so it is treated as a write; the other `*_open` tools only open a deep link. `music_play`, `music_playback`, and `music_set_volume` are writes.

Enabling Mail, Messages, Shortcuts, or Documenti ed email on an agent adds a risk line to the `osaurus_config` plan card: these apps can act on the user's behalf (send mail or messages, run arbitrary shortcuts).

## Tool families

| App | Tools |
|---|---|
| Calendar | `calendar_list`, `calendar_events`, `calendar_create_event`, `calendar_update_event`, `calendar_delete_event`, `calendar_open_event` |
| Reminders | `reminders_lists`, `reminders_fetch`, `reminders_create`, `reminders_update`, `reminders_complete`, `reminders_delete`, `reminders_open` |
| Contacts | `contacts_me`, `contacts_search`, `contacts_list`, `contacts_get`, `contacts_create`, `contacts_update`, `contacts_open` |
| Notes | `notes_folders`, `notes_list`, `notes_search`, `notes_read`, `notes_create`, `notes_append`, `notes_open` |
| Mail | `mail_mailboxes`, `mail_list`, `mail_read`, `mail_search`, `mail_compose`, `mail_reply`, `mail_move`, `mail_set_status`, `mail_thread`, `mail_save_attachments` |
| Messages | `messages_conversations`, `messages_read`, `messages_unread`, `messages_search`, `messages_send` |
| Maps & Location | `location_current`, `location_geocode`, `location_reverse_geocode`, `maps_search`, `maps_explore`, `maps_directions`, `maps_eta`, `maps_open` |
| Music | `music_now_playing`, `music_playback`, `music_set_volume`, `music_playlists`, `music_search`, `music_play` |
| Shortcuts | `shortcuts_list`, `shortcuts_run` |
| Documenti ed email | `word_create`, `powerpoint_create`, `pdf_create`, `pdf_info`, `pdf_merge`, `pdf_split`, `pdf_rotate`, `pdf_fill_form`, `pdf_add_text`, `pdf_watermark`, `email_compose`, `document_read`, `document_edit` |

`AppleApp.toolNames` in `AppleApp.swift` is the source of truth; the composer strip, the execution gate, and the deny list all derive from it.

### Behavior worth knowing

- **Dates** in and out are ISO 8601 with the local offset. Bare dates (`2026-09-21`) are accepted; invalid calendar dates (Feb 31) are rejected rather than rolled over. All-day events use the inclusive convention — `end` is the last day, not the day after.
- **Clearing a field**: pass JSON `null` for `location` / `notes` / `url` (Calendar) and `notes` / `url` / `due` (Reminders). Empty strings are stripped by the validator and mean "leave unchanged".
- **Recurring events**: `calendar_update_event` and `calendar_delete_event` both refuse a recurring event without `occurrence_start` (`invalid_args`, field `occurrence_start`) — "move my standup tomorrow" must never rewrite the series or silently detach only the first occurrence. With the occurrence, `span` picks `this_event` (default) or `future_events`. Alarms are clamped to 0 … 4 weeks and reported.
- **Calendar range**: EventKit caps a single query at four years; `calendar_events` reports `end_clamped` and the effective end when that applies.
- **Notes with attachments**: `notes_append` refuses (the AppleScript body setter would drop the attachments) and names them; use `notes_create` or `notes_open`.
- **Mail ids** are RFC Message-IDs. Ids seen in a listing this session resolve directly by Mail's internal id; other ids are looked up among the newest 2,000 messages of the given `mailbox_path` (default INBOX). Mailbox paths are `Account/Folder/Subfolder` with `\/` for a literal slash.
- **Mail on large mailboxes**: Mail reloads the whole mailbox for every message an AppleScript addresses by index or `whose` match, so `mail_list`, `mail_search` and `mail_thread` read each column (id, date, read status, subject, sender) for the whole mailbox once, filter in Osaurus, and fetch only the returned rows. `matched` counts every message that passed the filter and `scanned` every message checked. A Mail timeout is not retryable: Mail keeps working on the request, so the next Mail call first checks that Mail answers.
- **Mail attachments (ORBITA)**: `mail_save_attachments` reads the message (`read`), picks attachments by `names` or all, reserves unique names in `~/Documents/ORBITA/Allegati` (`OfficeFiles.outputURL`, never overwriting) and has Mail `save` each one by position. Files Mail could not write are removed and listed under `failed`. It only adds files, so it defaults to **Auto**. Ufficio is seeded with Mail on; an Ufficio from 0.3.0 gets Mail once (`OfficeAgentMailUpgrade`).
- **Messages search** decodes `attributedBody` in Swift, so recent messages match; tapbacks and system rows are filtered and attachment-only messages read `[attachment]`. `messages_send` verifies delivery in `chat.db` before it will fall back to SMS and never re-sends on an unknown outcome.
- **Shortcuts output** is capped at 1 MiB (`truncated: true`), binary output is reported as such, and cancelling the chat sends SIGTERM then SIGKILL to the running shortcut. Shortcuts that show "Ask Each Time" or "Show Result" sheets block the CLI.
- **Location**: `maps_search` with `near` restricts results to that region and sorts them by distance. Coordinates are range-checked.
- **Music**: `shuffle` on `music_play` only changes Music.app's shuffle setting when you pass it.
- **Errors** are typed `ToolEnvelope`s: `permission_denied` carries the missing grant and a `system_settings_url`; `not_found`, `invalid_args`, `timeout`, and `unavailable` (with a retryable hint) are used consistently across apps. A write that times out is reported as outcome-unknown rather than failed.

## The Orchestrator

The Default agent (the Orchestrator) has no Apple app groups in its picker and never calls these tools (`orchestratorExcludedToolNames`). It routes:

- Changing which apps an agent can use goes to the Configurator (`configurator_handoff`). The Configurator's `osaurus_inspect list agents` includes `apple_apps` per agent, and its `osaurus_config` writes `capabilities.apple_apps` on an agent (plan → approval card → apply) or provisions a new agent with apps in the same call.
- The work itself goes to an agent that has the app, through `run_workflow`.

Ask it "give my Mail agent access to Calendar too" or "make a Personal Organizer agent with Calendar and Reminders": it hands the change to the Configurator, then sends the task to that agent.

## Declarative configuration

`apple_apps` is a string list under an agent's `capabilities`. The full list **replaces** the set; `[]` turns every app off. Values are the raw ids `calendar`, `reminders`, `contacts`, `notes`, `mail`, `messages`, `maps`, `music`, `shortcuts` (case-insensitive; `location`, `imessage`, `apple notes`, `apple music` are accepted aliases).

```yaml
agents:
  - name: Personal Organizer
    capabilities:
      tools_enabled: true
      apple_apps: [calendar, reminders, contacts]
```

`osaurus_inspect describe agent` and the exporter include the same field. See [SHARED_CONFIGURATION_GUIDE.md](SHARED_CONFIGURATION_GUIDE.md) and `docs/examples/osaurus-config.sample.*`.

## Migration from the plugins

On first launch after upgrading, `AppleAppsPluginMigration` runs once (marker in `~/.osaurus/config/apple-apps.json`):

1. It scans `Tools/` for folders of the superseded Apple plugins that are actually **installed**. Only those plugins' legacy tool names are considered — a Slack plugin's `send_message` or a Spotify plugin's `play` is never touched.
2. For each custom agent whose manual tool allowlist names one of those legacy tools, the legacy names are **removed** from the allowlist and the owning Apple app is **enabled** on the agent. `search_messages` maps to Messages when the Messages plugin is installed, otherwise to Mail.
3. Each changed agent is saved and then read back from disk (`AgentStore.loadPersisted`); the marker is written only when every record shows the change. `AgentStore.save` swallows write errors, so a save that "returned" is not proof — a failed read-back leaves the marker unset and the sweep retries on the next launch.
4. If superseded Apple plugin folders are present, a one-time toast names the apps and, when the sweep migrated agents, says which ones already have them turned on; otherwise it points to Agents → Abilities → Tools → Apple Apps.

Installed copies of the superseded plugins are skipped at load (`PluginManager.excludeSupersededPlugins`); their marketplace cards show a "Built into Osaurus" banner that links to the native settings. Uninstall them when you are ready.

## Files

- `Packages/OsaurusCore/AppleApps/AppleApp.swift` — enum, display metadata, permissions, tool names, legacy plugin map.
- `Packages/OsaurusCore/AppleApps/Support/` — `AppleToolBase` (argument parsing, typed envelopes), `AppleScriptBridge`, `AppleServiceQueue` (one serial queue per framework-backed service), `AppleDateParsing`, `AppleSchema`, `AppleAlarms`.
- `Packages/OsaurusCore/AppleApps/<App>/` — `<App>Service.swift` (framework/AppleScript/SQLite/CLI) and `<App>Tools.swift` (schemas and tool bodies).
- `Packages/OsaurusCore/AppleApps/AppleAppsPluginMigration.swift` — the one-time migration and notice.
- Gating: `Services/Chat/SystemPromptComposer.swift`, `Managers/AgentManager.swift`, `Tools/ToolRegistry.swift`, `Tools/CapabilityTools.swift`.
- Tests: `Packages/OsaurusCore/Tests/AppleApps/`.

## Documenti ed email (ORBITA)

`AppleApp.office` is not an Apple app, but it reuses the same per-agent switch, gating, approval rules and external-surface deny list. Code: `Packages/OsaurusCore/AppleApps/Office/`.

- **Where files go.** Every new file is written to `~/Documents/ORBITA` (`OfficeFiles.outputRoot`; `ORBITA_DOCUMENTS_DIR` overrides it for tests). `file_name` may hold subfolders but no `..`, hidden components or absolute paths. An existing file is never overwritten (` (2)`, ` (3)`, …).
- **Inputs** (a PDF to edit, an attachment) are a name inside that folder or an absolute / `~/` path inside the user's home; hidden folders (`~/.ssh`, `~/.orbita`, …) are refused.
- **Creation.** `pdf_create` reuses the `file_write` emitter (Markdown or HTML). `word_create` and `powerpoint_create` have their own designed writers in `AppleApps/Office/Design/` (Foundation only, no template files):
  - **Themes** (`OfficeTheme`): sober presets `sobrio` (default), `grafite`, `blu`, `salvia`, `terracotta`, `classico`, `notte`, each adjustable with `primary_color`, `accent_color`, `background_color`, `text_color`, `heading_font`, `body_font`. The theme is also written into the package theme, so Office's colour and font pickers match.
  - **PowerPoint** (`OfficeDeck`, `OfficeDeckBuilder`, `OfficeSlideLayouts`): 16:9 slides with 14 layouts (`cover`, `section`, `bullets`, `two_columns`, `cards`, `stats`, `process`, `agenda`, `quote`, `table`, `chart`, `image`, `image_text`, `closing`), inferred from the content when `layout` is missing. Font sizes are fitted to each box. Real title placeholders, speaker notes, vector icons (`OfficeIcons`, Material Design Icons, Apache 2.0), pictures cropped to their frame, styled tables and native charts.
  - **Word** (`OfficeDocxBuilder`): Markdown with real Word styles (Title, Heading 1–4, Quote, Caption, TOC), optional cover page and table of contents, header and footer with page numbers, tables with a coloured header row, `> [!NOTE]`-style boxes, `![caption](path)` pictures, ```` ```chart ```` native charts and ```` ```stats ```` key-figure rows.
  - **Charts** (`OfficeChart`) are DrawingML charts with an embedded workbook, so "Edit Data" works in Office and Keynote imports the values.
  - **Pictures** are local files only (PNG and JPEG as they are; HEIC, TIFF, GIF, WebP and very large photos are converted to JPEG with ImageIO). A picture that can't be read becomes a warning and the file is made without it.
- **PDF edits** reuse `PDFEditor` (the engine behind `file_edit` for PDFs) and always save a new copy: `pdf_rotate`, `pdf_fill_form`, `pdf_add_text`. `pdf_merge` and `pdf_split` use PDFKit directly; `pdf_watermark` redraws each page with a diagonal text (`PDFWatermarker`), which also flattens filled form fields. `pdf_info` lists pages and form fields.
- **Approval.** The document tools default to **Auto** because they only add files to that folder; the user can set them to Ask or Deny under Tools. `email_compose` is a write (Ask) and, with `send: true`, an argument-aware per-call approval exactly like `mail_compose`: the card with the full draft appears on every send. Attachments are added through Mail's AppleScript `make new attachment`, capped at 25 MB in total.
- **Default agent.** `OfficeAgentSeeder` creates one custom agent, **Ufficio**, with this group on, the first time ORBITA launches with this code. It runs once (a `UserDefaults` flag), so deleting or editing the agent sticks. Its prompt explains the layouts and the `theme` argument, and has a "Stile della casa" line where the user can write a style to use for every file. An Ufficio agent created by 0.3.0 whose prompt was never edited gets the new prompt once (`upgradeIfNeeded`); an edited prompt is left alone.
- **Existing documents.** `document_read` and `document_edit` work on any .docx, .pptx, .xlsx or .pdf in the home folder, with no working folder. `document_read` runs `FileReadTool.readResolved` (the `file_read` reader: numbered text, PDF `pages`, OCR for scans) and, with `mode: "structure"`, `DocumentEditService.structure`. `document_edit` copies the input to a new file in `~/Documents/ORBITA` and applies `DocumentEditService` operations to the copy (validated by re-opening it; the copy is deleted if anything fails), so the input is never written. Both default to **Auto** like the other document tools (`OfficeReadEditTools.swift`).
