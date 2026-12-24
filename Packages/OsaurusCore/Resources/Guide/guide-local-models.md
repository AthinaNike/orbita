---
title: Local Models
summary: Run models on this Mac through Ollama or LM Studio; Apple Foundation Models on macOS 26+.
order: 20
---

# Local Models

ORBITA does not run or download models itself. Local models live in **Ollama** (the usual choice) or **LM Studio**, and ORBITA talks to them on this Mac. Nothing you type leaves your Mac, and no internet is needed once a model is downloaded.

## Connecting Ollama or LM Studio

- Settings… (⌘,) → Models → **Providers** → **Add Provider** → **Use an API Key** → **Ollama** (`localhost:11434`, base path `/v1`, No Auth) or a custom endpoint for LM Studio (`localhost:1234`, base path `/v1`; turn its server on first).
- Any OpenAI-compatible server on localhost works the same way.
- ORBITA checks the connection and lists the models it finds. They appear in the chat model picker under the provider's name.

## Adding, updating and removing models

- Do it in Ollama (`ollama pull qwen3:8b`, `ollama rm …`) or in LM Studio. ORBITA has no model catalog, download page or models folder.
- If a new model doesn't show up, use **Reconnect** in the provider's ⋯ menu under Providers.
- Models downloaded by earlier versions into `~/MLXModels` are not used any more and are not deleted: remove the folder in Finder if you no longer want them.

## Choosing a model

- Bigger models are smarter but slower and need more RAM. On a Mac with 16 GB, a model of about 8–12 billion parameters at 4 bits leaves room for the app and the system.
- Agents need a model that calls tools. If one answers instead of using tools, try another model.
- Temperature, top-k and the other sampling values come from the backend (for Ollama, the model's Modelfile) unless you set them on an agent (Advanced → Generation Overrides) or in the chat's model controls.
- **Context Window Cap** (Server → Server Settings → Context Window) limits how much of a conversation is sent to any model.

## Memory

Loading, unloading and memory use are managed by Ollama or LM Studio. In Ollama, `OLLAMA_KEEP_ALIVE` decides how long a model stays loaded, and `ollama ps` shows what is loaded. While a chat is answering with a model on this Mac, ORBITA holds back background work (memory, scheduled agents) that would need a different local model, so two large models don't compete for memory.

## Apple Foundation Models

On macOS 26+ with Apple Intelligence, the on-device Apple Foundation model is available as `foundation` — used out of the box as the "core model" for background jobs like memory distillation and chat titles (configurable in Settings → Models → Model Defaults → Core Model). It requires Apple Intelligence to be enabled in System Settings → Apple Intelligence & Siri. When it is turned off, the model is still downloading, or a request stalls, background jobs automatically run on your active chat model instead; the Core Model picker and Memory diagnostics show the reason.

## Speech models

The on-device speech-to-text models are the only ones ORBITA downloads: Settings → Models → Model Defaults → **Speech**, one row per model with **Download**.

- With a model running in Ollama on this Mac, `file_read` returns long files in parts sized for the chat's context window. The agent notes the key points of each part before reading the next; when space runs out older parts leave the conversation and the notes stay. After nine parts the agent answers and says it read only part of the file.
