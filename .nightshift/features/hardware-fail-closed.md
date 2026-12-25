# Fail closed without supported hardware

The user directed, in Pluri-Bot on 2026-12-13, that each mission that depends on specific hardware check the machine and fail closed, and asked Pluri-Bot to send that direction here. The motive is Pluri-Bot's Exploring draft Render-Bot (`.nightshift/features/render-bot.md` in Pluri-Bot), a multi-mission package that would bundle the DLSS mission with other missions that change how a game produces a frame, and that would also run on machines without an NVIDIA GPU. Pluri-Bot recorded the same direction in its Reflex 2 mission draft.

The direction: until the DLSS mission can confirm that the GPU the game would use supports the proposed change, it leaves unchanged both the game's setup and the settings outside the game folder that the game relies on, such as a settings file in the user's profile. The mission's existing rules for rolling back an unfinished transaction still apply. The user also agreed on 2026-12-25 to allow one more case, which is removing DLSS 5 when the user asks for it, as the section on agreed behavior describes.

Today `mission-dlss5/MISSION.md`, in its instructions about the detected hardware facts, treats the GPU name, generation, driver and VRAM as unknown when `gpu_probe_status` is not `verified`. The agent then diagnoses why `nvidia-smi` was not found or failed, and must not make recommendations that depend on the GPU, driver or VRAM. The mission also lets the agent install, repair or update a driver once the user explicitly approves it, and tells the agent to rerun the probe after a repair. Nothing stops the session from changing the game's setup on a machine with only an AMD or Intel GPU. A `verified` probe does not show support either, according to Pluri-Bot's note: the engine derives `gpu_generation` from a pattern in the GPU name, so it reports `unknown` for an RTX A6000 and `RTX 50` for both a Quadro RTX 5000 (Turing) and a GeForce RTX 5090 (Blackwell). The probe also reports at most one GPU because it reads only the first nonblank row that `nvidia-smi` returns. It can therefore omit the GPU the game uses on a machine with two NVIDIA GPUs. On a laptop, it can report the NVIDIA GPU while the game runs on the Intel GPU.

## Agreed behavior

The user agreed to these points on 2026-12-25.

- **Which GPU the game uses.** The agent lists every display adapter with read-only commands. If the machine has only one GPU, the game uses that GPU. If the machine has several, the agent needs evidence from the game itself, such as a log that names the adapter or an observation while the unmodified game runs. The GPU preference in Windows is only a hint.
- **Whether that GPU supports the change.** The agent matches the exact GPU model and driver version against current sources for the selected route. The `gpu_generation` value is not evidence of support. An RTX 20, 30 or 40 GPU counts as supported when the evidence covers the route with a patched runtime, because the mission already offers that route.
- **What may continue while support is unconfirmed.** The agent may continue read-only diagnosis and research, and it may install, repair or update a driver once the user explicitly approves it. The agent tells the user which fact is missing and what would confirm it.
- **Removal.** When the user asks the agent to remove DLSS 5 from a game, the agent may do so without confirming GPU support, because removal does not depend on the GPU. A user who replaced an NVIDIA GPU with one from another vendor can therefore still remove the setup.
- **A game that runs on the wrong GPU.** When a Windows setting would move the game to the supported GPU, the agent explains the setting and the user changes it. The agent then checks again which GPU the game uses.
- **Where the rule lives.** This is a mission change. It needs no new facts from the engine's probe, because the agent can list the adapters and query every row of `nvidia-smi` itself. The agent follows the rule as an instruction, and the engine does not enforce it. The rule belongs in `mission-dlss5/MISSION.md`, which every session reads, and not in a situational instruction file that a session may not read.

## To check before the mission text is written

Nobody has checked which logs or tools reliably show the GPU that a game uses on a machine with several GPUs. The mission text should name only evidence that this check supports.

Tracked by the inbox triage of 2026-12-20, from Pluri-Bot's note `2026-12-13-pluri-bot-hardware-check-fail-closed.md`.
