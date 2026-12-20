# Civ13 core - Agent guide

This repository is the Civ13 core framework: game-neutral engine systems that SS13-family games include
through `core.dme`. Read [README.md](README.md) first.

- Nothing in `core/` names a game's maps, jobs, factions, eras or content. The core asks the game through
  `/datum/core_hooks`; add a hook there instead of calling into game code.
- Civ13 core is its own framework. Borrow from tg where it helps, but never promise tg's interfaces.
- No eager global lists: make registries on first use (BYOND caps the global initialiser).
- CI stays lean, focused on compilation, like DiscordPHP's: a clean compile on Linux and Windows plus the boot
  smoke test (`tools/ci/smoke.py`). Extend the smoke test for a new system; don't add heavy regression suites.
  Game repositories test their own content.
- Before pushing: `DreamMaker -max_errors 0 core.dme` (0 errors, 0 warnings) and
  `python3 tools/ci/smoke.py --byond-bin <BYOND bin>` (PASS). List both results in the PR.
- The BYOND pin is `tools/byond/version.json`; CI downloads from the community mirror
  (byond-builds.dm-lang.org). Actions stay pinned to full commit SHAs with the version in a comment.
- Keep existing formatting, use "-" instead of em dashes, and preserve unrelated work.
