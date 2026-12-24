---
title: The Orchestrator
summary: The built-in agent you talk to. It answers what needs no tools and routes everything else — ORBITA questions and changes to the Configurator, installed workflows, your agents, and the built-in helpers to run_workflow, and new multi-step work to a small workflow it builds and runs.
order: 45
---

# The Orchestrator

The built-in ORBITA agent is the default Orchestrator. New chat windows (⌘N, Siri / Shortcuts "Ask ORBITA") open on it unless you set another agent as the **new-chat agent** (`new_chat_agent` in the declarative document, or "make X my default agent"). Switching the agent inside a chat, or opening a chat from an agent's page, never changes that default — it only changes that conversation.

It is the one assistant you talk to. When a request needs no tool, it answers itself. When a request needs any tool, it routes it and presents what comes back — never both in one turn:

- **Anything about ORBITA itself** — how a feature works, where a setting is, what is configured, or a change to models, agents, providers, tools, automations, or settings — goes to the **Configurator** (`configurator_handoff`). The Configurator runs behind the chat in the same turn with your exact words; it answers, or it makes the change through the declarative `osaurus_config` tool (see the Declarative Configuration topic), which shows an approval card with the exact plan and applies only after you confirm. The Orchestrator never changes a setting itself.
- **A task an installed workflow does** goes to `run_workflow` with the workflow's name and input. Only workflows marked **ORBITA can run this for you** (Main window → Workflows → the workflow → **Who Can Start It**) are offered.
- **Other tool work** (web research, files, a website, code, or a task for one of your agents) goes to `run_workflow` with that agent's or built-in helper's name and your message as the task (see Delegating below).
- **A request that needs several steps or tools together**, with no workflow for it (fetch, then summarize, then email; an intake; a recurring report), goes to `architect_handoff`, which builds a small workflow and runs it in the chat right away. After a successful run it offers to keep it. See the How ORBITA Helps topic.
- **What is running, waiting, or loaded right now** comes from `status` (loaded model, workflow runs running or waiting on you, pending approvals, and the workflows `run_workflow` can run).

At most once per turn it asks one clarifying question (`clarify`), and only when the route is unclear.

It does no hands-on work itself: no web search, no shell, no sandbox, no file reading or writing, no browser or computer use, no media tools, and no Apple app tools. That work goes to your agents and the built-in helpers. Its instructions name only the tools it has in the current chat; with no working folder it tells you to pick one with the Folder chip before any file task.

## Keeping track

The Orchestrator works from a bounded context: its instructions, the chat's **session state**, the last three exchanges, and the current one — at most 8,000 tokens or a quarter of the model's context window, whichever is smaller. Older exchanges drop out rather than being summarized, so long chats stay fast and the Orchestrator chat does not auto-compact.

What must survive lives in the session state: the goal, decisions, facts, open items, and the workflow runs in flight. ORBITA keeps it, not the Orchestrator: after each turn that ends with an answer, ORBITA asks the same model once more, without tools, to write the state from the previous one and the turn, and running workflows are tracked for it. If that fails, or you stopped the turn, the previous state is kept and marked as possibly out of date. A turn that ends on a question to you records nothing yet. The state rides with the latest message, is saved with the chat, and survives a relaunch and Sync to your other devices.

## After setup

On a fresh install, ORBITA opens on Home after the welcome window, where **Start here** and the **Lessons** card offer the first steps (see the Getting Started topic); the **Start a Chat** lesson opens a new Orchestrator chat. Each teammate reads in the Orchestrator's roster as its domain and what it is for, so a request about your day, mail, files, notes, or code goes to the right one; Keeper reads Downloads and Notes, and a worker with the working folder writes files.

## Working folder

Pick a folder with the Folder chip on an Orchestrator chat, or in Settings → Agents → Orchestrator → **Working Folder**. The Orchestrator itself never reads or writes it, and it does not have the `prompt_working_folder` picker tool that custom agents have.

The folder is what delegated agents inherit: an agent with no working folder of its own works inside the active Orchestrator chat's folder (read and write), falling back to the Orchestrator's saved working folder when the chat has none, so "write the report into the folder" works out of the box and the worker's result names the files it wrote. Agents that have their own folder keep it.

## Delegating

The Orchestrator hands tool work to your agents and the built-in helpers (Research, Files, Browser, Code, and Computer when you turn it on) through `run_workflow`: each agent on **Allowed subagents**, and each helper that is on, runs as a one-step workflow that takes your message as its task. Agents and helpers are one list in its instructions and all take the same input, `{"task": "..."}`. Whether a worker starts on the lean coding setup is the agent's own **Code Mode** (Agents → Abilities), not something the Orchestrator passes; the older `mode` input was removed and is ignored if a model still sends it. Its card shows in the chat and its answer comes back into the conversation. See the How ORBITA Helps topic.

With **Confirm Before Delegating** on (Settings → Agents → Orchestrator → **Review**), each `run_workflow` hand-off from a chat open on this Mac first shows a **Confirm** card: **Run** it as proposed, pick another agent or helper or change the task and then run it, or **Don't Run**. Nothing runs until you choose. An edit runs what you chose and tells the Orchestrator what you changed; **Don't Run** ends the turn so your next message says what you want instead. Background tasks, automations, channels, and the API are never held for the card. With **Save My Decisions** on, each answer is kept on this Mac for training a model later (see Settings below).

Custom agents with delegation turned on hand work to the agents on their own **Subagents** list (Agents → *the agent* → **Subagents**) with the same `run_workflow` tool, naming the agent. They don't get the built-in helpers, and **Confirm Before Delegating** applies only to the Orchestrator.

- Several `run_workflow` calls in one message run in parallel. Each hand-off asks on its own permission card when its permission is Ask. Up to **Max subagents at once** run together, and agents on different models of this Mac take turns so they don't compete for memory. A hand-off that has to wait waits for a slot instead of being refused, so two hand-offs with a limit of 1 still both complete, one after the other.
- Each delegation is a separate chat session with the target agent's own prompt, model, tools, and folder; the launching agent gets back the agent's answer and presents it. Workers write deliverables into the (inherited) folder; the answer names the files they wrote.
- A worker that needs a decision ends with `NEEDS INPUT: …`. That is a question for the launching agent: it calls `run_workflow` for the same agent with `continue` set to the `session_id` from the result, which reattaches to the same worker session (history intact) instead of starting over, and asks you only when it genuinely cannot answer itself. `continue` also works for any follow-up ("now also add tests").

### Creating agents and delegating in one turn

"Create a research agent and have it summarize X" works with an empty **Allowed subagents** list: the Configurator applies the `agents:` entry (approval card), the new agent joins the list, and the Orchestrator can hand it the task by name with `run_workflow`. A `delegation.spawnable_agents` list in a document **replaces** the whole list; an apply that would leave it empty while agents exist is flagged as high risk on the approval card.

## Workflows and automations

Anything that should run on its own (a time, a changed folder, a webhook call, a feed item, an event stream, a failed run, app launch) is an **automation** (see the Automations topic). Ask for one and what it runs is picked in this order, never creating an agent just to have one:

1. **An installed workflow that fits.** The Configurator creates the automation and binds each required input to a trigger value (`{{schedule.scheduled_for}}`, `{{webhook.body.title}}`) or fixed text.
2. **A new workflow.** The Configurator never designs one. For a new repeatable multi-step process the Orchestrator builds a small workflow with `architect_handoff`, runs it, and offers to keep it; once kept, an automation can run it. For a bigger design, open **Workflows** and start one with the Architect, whose save card offers **Then run it** with a trigger: one tap saves the workflow and creates the automation.
3. **An agent** (Configurator), only for open-ended tool work (web, files, apps): one that exists, or a new one when none fits.
4. **Instructions alone**, for a simple text task (a daily quote, a reminder, a digest of what a webhook sent): no agent, one tool-less model answer per run (**Ask a Model** in the editor).

Automations never run the Orchestrator itself: a webhook or feed must never be able to change your configuration.

## Settings

Settings… (⌘,) → Agents pins **Orchestrator**, **Architect**, and **Configurator** under **Built-in**, and **Delegation** under **Working Together**.

**Settings → Agents → Orchestrator:**

- **Identity** — **Orchestrator Name** (defaults to "ORBITA"), **Orchestrator Avatar** (upload your own image or pick an icon), and **System Prompt** (persona).
- **Model & Generation** — the **Model Readiness** row shows the current chat model, its context window and whether tools are OK or limited, with a recommended-model hint when the window is small; then **Temperature** and **Max Output Tokens**. The model itself is picked from the chat model selector.
- **Working Folder** — the folder described above.
- **Built-in Helpers** — one switch per helper (**Research**, **Files**, **Browser**, **Code**, **Computer**), with its status: **On**, **Off**, **Covered by** an agent of yours that does the same job (the agent is offered instead), **Hidden by agent** when one of your agents has the helper's name, or **Needs setup** for Computer without Accessibility or a Computer Use model. Computer is off by default. Declarative: `delegation.helpers`.
- **Review** — **Confirm Before Delegating** (off by default; `delegation.confirm_before_delegating`) and, while it is on, **Save My Decisions** (on by default; `delegation.save_decisions`). **Saved Decisions** shows how many answers are kept, **Show in Finder**, and **Delete All**.
- **Subagents** — one row, **Allowed Subagents and Limits**, which opens Agents → **Delegation**.
- **Delegations** — every delegated run with its status, duration, tokens, tok/s, artifacts and an **Open Chat** button. 
- **Danger Zone** → **Restore Defaults** puts back the identity settings (and the green dino).

**Settings → Agents → Delegation:**

- **Subagents**
  - **Allowed subagents** — the agents the Orchestrator may delegate to. Every custom agent joins on creation (unless the bundle or config entry that created it set `orchestrator_spawnable: false`); remove one and it stays out until you add it back (or it is listed in a `delegation.spawnable_agents` apply). Deleted agents disappear from the list immediately. With no agents yet, **Create starter agents** makes the team (Planner, Courier, Keeper, and Scout, plus Builder on a developer Mac) on your current model and adds them. If agents exist but none is allowed, a notice says so, with an **Add all agents** button.
  - **Permission** — whether to ask before local agents run. **Always Allow** is the default; each agent still shows its own permission cards for anything sensitive.
  - **Limits** — per worker: **Max output tokens per subagent** (default 8192; the most a worker writes in one step, also applied to built-in helpers such as the Configurator and the Architect), **Max turns per subagent** (24 tool-call rounds), **Time limit per subagent** (900 s), plus **Max subagents at once** (3). Agents on different models of this Mac still take turns. Turns and time bound a worker; there is no separate tool-call cap.
  - **Advanced** — **Agent-target model override** runs every delegated agent on one model instead of its own. Leave it on "Use each agent's model" unless you need that.

**Settings → Agents → Configurator** customizes the helper behind `configurator_handoff`: **Extra Instructions**, **Configurator Model** (unset uses the Orchestrator's model), and **Temperature**. See the Settings topic.

All of these are searchable from the Settings sidebar.

## Renaming the Orchestrator

Set **Orchestrator Name** in Settings → Agents → Orchestrator → Identity, or declaratively:

```yaml
default_agent:
  name: Jarvis
```

`name: null` restores "ORBITA". The name is cosmetic — the agent's identity, tools, and behavior are unchanged.

## Typical asks

- "What's configured?" / "Change a setting" — the Configurator inspects live state and applies the change after your approval.
- "Create a research agent with web search." — new agents default to the Orchestrator's current model; `template: researcher` fills the prompt and description; a custom `description` is optional and is generated from the system prompt when omitted.
- "Have Coder add tests to this project and tell me what changed." — delegated into the working folder; the summary names the files.
- "Make Coder my default agent." — sets `new_chat_agent`; "back to ORBITA" restores the Orchestrator.
- "Export my setup as a template."
- "Run Daily Digest every weekday at 8." — an `automations:` entry that runs the installed workflow on a schedule.
- "Build me a workflow that triages new GitHub issues when the webhook fires." — hands off to the Architect; the save card offers the webhook automation.
- "Every morning, send me a motivational quote." — an automation with instructions only, no agent.
- "Run Meeting Recap on these notes." — `run_workflow`, for a workflow marked **ORBITA can run this for you**.
- "What's running right now?" — `status`.

## Where its settings are stored

Identity and the working folder persist to `~/.orbita/config/default-agent.json`; delegation settings (allowed subagents, permissions, limits) to `~/.orbita/config/agent-delegation.json`; the Configurator's to `~/.orbita/config/configurator.json`. Built-in Helpers and Review are saved with the delegation settings. Saved decisions are one JSON line each in `~/.orbita/training/delegation-decisions.jsonl`, readable only by you and never uploaded: the request, up to six earlier messages as text, the agents, helpers, and workflows offered, the proposed call, your answer, and what ran. The new-chat agent is stored separately from the agent currently shown in the foreground window. The declarative document covers identity (`default_agent`), delegation (`delegation`), and the Configurator (`configurator`); the working folder is set from the chat Folder chip or Settings → Agents → Orchestrator → Working Folder.
