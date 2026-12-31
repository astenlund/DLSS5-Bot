# DLSS5-Bot

DLSS5-Bot adds and maintains NVIDIA DLSS 5 in PC games. It is one self-contained Windows `.cmd` file: placed in a game folder and launched, it starts Claude Code or Codex CLI with a prompt for safe, verified game-session work, and keeps notes per game and per machine. It is the DLSS 5 mission for the [Pluri-Bot](https://github.com/astenlund/Pluri-Bot) engine and began as DLSS5-ADDER, published from a gist.

Up to legacy v67 the package was `DLSS5-ADDER.cmd`, published from its gist. From v1-1 it is `DLSS5-Bot.cmd`, released here on GitHub Releases, and copies update from this repository's latest release. A copy looks for a new release when you choose Execute and it prepares an agent session. It installs the release at a later launch. Opening the menu alone does not look for one.

From v1-1 a package is numbered as the pair `v<engine>-<mission>`: the version of the Pluri-Bot engine it runs and the version of the DLSS mission it carries, such as `v1-1`. A prime on the mission half marks a copy whose mission was edited (`v1-1'`), and a prime on the engine half marks an engine that is not a release's, such as an approved local engine change (`v1'-1`). A `?` in place of the mission version marks a mission that declares none, such as one absorbed from a `PROJECT.json` without a `mission_version`. The menu header and the what's-changed box show the pair, and each release's tag is its pair.

This repository is never renamed, transferred or deleted: from v1-1 every copy reads its releases and refuses redirects.

See `AGENTS.md` for the layout and the working rules.
