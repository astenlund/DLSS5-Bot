# DLSS5-ADDER (legacy folder)

This folder held DLSS5-ADDER's runtime state until this machine's switchover to the new line, which moved that state into `%LOCALAPPDATA%\Pluri-Bot`, whose `AGENTS.md` describes it. The source, release suite, backlog and publication procedure live in two Git repositories: the engine in [Pluri-Bot](https://github.com/astenlund/Pluri-Bot) (clone `C:/Git/Pluri-Bot`) and the DLSS mission in [DLSS5-Bot](https://github.com/astenlund/DLSS5-Bot) (clone `C:/Git/DLSS5-Bot`). Develop, test, track and release there, never here: this folder is not a clone.

- `development\` is the frozen archive of the legacy line and is read-only.
- `legacy-trust\` holds the legacy trust records the switchover set aside, and `legacy-stage\` any legacy update stage it found. `switchover.json` records the switchover's release and what it moved.
- `DLSS5-ADDER.cmd` is a copy of a new-line release that keeps legacy copies from running. Never move or rename it, whatever a legacy copy's recovery message says, never launch a legacy package of any mission against this machine's store, and decline any legacy trust prompt.
