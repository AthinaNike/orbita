# Agent Channels

Agent Channels are provider-neutral communication connections that expose the
same agent actions across email, n8n and custom HTTP channel definitions.
Messages.app is a separate Apple app tool, not a channel (see
[`APPLE_APPS.md`](APPLE_APPS.md)).

## Standard Actions

- `diagnostics`
- `list_spaces`
- `list_rooms`
- `read_messages`
- `read_thread`
- `search_messages`
- `draft_message`
- `send_message`
- `reply_thread`
- `edit_message`
- `delete_message`
- `add_reaction`
- `remove_reaction`
- `send_typing`

The model-facing tools use these standard verbs through `agent_channel_*`
tools. Provider-specific adapters translate the standard action into the
provider API. Email is the only native adapter; every other connection is `n8n`
or `custom_http`. The verbs that a connection does not support are refused by its
action policy.

The `agent_channel_*` tools are native dynamic tools. They are available to the
app runtime and can be loaded through the capability flow, but they are not part
of the always-loaded prompt baseline. They are also denied to external HTTP/MCP
surfaces; channel reads and writes must originate from the ORBITA app surface
where connection policy, confirmations, and local credentials are available.

Each connection also reports provider-neutral action policy metadata in
`agent_channel_list_connections` and `agent_channel_diagnostics`:

- `effect` is one of `read_only`, `draft`, `confirmed_write`,
  `relay_receive`, or `unsupported_configured_only`.
- `status` is one of `available`, `unavailable`, `configured_only`,
  `unsupported`, or `disabled`.
- `requires_confirmation` is true for provider write actions that must receive
  `confirm_send: true`.
- `dedupe_key`, `idempotency_required`, and `constraints` explain the
  confirmation, allowlist, and duplicate-suppression contract an adapter must
  honor.

Relay receive is reported separately as `relay_receive_policy` because there is
not yet a model-facing receive tool. The standard relay policy reports whether
the connection requires a stable provider event id, acknowledges duplicates
without dispatching the same event again, persists a normalized external
message snapshot, and treats cursor updates as optional.

Relay receive also reports `inbound_authorization`. This is the provider-neutral
pre-dispatch gate an adapter must apply before external content reaches agent
context or tool input. The default decision is deny. A receive event is
dispatchable only when it has a stable provider event id, is not a replay when
the message store can check seen events, targets an allowlisted group/space
when one is configured, targets an allowlisted room/channel, comes from an
allowlisted sender, and is not a bot or self message unless the connection
explicitly allows those message types. If provider event ids are required, an
adapter must provide the message store before an otherwise valid event can be
allowed; missing replay state fails closed. Inbound authorization also requires
an explicit connection id and never falls back to another connection. Group/space-scoped events fail closed when a space id is present
but no space allowlist is configured, unless the connection explicitly opts into
`allowUnscopedSpaces`. Each decision carries an `audit_decision_reason` so
denied relays can be logged without exposing secrets or external message
content.

## Configuration

Non-secret channel definitions live in `agent-channels.json`. Secrets should be
stored separately in Keychain and referenced by name.

The connection center can create, edit, delete, export, import, and diagnose
JSON-backed channel definitions. It also hosts the email account settings, so
nobody needs to hand-edit configuration files.

Connection kinds are `email`, `n8n`, and `custom_http` (`email` is native only, with the reserved
connection id `email`; see [Email Connection](#email)). The `n8n` kind is a secret-verified generic inbound
webhook with pollable replies; see `docs/AGENT_CHANNELS_N8N.md` for its
connection block, envelope contract, and topology notes.

```json
{
  "schemaVersion": 1,
  "connections": [
    {
      "id": "ops-webhook",
      "name": "Ops Webhook",
      "kind": "custom_http",
      "enabled": true,
      "supportedActions": ["diagnostics", "send_message"],
      "spaceAllowlist": ["ops"],
      "readRoomAllowlist": [],
      "writeRoomAllowlist": ["alerts"],
      "writeEnabled": true,
      "defaultReadLimit": 25,
      "inboundAuthorization": {
        "senderAllowlist": ["user-1"],
        "roomAllowlist": ["alerts"],
        "allowUnscopedSpaces": false,
        "allowBotMessages": false,
        "allowSelfMessages": false,
        "requireProviderEventId": true,
        "auditDecisionReason": "ops_webhook_receive_gate"
      },
      "secrets": [
        { "name": "bearer", "keychainId": "ops_webhook_token" }
      ],
      "customHTTP": {
        "baseURL": "https://hooks.example.test",
        "allowedHosts": ["hooks.example.test"],
        "allowedMethods": ["POST"],
        "allowInsecureHTTP": false,
        "timeoutSeconds": 15,
        "maxResponseBytes": 131072,
        "actions": {
          "send_message": {
            "method": "POST",
            "path": "/rooms/{{input.room_id}}/messages",
            "headers": {
              "Authorization": "Bearer {{secret.bearer}}",
              "Content-Type": "application/json"
            },
            "bodyTemplate": "{\"text\":{{input.content}}}",
            "successStatusCodes": [200, 201, 202],
            "responseMapping": {
              "idPath": "id",
              "contentPath": "text",
              "timestampPath": "created_at"
            },
            "idempotency": {
              "header": "Idempotency-Key",
              "responseIdPath": "id"
            }
          }
        }
      }
    }
  ]
}
```

Custom JSON execution is implemented as a configuration-only adapter behind the
standard `agent_channel_*` tools. It does not add provider-specific standalone
tools. Each configured action must map to a standard Agent Channel action, and
the runner enforces the same read/write gates as native adapters before it
builds an HTTP request.

### Inbound routing is automations; the channel sheet edits them

A connection no longer names the agent that answers it. Which agent or
workflow handles an incoming message is a `channel_message` **automation**
(an *event* in code; `docs/AUTOMATIONS.md`): source `{ kind, connectionId, roomIds, aliases,
requireMention, continueThreads }`, an action (agent + instructions, or
workflow + input mapping), queueing, and a reply policy (`autoReply` for
agents, `replyWithWorkflowOutput` for workflows). A connection can have any
number of events.

The email sheet is the same five steps
(`AgentChannelProviderSetupSection`): **Connect** (account and access),
**Receiving** (rooms and people), **Routing**, **Sending**, and **Test**.
Routing is `ChannelRoutingSection` (`Views/Event/ChannelRoutingSection.swift`),
built from `ChannelAgentRoster`
(`Services/AgentChannel/ChannelAgentRoster.swift`), a pure model over the
connection's events plus the effective posting bindings:

- **Who answers messages** is a flat table with one row per channel
  automation (a *rule*): **Where** (rooms, or Any room, plus badges for
  aliases, *Only when mentioned* and filters), **Who answers** (an agent or a
  workflow), **Replies** (agents: *Automatically* / *After approval*;
  workflows: *Posts the output* / *Doesn't reply*, or *Replies from its
  steps* when the workflow has a `reply` step), and whether it is on. Many
  agents across many rooms is just more rows.
- **Add Rule** → `EventManager.create` (`ChannelAgentRoster.newRule`); the row
  menu has **Edit…** (the full automation editor, in place), **Duplicate for
  another room…** (`ChannelAgentRoster.duplicate`) and **Delete**. The
  Replies picker writes `reply.autoReply` / `replyWithWorkflowOutput`.
- **Where messages go** under the table is a plain-language summary
  (`routingLines`) with warnings (`routingWarnings`) when no rule is on, when
  readable rooms reach no one, when several targets answer the same messages,
  or when a rule has no agent.

**Sending** holds **Agents that post on their own** (`ChannelPostingSection`):
agents that may start a message unprompted, written with
`AgentChannelConnectionManager.upsertBinding` for one stored binding per
writable room (`ChannelAgentRoster.postingBindings`, ids `place-<conn>-<room>-
<agent8>` so they never collide with automatic `auto-` ids; *Without asking*
confirms first). The connection card's detail is "Answered by X, Y"
(`AgentChannelConnectionCenterView.routingSummary`, agent and workflow names,
de-duplicated), or "Nobody answers here yet — messages stay in the inbox".
The agent's Channels tab shows the same roster per connection as a read-only
**On Channels** list (`ChannelAgentRoster.agentOverview`) with **Edit in
Channels** (`pendingChannelConnectionId`).

- Every channel service (email, n8n, custom HTTP) runs its own gates first — connection enabled, allowlists,
  bots/self, dedupe — and then hands the message to
  `EventManager.ingestChannelMessage`. `EventMatcher.rankChannelEvents` picks
  the winning tier (alias match, then room-scoped, then any-room); every event
  in that tier fires, each with its own mention gate.
- Agent events run through `AgentChannelInboundRelay` (per-conversation
  session, steering of a running turn, typing/acks, sanitized reply). Workflow
  events go through the event queue and reply via `ChannelReplySink`.
- A message no event claims is dropped with reason `no_event_configured`;
  connection badges and card details read the same listener snapshot
  (`EventManager.channelListeners(kind:connectionId:)`).
- The legacy `inboundDispatch` block (`enabled`, `targetAgentId`/`target`,
  `routes`, `requireMention`, `continueThreads`, `autoReplyEnabled`) is read
  once by `EventMigration` and turned into one event for the default agent
  plus one per route (stable ids, disabled when the block was disabled). It
  is dropped from the platform file on its next save. Declarative
  `channels.<platform>.inbound_*` keys are translated into the platform's
  any-room event.

## Proactive Publishing (Where It Can Post)

Schema v2 of `agent-channels.json` adds a top-level `bindings` array: provider-
neutral agent→destination routes that let an agent publish to a channel during
a normal run (chat, a schedule or folder automation, or a self-scheduled
wake-up) without an inbound message trigger. The UI calls a binding a *place*
(Add Place / Customize Place). A v1 file decodes with empty bindings, so existing
installs stay proactive-off by default.

```json
{
  "schemaVersion": 2,
  "connections": ["..."],
  "bindings": [
    {
      "id": "daily-report",
      "agentId": "00000000-0000-0000-0000-000000000001",
      "connectionId": "ops-webhook",
      "roomId": "alerts",
      "threadId": null,
      "label": "Team standup channel",
      "guidance": "Post the daily summary at the end of the scheduled run.",
      "allowedSources": ["schedule", "self_schedule"],
      "outboundMode": "confirm",
      "ratePolicy": { "maxSendsPerHour": 10, "minSecondsBetweenSends": 30 },
      "enabled": true
    }
  ]
}
```

Key properties of the model:

- Bindings are edited on the channel: Settings → Channels → the platform →
  **Sending** → **Agents that post on their own** writes one stored binding
  per room the bot may post in, all with the chosen mode (see "Inbound
  routing" above). The built-in Default agent cannot answer messages but can
  be added posts-only; its row's **Edit places…** opens the per-room place
  editor in a sheet (`AgentChannelDefaultAgentPostingSheet` hosting
  `AgentChannelAgentDestinationsSection`), which is also the only UI that
  still reaches the `draft` mode and per-binding guidance, sources, rate
  policy and thread pinning. The agent's Channels tab is read-only
  (**On Channels**, Edit in Channels). Each binding
  names a single agent, a connection (native or custom), a room, an optional
  thread, operator-facing "when to use" guidance, the run sources it may be
  used from, an outbound mode, and a rate policy. New bindings get an
  auto-generated slug id; rooms are picked from live discovery, and run
  sources, rate limits, and thread pinning live behind Advanced with safe
  defaults.
- `outboundMode` decides what `agent_channel_publish` does: `off` refuses,
  `draft` records a local draft with no provider I/O, `confirm` shows an
  interactive approval card on attended runs and queues a pending outbox item
  on unattended runs, and `autonomous` sends directly while still passing
  every host gate (write allowlists, rate policy, kill switch).
- When an agent has at least one usable binding, its system prompt gains a
  dynamic "Where It Can Post" section listing binding ids, labels, modes,
  and guidance for the current run source, and the narrow
  `agent_channel_publish(binding_id, content, intent_key, thread_id?)` tool is
  exposed. The model never supplies a raw connection or room for proactive
  sends; an optional `thread_id` is honored only when the binding does not pin
  a thread itself, and a conflicting thread is refused.
- **Run-source provenance gate (0.22.17+).** Bindings are usable only from
  run sources that map into the binding vocabulary (`chat`, `schedule`,
  `watcher`, `self_schedule`). Schedule events run as `schedule` and folder
  events as `watcher`. Runs triggered by plugins, HTTP, webhook events, or an
  inbound channel message map to none of these, so they get no Where It
  Can Post section, no `agent_channel_publish` tool, and the publish
  service refuses them with `run_source_not_allowed` even if the tool is
  somehow invoked. The reply path for an inbound channel message is the
  relay's sanitized auto-reply, gated by the answering event's reply policy
  ("Send the agent's reply without asking"); with it off the reply stays
  local and the inbound activity list records `agent_replied` with reason
  `auto_reply_disabled`.
- Every publish flows through a durable outbound-intent ledger keyed by
  (agent, binding, `intent_key`). Replaying an intent key returns the prior
  result instead of sending again. Provider failures are classified:
  deterministic rejections (auth, permissions, unreachable host) park as
  retryable `failed` rows that a retry re-claims via compare-and-set, while
  ambiguous failures (timeout after dispatch, 5xx, undecodable success) park
  as `delivery_unknown` — never auto-retried, resolvable only by the operator
  (mark sent, discard, or explicitly resend). Interrupted `sending` rows from
  a crashed run are reconciled to `delivery_unknown` at startup.
- Policy checks and the provider write for one binding are serialized by a
  per-binding lock inside the publish actor, so two concurrent sends can never
  double-spend the binding's hourly or min-gap rate headroom.
- If the user configures a global `.ask` policy on `agent_channel_publish`,
  unattended runs (schedule/watcher/self-schedule) queue the message for
  operator approval instead of stalling on a card nobody can answer — even for
  `autonomous` bindings (strictest wins).
- The Outbox page (Settings → Channels → Outbox) shows unresolved work first
  (pending approvals, unknown deliveries, drafts) with paginated terminal
  history below; terminal rows are pruned after 30 days while unresolved rows
  are retained indefinitely. Approving, sending a draft, or retrying an
  unknown delivery opens an exact-payload review sheet and re-runs the full
  authorization matrix against current settings; an item whose binding route
  (connection/room/thread) or allowed run sources changed since it was queued
  is refused instead of silently rerouted.
- Lifecycle safety: saving a binding validates that its agent and connection
  exist; deleting a connection cascade-disables its bindings (recreating the
  same connection id never silently reactivates them); deleting an agent
  removes its bindings; imported configurations arrive with autonomous or
  unresolvable bindings disabled until the local operator re-acknowledges
  them, and materially repointing a binding resets its autonomous
  acknowledgement.

See `AGENT_CHANNEL_SECURITY.md` for the authorization matrix and the
distinction between proactive publishing and reactive reply tokens.

## Safe Custom JSON Runner

Custom JSON channels are bounded HTTP adapters for services that expose simple
JSON APIs. They are intended for connector-style integrations, not arbitrary
network browsing.

Request safety:

- `baseURL` must be an absolute HTTP(S) URL. HTTPS is required unless
  `allowInsecureHTTP` is true.
- `allowedHosts` limits the final request host. When omitted, only the base URL
  host is allowed.
- `allowedMethods` limits methods globally per connection. Each action method
  must be an uppercase token and must be allowlisted.
- Action `path` values must start with `/` and cannot contain `//`, `://`, `?`,
  `#`, or control characters.
- Localhost, loopback, RFC1918 private IPv4 ranges, link-local/cloud metadata
  addresses, carrier-grade NAT, multicast, IPv6 loopback, IPv6 link-local, and
  IPv6 unique-local hosts are denied before dispatch.
- Redirects are disabled by the default runner session.
- Request bodies are capped, responses are capped by `maxResponseBytes`, and
  action-level timeout/response limits are clamped.
- Headers cannot override `Host`, `Content-Length`, `Connection`, or
  `Transfer-Encoding`, and header names/values reject invalid control data.

Read/write gates:

- `list_rooms` checks `spaceAllowlist` when it is non-empty.
- `read_messages`, `read_thread`, and `search_messages` require room ids in
  `readRoomAllowlist`.
- `draft_message`, `send_message`, and `reply_thread` require `writeEnabled`
  and target ids in `writeRoomAllowlist`.
- `send_message` and `reply_thread` also require `confirm_send: true`.
- `draft_message` is a local dry run. It returns a redacted request summary and
  never dispatches HTTP.
- The custom runner has an injectable authorization policy hook so tests and
  future shared Agent Channel contracts can deny a standard action after the
  static allowlists pass and before HTTP dispatch.

Templates:

- Supported placeholders are `{{input.name}}`, `{{connection.id}}`,
  `{{connection.name}}`, `{{connection.kind}}`, `{{secret.name}}`, and
  `{{idempotency.key}}`.
- Path placeholders are percent-encoded as path segments.
- Query and header placeholders render as raw strings, after newline/header
  validation.
- JSON request bodies are parsed after rendering. For JSON fields, leave
  placeholders unquoted: use `"text":{{input.content}}`, not
  `"text":"{{input.content}}"`. The renderer inserts a valid JSON literal, so
  quotes and braces inside user content cannot escape into sibling fields.
- Non-JSON request bodies may be static, but cannot contain placeholders. This
  avoids form/XML/text body injection through user-controlled message content.
- Unknown placeholders, missing inputs, missing secrets, and malformed rendered
  JSON reject the action before dispatch.

Secrets:

- The JSON file stores only `secrets` references:
  `{ "name": "bearer", "keychainId": "ops_webhook_token" }`.
- Runtime lookup uses Keychain entries under plugin id
  `osaurus.agent-channel.<connection_id>` for the default agent, trying
  `keychainId` first and then `name`.
- Diagnostics report secret names and placeholder references only. They do not
  resolve or print raw secret values.
- Provider error bodies and mapped raw JSON are scrubbed for any resolved secret
  values before they enter tool output.

Body signatures:

- An action may carry `bodySignature`
  (`{ "header": "X-Osaurus-Channel-Signature", "secretName": "webhook",
  "algorithm": "hmac_sha256", "prefix": "sha256=" }`). After the body is
  rendered, the runner computes HMAC-SHA256 over the exact request bytes with
  the named secret and attaches `<prefix><hex>` in the configured header.
- Signing happens after all template, host, method, and write gates pass; a
  missing signing secret rejects the action before dispatch. The `n8n` outbound
  preset uses this to sign pushes so the receiving workflow can verify them.

Responses:

- `responseMapping.itemsPath` selects arrays for `list_spaces`, `list_rooms`,
  `read_messages`, and `search_messages`; defaults are `spaces`, `rooms`, and
  `messages`.
- `idPath`, `namePath`, `roomIdPath`, `threadIdPath`, `contentPath`,
  `authorIdPath`, `authorNamePath`, `timestampPath`, and `cursorPath` select
  fields inside provider objects.
- Mapping paths are bounded: at most 160 UTF-8 bytes, 12 dot-separated
  segments, no empty/control/template/wildcard/bracket syntax, and array
  indexes must be 1,000 or lower. Mapped row output is capped at 100 rows.
- Read and search results are marked `partial: true` because the runner only
  proves the provider response slice it fetched.
- Successful writes return `partial_write: false` and
  `delivery_status: "confirmed"`.
- If cancellation, transport failure, HTTP failure, or malformed write response
  happens after dispatch, tool failures include a `partial_write_status` such as
  `cancelled_after_dispatch`, `transport_unconfirmed`,
  `http_status_unconfirmed`, or `malformed_write_response`.
- When a write receives a 2xx response but JSON parsing or response mapping
  fails, the idempotency ledger preserves an unconfirmed terminal state for the
  key so an immediate retry cannot duplicate the delivery.

Idempotency:

- Configure `idempotency.header` to send an idempotency key with write actions.
- Configure `idempotency.keyTemplate` when the provider requires a specific key
  format; otherwise ORBITA derives a stable key from connection id, action,
  target, and content.
- Configure `idempotency.responseIdPath` when the provider's id field differs
  from the normal response mapping.
- Repeated write attempts with the same completed key are suppressed in-process
  and return `delivery_status: "duplicate_suppressed"` without dispatching
  another HTTP request. Concurrent repeats while the first request is still in
  flight are reserved and return
  `delivery_status: "duplicate_in_flight_suppressed"` without a second
  delivery attempt.

Diagnostics:

`agent_channel_diagnostics` for a custom JSON connection is a dry run. It
validates base URL safety, configured method allowlists, header names, template
inputs, secret reference names, response mapping presence, idempotency presence,
and per-action request shape without resolving secrets or making network
requests.

## Connection Center Validation

The connection center validates channel definitions before saving:

- Custom HTTP connections require an HTTP or HTTPS base URL.
- Custom HTTP base URLs run through the same blocked-host policy used by the
  runner, so localhost/private/link-local targets are rejected before save.
- Custom action names must match supported standard actions.
- HTTP action paths must start with `/`.
- Header/query fields and secret references reject line breaks.
- `responseMapping` paths and `idempotency.responseIdPath` must satisfy the
  same bounded response-path rules used at runtime.
- Secret references store only `name=keychain-id` pointers, not raw credentials.

## Email Connection

Email is a native channel kind (`AgentChannelKind.email`) with the reserved
connection id `email` (`AgentChannelConnection.nativeEmailConnectionId`). It
replaces the retired email automation trigger (see
[AUTOMATIONS.md](AUTOMATIONS.md) for the migration) and reuses its mail
accounts: `SourceConnection`s of type `.imap` or `.mailApp`, passwords in
`SourceCredentialVault`.

- **Configuration** is `email.json` (`EmailChannelConfiguration`, stored by
  `EmailChannelConfigurationStore`): watched `accounts` (connection id,
  mailboxes, unread-only, include body, body cap, poll interval, catch-up),
  `senderAllowlist`, `receiveEnabled`, `writeEnabled`,
  `draftUnsentReplies`, `defaultReadLimit`. Declaratively it is
  `channels.email` (`read_allowlist` = rooms, `sender_allowlist`,
  `write_enabled`, `default_read_limit`, `routing`); there is no
  `bot_token_ref`, `write_allowlist` or `posting`, and the planner checks
  each room against the existing mail accounts.
- **Routing model.** Space = mail account id; room =
  `<connection id>/<mailbox>` (`EmailChannelConfiguration.roomId`); thread
  = the message's thread id, else its Message-ID; provider event id =
  `email:<connection>:<Message-ID>`. The room is the readable allowlist,
  so a watched mailbox is readable and nothing else is.
- **Receive** (`EmailChannelTransportRuntime`): one `SourceRuntimeSupervisor`
  poll scope per `emailchannel:<connection>:<mailbox>` over the
  `MailboxFetcherFactory` fetchers, cursors in `event_source_state`. A
  newly watched mailbox starts at its newest mail; at launch the cursor is
  kept and the account's `catchUp` decides what the first tick delivers.
  Account problems (`EmailFetchError.haltsChecks`) halt the scope until the
  account or `email.json` changes or Check Now; Mail closed or Automation
  denied waits without backoff. Health is per room
  (`transportId(roomId:)`).
- **Gates** (`EmailChannelService.ingest`): `authorizeInboundMessage` with
  the sender allowlist (addresses or `@domain`, deny by default), automated
  senders (`noreply`, `mailer-daemon`, `postmaster`, …) as bots and an IMAP
  account's own address as self; `recordReceiveEvent` dedupes by provider
  event id; then the remote safety gate and
  `EventManager.ingestChannelMessage`. The run payload has `message.*` plus
  `email.*` (`ChannelInboundMessage.extraPayload`).
- **Reply** (`agent_channel_reply_thread` and automatic replies): to the
  sender of the latest received message in the thread, never reply-all,
  only when `writeEnabled` and the global write switch are on and
  `confirm_send` is true. Mail app accounts call `MailService.reply(send:
  true)`; IMAP accounts send through `SMTPClient` (Network.framework,
  implicit TLS on 465, plain only to loopback, `AUTH PLAIN`/`LOGIN`, dot
  stuffing) with a message from `EmailMessageBuilder` (`In-Reply-To`,
  `References`, `Re:` subject). With `draftUnsentReplies`, a reply held
  for approval on a Mail app account is saved as a Mail draft. Known gaps:
  no STARTTLS, and SMTP replies are not appended to Sent.
- **Actions**: `diagnostics`, `list_spaces`, `list_rooms`,
  `read_messages`, `read_thread`, `search_messages`, `reply_thread`. Proactive
  `send_message`, edits, reactions and attachments are
  `unsupportedKind`; Email is excluded from proactive posting and
  auto-destinations.
- **UI**: `EmailSettingsView` (Connect, Receiving, Routing, Sending,
  Test), opened from the Connection Center and Add Channel; catalog row
  `agentChannels.email`.
- **Tests**: `Email/EmailChannelServiceTests`,
  `Email/EmailChannelTransportRuntimeTests`, `Email/SMTPClientTests`.

## Message State And Dedupe

Agent Channels keep provider-neutral message state in
`agent-channels/messages.sqlite`. The store is opened through the same
SQLCipher-aware storage stack as chat history, memory, and tools, and is
included in storage export/key rotation.

The schema is intentionally provider-neutral:

- `channel_messages` stores inbound and outbound message snapshots keyed by
  `connection_id + room_id + provider_message_id`, including normalized image,
  audio, video, and file attachment metadata.
- `channel_seen_events` stores receive-side event ids keyed by
  `connection_id + provider_event_id`.
- `channel_receive_cursors` stores optional per-room cursors for polling or
  relay catch-up.
- `channel_audit_events` stores redacted receive/action decisions so operators
  can prove whether an external message was accepted, denied, or treated as a
  duplicate while keeping copied support evidence bounded and best-effort
  redacted.

Adapters should write message snapshots whenever they read or send a message, so
repeated reads cannot duplicate the same provider message in the local store.
The store keeps only the newest 1,000 message snapshots per connection/room pair
so busy channels do not grow the database without bound. Attachment metadata is
preserved, and inbound agent turns receive it inside the same untrusted-content
envelope as message text; credentials are never included. Read and search results
reflect messages that were authorized at ingest time. If sender allowlists are
tightened later, previously stored snapshots may remain readable until they age
out or are pruned.

Webhook receivers should follow this sequence:

1. Verify the provider secret/signature before parsing user-visible content.
2. Build a stable provider event id, such as an email message id or
   the envelope's `event_id`. Do not use session-scoped sequence
   numbers that can change when a provider replays the same logical message. If
   a connection explicitly opts out of provider event ids, the authorization
   request must carry the stable provider message id instead.
3. Run the connection's inbound authorization gate before adding message text
   to agent context or tool input. Unauthorized groups/spaces, rooms, senders,
   bot messages, self messages, duplicate events, and missing replay state must
   be acknowledged or dropped according to the decision reason without
   dispatching to an agent.
4. Call
   `recordReceiveEvent(connectionId:providerEventId:authorization:message:cursor:)`
   with the authorization decision from step 3. The store enforces that the
   decision is an `allow` decision for the same connection, event or provider
   message id, room, and sender before writing any receive state. A result with
   `disposition == denied` or `shouldDispatch == false` must be acknowledged or
   dropped without agent dispatch.
5. Dispatch only the normalized stored snapshot as untrusted external data.
6. Preserve the cursor returned by the provider when one exists.

Before step 5, adapters should also pass the normalized external text through
`ChannelRemoteSafetyGate.shared`. The shared remote safety gate rate-limits
authorized senders, requires fresh reply-token proof before dangerous remote
approvals or Computer Use starts, limits concurrent remote Computer Use tasks
per sender, and produces a typed untrusted-content assessment. Channel-returned
status, result, and artifact text should be sanitized with the same gate so
reply tokens, credentials, and oversized result payloads are not echoed back
into a shared room.

When a remote action requires a reply token, adapters must pass the raw token
through `ChannelReplyTokenService` first and send only the service-produced
validation into the remote safety gate. The gate assumes that cryptographic
signature verification and durable nonce consumption have already happened.

The helper performs the event dedupe insert, normalized inbound message
snapshot write, per-room pruning, and optional cursor update in one transaction.
Adapters should not dispatch before this call succeeds. When a connection opts
out of provider event ids, the helper still requires an allow decision and uses
the normalized provider message id, bound into that allow decision, to suppress
duplicate dispatch for the same message snapshot.

Receive decisions also write a redacted audit row. Accepted rows record whether
the normalized snapshot was inserted and dispatchable. Duplicate rows record
that the provider event or message snapshot was acknowledged without a second
dispatch. Denied rows record the typed denial reason before any message reaches
agent context. Audit summaries are redacted at write time and exports omit raw
payload JSON so support bundles can be copied without intentionally leaking
channel secrets. Redaction is best-effort and targets known credential, token,
email, and phone shapes; unknown secret shapes should still be handled with the
same care as any diagnostic export.

The audit ledger is retention-bounded. The store keeps at most 10,000 audit rows
per connection by default and also exposes explicit time-based pruning for
maintenance jobs. This keeps repeated denied or replayed traffic from growing
the channel database without bound.

## Inbox And Audit Workbench

`AgentChannelAuditWorkbenchService` backs two views. **Automations → ⋯ →
Channel Messages** (`AutomationHistoryView`) shows receive decisions that never
reached an automation — denied, failed, and unclaimed (`unclaimed_message`
rows written by `EventManager.ingestChannelMessage` with the `no_event_*` /
`mention_required` reason) — and messages taken as a workflow form's answer,
with received/denied/duplicate counts and a copyable redacted JSON export for
one connection or all of them. Automation runs are not listed there; they are
tasks in **Tasks → History**. Each
connection's diagnostics (`AgentChannelInboundActivityListView`) shows its
recent inbound stages and the newest redacted inbox messages. The Channels tab
itself has only **Channels** and **Outbox**; the former Activity tab is gone.

This workbench is diagnostic evidence, not an authorization layer. Adapters
must still run provider verification, inbound authorization, replay checks,
reply-token validation, and remote safety gates before dispatching or writing to
a channel. The workbench helps maintainers and operators answer: "Did this
group message come from an authorized sender, and if not, why was it dropped?"

The email adapter and the n8n / custom HTTP receivers all share this durable message,
duplicate-filtering, and redacted audit layer.

## Async Channel Substrate

Async inbound channels should build on the shared substrate in
`Models/AgentChannel` and `Services/AgentChannel` before dispatching an agent
turn. The substrate captures the reusable contracts:

- Verify the webhook or source first with either a shared-secret header or an
  HMAC-SHA256 body signature. Verification failures are typed and never include
  the configured secret in diagnostics.
- Evaluate sender policy with blocklists, allowlists, default disposition, and
  bot-sender handling before parsing user-visible content into a prompt.
- Create an idempotency key from the connection plus the provider event id and
  register it through the Agent Channel message store. Duplicates should be
  acknowledged without creating another dispatch.
- Derive the chat session partition from `(agent_id, connection_id,
  provider_conversation_id, provider_thread_id, salt)` using a hash-backed
  external session key. Provider routing ids stay out of model-visible prompt
  text and sidebar grouping keys.
- Mint an opaque reply token for each inbound turn. The token is what the agent
  sees; the token registry holds the provider conversation/thread/reply address,
  agent scope, session id, task id, issue time, and expiry. The registry prunes
  expired bindings on issue/resolve activity and exposes explicit pruning for
  adapter maintenance jobs.
- Track artifact forwarding with typed statuses (`queued`, `forwarded`,
  `skipped`, `blocked`, `failed`) so adapters can report whether shared
  artifacts were actually delivered to the remote channel.
- Emit bounded in-memory audit events with typed status/failure values and
  hashed audit keys rather than raw provider event or routing ids. Adapters
  that need durable audit evidence should drain these events into their own
  channel store or support artifact.

The substrate is not a provider implementation. Email
and custom adapters still own provider payload parsing, provider API
calls, rate-limit behavior, and channel-specific formatting. They should share
these contracts so retries, reply routing, session partitioning, and audit
event semantics behave consistently across channel families.

### Generic inbound webhook route

`POST /channels/{kind}/{connection_id}/inbound` and
`GET /channels/{kind}/{connection_id}/tasks/{task_id}` are the first inbound
transport built directly on the substrate rather than on a provider SDK.
`AgentChannelWebhookIngress` owns both routes; the `HTTPHandler` shim only
copies the raw body, captures source IP / loopback facts, and
hops off the event loop. The `/channels/` prefix is exempt from the server
bearer gate because the connection secret (shared header or HMAC-SHA256 over
the raw body) is the credential, verified through
`AgentChannelAsyncSubstrate.verifyWebhookSource` before the body is parsed.

Pipeline: resolve connection → remote transport policy (`426` for non-loopback
plaintext unless the connection allows it) → verify → parse envelope →
`authorizeInboundMessage` (fail-closed sender and room allowlists) →
`recordReceiveEvent` (dedupe on `event_id`) → `AgentChannelInboundRelay.submit`
→ `202` with `task_id`, `session_id` and `poll_url`. The task id equals the
session partition id, so the poll route can locate the task deterministically
and the ingress can prove ownership per connection. Poll output passes through
`ChannelRemoteSafetyGate.sanitizeResult`.

`n8n` is the only kind that accepts the route today; other kinds return
`400 unsupported_kind`. Provider adapters that want pull-based replies should
add themselves to the ingress rather than open new bearer-exempt paths.
