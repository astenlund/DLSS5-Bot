---
status: exploring
---

# Fail closed without supported hardware

The user directed, in Pluri-Bot on 2026-12-13, that each mission that depends on specific hardware check the machine and fail closed, and asked Pluri-Bot to send that direction here. The motive is Pluri-Bot's Exploring draft Render-Bot (`.nightshift/features/render-bot.md` in Pluri-Bot), a multi-mission package that would bundle the DLSS mission with other missions that change how a game produces a frame, and that would also run on machines without an NVIDIA GPU. Pluri-Bot recorded the same direction in its Reflex 2 mission draft.

The direction: until the DLSS mission can confirm that the GPU the game would use supports the proposed change, it leaves unchanged both the game's setup and the settings outside the game folder that the game relies on, such as a settings file in the user's profile. The one exception is its existing rules for rolling back an unfinished transaction.

Today `mission-dlss5/MISSION.md`, in its instructions about the detected hardware facts, treats the GPU name, generation, driver and VRAM as unknown when `gpu_probe_status` is not `verified`. The agent then diagnoses why `nvidia-smi` was not found or failed, and must not make recommendations that depend on the GPU, driver or VRAM. The mission also lets the agent install, repair or update a driver once the user explicitly approves it, and tells the agent to rerun the probe after a repair. Nothing stops the session from changing the game's setup on a machine with only an AMD or Intel GPU. A `verified` probe does not show support either, according to Pluri-Bot's note: the engine derives `gpu_generation` from a pattern in the GPU name, so it reports `unknown` for an RTX A6000 and `RTX 50` for both a Quadro RTX 5000 (Turing) and a GeForce RTX 5090 (Blackwell). The probe also reports at most one GPU because it reads only the first nonblank row that `nvidia-smi` returns. It can therefore omit the GPU the game uses on a machine with two NVIDIA GPUs. On a laptop, it can report the NVIDIA GPU while the game runs on the Intel GPU.

Open questions:

- What evidence would confirm which GPU the game uses? What evidence would show that this GPU supports the proposed change?
- Whether the engine's probe must supply facts it does not supply today. The probe lives in Pluri-Bot, so a need for new facts goes to Pluri-Bot as an inbox note.
- How does the session tell the user that it cannot confirm support? Can it still use read-only inspection to find out why `nvidia-smi` was missing or failed? Can it proceed with a driver repair if the user explicitly approves the repair while support is still unconfirmed?

Tracked by the inbox triage of 2026-12-20, from Pluri-Bot's note `2026-12-13-pluri-bot-hardware-check-fail-closed.md`.
