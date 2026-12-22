---
title: Server and API
summary: The local OpenAI-compatible HTTP server — endpoints, port, auth, and using ORBITA from other apps.
order: 110
---

# Server and API

ORBITA runs a local HTTP server so other apps, scripts, and SDKs can use your models. It speaks the OpenAI API (plus Anthropic and Ollama formats).

## Basics

- Default base URL: `http://127.0.0.1:1338`. The port and network exposure are changed only in the Server tab of the Settings UI (the chat assistant cannot change them); changing port/exposure restarts the server.
- List models: `GET /v1/models` — the models exposed in Server → Exposed Models: the models of your connected providers (Ollama, LM Studio and cloud accounts) and `foundation` (Apple's on-device model) when available.
- Chat: `POST /v1/chat/completions` (SSE streaming with `stream: true`). Also `POST /v1/responses` (Open Responses), Anthropic's `POST /v1/messages`, and Ollama's `/api/chat`.
- OpenAI SDK: set `base_url="http://127.0.0.1:1338/v1"` and any placeholder key (e.g. `"osaurus"`) on loopback; use a real access key from the Server tab if network exposure is on.

## Requiring a key from this Mac

By default, callers on this Mac need no key. Turning on Settings → Server → Server Settings → Authentication → **Require Access Key for Local Admin Routes** changes that for the routes that read chats, drive agents, run tools, or rewrite configuration: `/sessions`, `/agents` (and everything under them), `/attention`, `/conversations/*`, `/devices/*`, `/mcp/*`, `/admin/config/*` and `/admin/import/*`, with or without the `/v1` prefix.

- Without a valid access key (`Authorization: Bearer osk-v1…`) these return `401`. Inference and model routes (`/v1/chat/completions`, `/v1/models`, …) are unaffected.
- A request carrying a browser `Origin` header is refused with `403` (`browser_origin_refused`), key or not, unless that origin is listed by name in **Allowed Origins (CORS)**; `*` does not count. A listed origin still needs a key.
- An all-agents key gets the same local behavior as before. An agent-scoped key is confined exactly as it is for a remote caller.
- Siri / Shortcuts and local harness tokens keep working. The `orbita` command asks for approval instead (next section); scripts can still pass `--access-key KEY` or `OSAURUS_API_KEY`. Without either, `orbita import` still queues the bundle, and it applies the next time ORBITA opens.
- An ORBITA bundle can switch this (and add to Allowed Origins) during `orbita import`, through its `settings` object. Turning it off or adding an origin needs `--yes`.

## Approving the orbita command

With **Require Access Key for Local Admin Routes** or **Expose to Network** on, the `orbita` command (`list`, `run`, `config`, `mcp`, `workflow`, `agent`, …) does not need an access key. The first time a command run from Terminal is refused, ORBITA shows **Allow the orbita command-line tool?** on this Mac. **Allow** gives the command a token it keeps in `~/.orbita/cli/access-token` (readable only by you); later commands send it as `X-Osaurus-CLI-Token` and work without a prompt.

- The token works only from this Mac over loopback, never from the network or a browser page. ORBITA stores only its hash.
- **Don't Allow**, closing the prompt, or two minutes without an answer refuse the command. After **Don't Allow**, new requests are refused for 30 seconds.
- A command with no terminal (an MCP host, a script) never raises the prompt; it fails with a hint to run any `orbita` command in Terminal once.
- Starting a workflow and answering an agent run's tool approvals need the approval even with both switches off, so `orbita workflow run`, `orbita agent run` and `orbita mcp install` ask once in that case too.
- Settings → Server → Overview → **Command-Line Tool Access** shows whether the command is approved and has **Revoke**.
- The prompt is `POST /cli/access` (body `{"command": "list"}`); it answers `200` with `token`, `403 cli_access_denied`, `408 cli_access_timeout`, `409` while another prompt is open, or `429` during the cooldown.

## Workflows and agents from the command line

- `orbita workflow list | run | status | runs | cancel` runs your installed workflows. A form the run asks for is answered in the terminal; without one, the command exits `3` and the form waits in ORBITA. See the Workflows topic.
- `orbita agent list` and `orbita agent run <name|id|default> -p "…"` run an agent with its own model, memory and tools; piped input is added to the prompt, the answer goes to stdout and tool activity to stderr. `--session ID` continues a conversation. See the Agents topic.
- Routes behind them, all owner-only: `GET /workflows` (each workflow's id, name, `tool_name`, input schema and setup state), `GET /workflows/runs` (`?workflow=` and `?limit=`, newest first), `GET /workflows/runs/{id}`, `POST /workflows/runs/{id}/cancel` (`404 run_not_found`, `409 run_finished`), and `POST /workflows/{id}/run`, which only ORBITA's own Shortcuts actions and the approved command may call (`403 app_only` otherwise).
- An approved command's agent run in a terminal sends `X-Osaurus-CLI-Approval-Session`; its Ask cards show on this Mac as usual and are also listed by `GET /approvals?session=ID` and answered with `POST /approvals/{id}` (body `{"decision": "allow_once", "session": "ID"}`). Without the approved token those requests are refused with `403 cli_only`.

## Using ORBITA from Codex CLI

OpenAI's Codex CLI can run against your local models. Settings → Server → Overview has a **Use with Codex CLI** card: pick a model, then **Copy** the generated config or click **Add to ~/.codex** to write it. ORBITA adds a `[model_providers.osaurus]` table to `~/.codex/config.toml` (inside marked comments it maintains; the rest of the file is untouched) and writes an `osaurus` profile at `~/.codex/osaurus.config.toml` holding `model` and `model_provider`. Start Codex with `codex --profile osaurus`. `CODEX_HOME` is honoured when set.

- Codex only speaks the Responses API (`wire_api = "responses"`), so requests land on `POST /v1/responses`.
- With network exposure off, Codex on the same Mac needs no key. With it on, the generated block adds `env_key = "OSAURUS_API_KEY"`; create an access key and export that variable in the shell running Codex.
- If `config.toml` already defines `model_providers.osaurus` by hand, the write is refused rather than duplicated; remove the manual table first.
- The profile's `model_context_window` is the model's context length, capped by **Context Window Cap** (Server → Server Settings → Context Window). Codex compacts the thread against it.
- To resume a non-interactive run, put the profile before the subcommand: `codex exec --profile osaurus resume --last "…"`. Placed after `resume` the flag is rejected, and without it Codex uses OpenAI instead of ORBITA.

## Two ways to run tools

- `POST /v1/chat/completions` is strict OpenAI semantics: ORBITA returns `tool_calls` and your client executes them. No ORBITA memory or skills are injected.
- `POST /agents/{id}/run` runs a full server-side agent loop (what in-app chat uses): the agent executes its own tools, with memory and context. Tool iterations follow Settings → Chat → Advanced → Max Tool Attempts (30 by default, up to 120).
- Tools set to Ask are declined on an HTTP run, since nobody can click the card, except for the approved `orbita agent run` in a terminal, which answers it.
- Dangerous tools (`file_write`, `file_edit`, `shell_run`, `git_commit`, …) are denied to external HTTP callers by default. An authenticated remote run (Secure Channel, agent-scoped key) of an agent with a working folder gets `file_read`, `file_write` and `file_edit` confined to that folder.

## Sessions and caching

Pass an optional `session_id` to group turns.

## Server settings you can change

Port, network exposure, allowed origins, proxy, access keys, **Context Window Cap** and request limits are in Server → Server Settings. Temperature and the other sampling values come from the backend unless the request sets them. Server → **API Reference** lists every endpoint with copyable examples; Insights shows live request/response traffic. Structured output with `response_format: json_schema`, `/v1/completions` and local image editing or upscaling are not offered.

## MCP surface

`GET /mcp/tools` and `POST /mcp/call` expose ORBITA tools over HTTP; `orbita mcp` runs ORBITA as a stdio MCP server for other AI apps, and `orbita mcp --workflows` adds your workflows as tools. `orbita mcp install --client cursor|claude-code|claude-desktop|codex` registers it with an app and approves the command (see the MCP topic). With **Require Access Key for Local Admin Routes** or **Expose to Network** on, approve the command once (run `orbita mcp install` or `orbita list` in Terminal and click **Allow** in ORBITA); a host can also pass `--access-key KEY` or `OSAURUS_MCP_ACCESS_KEY`.

## Configuration endpoints (loopback only)

The declarative configuration surface (see the Declarative Configuration topic) is also exposed over local HTTP for automation:

- `GET /admin/config/export` — the current setup as a YAML document (never contains secrets).
- `POST /admin/config/plan` — body `{"yaml": "<document>"}` (or `{"template": "<name>"}`), optional `"prune": true`; returns the diff without changing anything.
- `POST /admin/config/apply` — same body; high-risk changes return `409` with the risk list until re-sent with `"confirm_high_risk": true`.

Unlike other admin routes, these are strictly restricted to local (loopback) callers — an access key never admits a remote caller, even with network exposure on. With **Require Access Key for Local Admin Routes** on, local callers also need a key. The `orbita config` CLI wraps these endpoints; it uses its approval from ORBITA (see below), or `--access-key KEY` / `OSAURUS_API_KEY` when given.
