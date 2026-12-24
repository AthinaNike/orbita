---
title: Image Generation
summary: Generate and edit images with a connected provider; agents get one `image` tool.
order: 58
---

# Image Generation

ORBITA creates and edits images and videos through the providers you connect (for example Google Gemini or Venice). It has no image model of its own: the prompt, and any source image, go to that provider, which may charge for the job.

## Setup

- Settings… (⌘,) → Models → **Providers**: connect a provider that offers image or video models.
- Settings… (⌘,) → Models → Model Defaults → **Images & Video**: the default generation model, the default edit model, and the text-to-video and image-to-video models.
- Settings… (⌘,) → Images & Video: the permission for image jobs and video jobs, and recent video jobs.

## Using it in chat

- Just ask: "generate an image of …". Agents with image generation enabled call the single `image` tool.
- The same tool edits images: when the agent passes source image paths (from attachments or a prior result), the job runs in edit mode. Edit mode is only offered when a connected model can edit.
- Which options apply (size, aspect ratio, resolution, number of images, negative prompt) depends on the selected model. Results render inline in the chat.
- Every image job asks for your approval first; choosing **Deny** in the permissions blocks them.
- A live progress card shows the job; you can stop it mid-run.

## API

The server exposes an OpenAI-compatible endpoint at `POST /v1/images/generations` when it is running, using the same connected providers.

## Notes

- Per-agent: enable **Image** under a custom agent's Subagents section (pick the gen/edit models and permission there). The built-in Orchestrator has no image tool of its own — add an image-enabled agent to Settings → Agents → Delegation → Allowed subagents and the Orchestrator delegates "generate an image of …" to it.
- If no connected provider offers an image model, the tool is not offered.
- Every image or video job is recorded in Main window → Insights (**Audio & Media** scope tab, **Media** rows) with the prompt, size and provider.
