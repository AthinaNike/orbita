# Agent attention

How ORBITA tells its owner that an agent needs them, and how the owner answers.

## 1. Attention items

Every "needs you" moment is one `AttentionItem`
(`Services/Attention/AttentionItem.swift`):

| Kind (`rawValue`)  | Raised by                                                  | Blocking |
| ------------------ | ---------------------------------------------------------- | -------- |
| `tool_approval`    | `ToolPermissionPromptService.enqueue`                      | yes      |
| `clarification`    | Chat `clarify` (`ChatSession+Attention`), background tasks | yes      |
| `workflow_dialog`  | Parked workflow forms (`NotificationService`)              | yes      |
| `config_approval`  | `ConfigApprovalQueue.requestApproval`                      | yes      |
| `computer_use`     | `ComputerUsePromptQueue.requestConfirmation`               | yes      |
| `secret_request`   | Sealed secret prompts                                      | yes      |
| `elicitation`      | `MCPElicitationPromptService`                              | yes      |
| `privacy_review`   | `PrivacyReviewService`                                     | yes      |
| `inbound_message`  | `ChannelMessageEventSource` (every channel kind)           | no       |
| `agent_notice`     | Agent notifications (`NotificationService`)                | no       |

`owner_approval` and `inbound_shared_run` belonged to agents shared with other
people. Nothing raises them any more; the raw values stay so that old rows still
decode.

An item carries the requester and the agent as `Participant`s, the session and
task it belongs to, the tool name (never arguments), the actions it offers
(`approve`, `approve_rest`, `deny`, `allow_for_conversation`, `reply`, `open`,
`dismiss`), an optional expiry, and once settled an `AttentionResolution`
(`outcome`, `surface`, `decidedBy`, `replyText`, and `redact` for a privacy
review).

`AttentionCenter` (`@MainActor`, `.shared`) owns the pending set:

- `raise(item, resolver:)` delivers the item to every channel that the owner's
  preferences route its category to, records which ones in `deliveredTo`, and
  emits a sequenced `raised` event.
- `resolve(id:with:)` runs the producer's resolver **once** (the first answer
  wins, later ones return false), retracts the item from every channel it
  reached, and emits `resolved`. An expired item resolves as `timed_out`.
- `retract(id:)` withdraws a non-blocking item, or a blocking one whose producer
  went away, without calling the resolver.
- Blocking items always resolve: a producer that is torn down resolves its item
  as `abandoned` (`AttentionProducers.abandoned`), and an answer given on the
  producer's own card resolves it inline.
- `settleFromProducer(id:with:)` records an answer the producer checked through
  its own channel. The case is a sealed secret, whose value never passes through
  the item.

## 2. Notification channels and preferences

- **In the app** (`in_app`): a toast, plus the **Inbox** badge in the sidebar.
- **Desktop** (`desktop`): `UNUserNotificationCenter` with actions (**Allow** /
  **Deny**, and **Reply** for questions and messages). Answering resolves the
  item with `surface = desktop`.

`NotificationPreferences` (`~/.orbita/config/notifications.json`) routes each
category (approvals, questions, messages, agent notifications) to any set of
channels. Settings → General → Notifications; every row is in
`SettingsSearchIndex`.

## 3. Naming participants

One formatter (`ParticipantFormatter`, `Services/Attention/Participant.swift`)
names people and agents on every surface: notification text, the inline card,
Insights and task timelines. An agent is shown by name plus short address, a
channel sender by the id its channel reported. A display name is never the only
thing shown. `Participant.key` (wallet, agent address, or
`channel:<kind>:<sender>`) identifies a participant across rows. Some kinds
(`owner_device`, `teammate`, `invite_peer`, `remote_agent`) exist only to decode
old rows.

## 4. Logging and display

- **Insights** (`AttentionActivityLogger`, observing `AttentionCenter`). Category
  `interaction`. A settled blocking item writes one row: method `APPROVE` /
  `DENY` / `ALLOW_CONVERSATION` / `REPLY` / `DISMISS` / `TIMEOUT` / `ABANDON` /
  `RETRACT`, status 200 / 403 / 408 / 499. A non-blocking item writes a `DELIVER`
  row when raised. See `docs/ACTIVITY_LOG.md`.
- **Task journal.** A blocking item on a task writes `approval_requested` and
  `approval_resolved` events with `TaskActor.participant`. While the task waits,
  its summary's **Waiting On** row names the pending request.
- **Console** (`AttentionLog`, `os.Logger` category `Attention`). Ids, kinds,
  outcomes, surfaces, channel ids, tool names.
- **Inbox** (sidebar row; tab id `approvals`): **Needs You** lists the blocking
  items waiting on the owner. Answered ones are in Insights → Interactions.

Tool arguments and results are never recorded by any of the above. Reply text and
item titles are Insights *content*, withheld when **Store Prompts and Responses**
is off. A secret request's reply is never stored anywhere.

## 5. Source map

| Concern                       | File |
| ----------------------------- | ---- |
| Item model, center, producers | `Services/Attention/AttentionItem.swift`, `AttentionCenter.swift`, `AttentionProducers.swift` |
| Channels, preferences         | `Services/Attention/NotificationChannels.swift`, `DesktopNotificationChannel.swift`, `NotificationPreferences.swift` |
| Participants and naming       | `Services/Attention/Participant.swift` |
| Inbox                         | `Views/Approvals/ApprovalsView.swift`, `Services/Attention/AttentionOpener.swift` |
| Logging                       | `Services/Attention/AttentionActivityLogger.swift`, `AttentionLog.swift`, `ConversationEventLog.swift` |
| Tests                         | `Tests/Attention/*` |

All paths are under `Packages/OsaurusCore/`.
