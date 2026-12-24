---
title: Cloud Providers
summary: Connect OpenAI, Anthropic, Gemini, xAI, OpenRouter, Ollama, and more.
order: 30
---

# Cloud Providers

ORBITA gets its models from the providers you add: Ollama or LM Studio on this Mac, or a cloud account you connect yourself. Memory and agents stay on your Mac regardless of which provider serves the model; the messages of a chat go to the provider that answers it.

## Adding a provider

- Settings… (⌘,) → Providers → **Add Provider** (or a row under **Add More**) → pick a sign-in (OpenAI, xAI, OpenRouter) or **Use an API Key** (presets, Ollama, or a custom endpoint). A sign-in opens your browser; the provider is added once you finish there.
- Presets: Anthropic, Azure OpenAI Foundry, AtlasCloud, OpenAI, Google (Gemini), xAI, DeepSeek, Fireworks AI, Mistral, MiniMax, OpenRouter, and Ollama. Custom works with any OpenAI-, Anthropic-, or Open Responses-format API.
- Or ask the default ORBITA assistant in chat to add a provider — API keys are entered through a secure native sheet that stores them straight to the macOS Keychain (never through chat text).

## Provider settings

- Name, Host, Protocol, Port, Base Path, Auth Type (**No Auth** / **API Key**), Enabled, Timeout, and custom headers (secret headers go to Keychain). Providers added in the sheet connect automatically; there is no Auto-connect control.
- **Your Providers** shows each provider as a card with its status (**Connected**, **Connecting…**, **Needs Attention**, **Not Connected**, **Off**) and how it signs in (subscription, API key, running on this Mac). A connected card also shows when it connected, how many models are ready, how many can look at images or think step by step, and roughly how many pages the longest-reading model takes in at once, followed by its models by name (**Show All** for long lists; hover a model for its id and what it can do). Click the header (or ⋯ → **Edit…**) to change it; the switch turns it off without deleting it; ⋯ also has **Reconnect** and **Delete…**. A provider that needs attention says why in plain words with **Fix…** or **Try Again**.
- With Developer Tools on, the page adds **Connection Diagnostics** (status, issue filters, **Reconnect All**, **Copy Report**), each row's diagnostic checks, and ⋯ → **Copy Diagnostics**. Non-secret config is stored in `~/.orbita/providers/remote.json`.

## Using remote models

- The chat model picker groups each provider's discovered models under the provider name.
- Anthropic models list the thinking efforts, context window, and lifecycle that Anthropic's Models API reports for each model. Deprecated models are labelled "Deprecated". When thinking is available, ORBITA requests summarized thinking, so the reasoning panel shows a summary. Picking an effort sends that level; picking Off turns thinking off on models that allow it. Whether a model offers Off comes from what Anthropic's Models API reports for it, so a model that can't turn thinking off has no Off option.
- OpenAI reasoning models (API key and ChatGPT sign-in) always request reasoning summaries, so the reasoning panel fills even at the model's default effort.
- Local apps pointed at ORBITA's API (`http://127.0.0.1:1338/v1/chat/completions`) can use remote models through the same endpoint — ORBITA routes by model id (e.g. `anthropic/claude-...`).

## Local servers as providers

- Ollama: pick the **Ollama** preset (`localhost:11434`, base path `/v1`, No Auth).
- LM Studio: `localhost:1234`, base path `/v1` (enable its server first).
