---
title: Troubleshooting and Support
summary: Common fixes, diagnostics, and where to get help.
order: 180
---

# Troubleshooting and Support

## Quick checks

- Model not responding or slow: check that Ollama or LM Studio is running, that the model is downloaded there (`ollama list`) and that it fits in RAM (`ollama ps`); a smaller or more-quantized model often fixes it. Providers shows whether ORBITA is connected to it.
- Tools not being used: make sure the agent has Tools on and the tools assigned (Abilities → Tools; in **Auto** mode, **Auto-discover relevant tools** under **Tool Settings** loads more of them on demand), and use a model with good tool calling.
- Provider shows Error: open the provider card for the exact message; re-check the API key (Providers tab), then use the connectivity center's reconnect.
- New skill/plugin/MCP tools not appearing mid-chat: start a new chat so the session's capability manifest refreshes.
- Port already in use: change the server port (Server tab or ask the assistant); ports below 1024 need elevated permissions — pick a higher one.
- Permission prompts (Microphone, Accessibility, Screen Recording, Full Disk Access): grant in macOS System Settings → Privacy & Security, then retry.
- Too many tool approval cards for one agent: on that agent's Tools tab open **Tool Settings** and set **Tool Approvals** to **Never Ask**, or use **Don't ask again** → **Always Allow for *Agent*…** on a card for just that tool. Cards that keep appearing anyway are the ones that always ask: tools set to Deny under Tools & MCP → All Tools, sends and deletes, MCP tools their server marks as destructive (choose **Always Allow…** on that tool's card), configuration changes, delegation, image and video costs, Computer or Browser Use, and workflow steps (an agent's settings don't apply inside a workflow run).
- A tool ran without asking: its card says **Ran without asking**; hover it to see why (the agent's **Never Ask**, the agent's own **Auto** policy for that tool, or **Auto-Allow All Tool Calls**). The composer's **Approvals Off** chip has **Turn Back On** (**Ask for This Agent** when the global switch is the cause).
- Broken data store: Settings… (⌘,) → Privacy & Security → Data & Storage → **Stores Needing Attention** → **Retry** or **Reset…** (Reset quarantines the file, never deletes it).

## Diagnostics

- Insights (main window rail): the persisted activity log — every model request (local or cloud), web search, URL fetch, MCP call, channel delivery, inbound API request and plugin call, with Local/Cloud badges, filters, Verify and Export. Open a row's Overview tab for the plain-language summary and any error message. Retention: Privacy & Security → Activity Log.
- Memory → Diagnostics for the memory store; Developer Tools → Sandbox → Troubleshooting → Run Diagnostics for the sandbox VM.
- CLI: `orbita status` and `orbita doctor`.

## Getting help

- Ask this assistant — it can read the guide and inspect your configuration.
- Report a problem on GitHub: open an issue at https://github.com/AthinaNike/orbita/issues with the steps, what you expected and what happened. Look at what you paste first: logs and exports can contain names and paths.
