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

## Selective-include compatibility (tg-based games)

Games that pull individual modules from `core/` instead of all of `core.dme` rely on these conventions:

- Annotate every singleton accessor proc (`/proc/core_hooks()`, `/proc/discord_bridge()`, `/proc/discord_link()`,
  `/proc/discord_voice()`, `/proc/host_countdown()`, `/proc/agent_api()`, etc.) with
  `#ifdef SPACEMAN_DMM`, `set SpacemanDMM_return_type = /datum/<type>`, and `#endif` so DreamChecker
  callers stay warning-free with no compile-time cost.
- Guard optional cross-module references in standalone modules (`#ifndef CORE_AGENT_API_EXTERNAL_TOPIC`,
  `#ifdef CORE_HAS_SCHEDULER`, `#ifdef CORE_HAS_LAZY_REF`) and avoid hard `istype(..., /datum/<other_module>)`
  dependencies across unrelated modules (for example, add sensitive field names to the flat protected-var
  list in `core/modules/agent/agent_api.dm` instead of type-checking an optional module datum).
- Keep optional payload hooks game-neutral (for example, `roster_world()` returns `null` and omits `"world"`
  by default for byte-identical payloads) and preserve `swift=1` reply padding
  (`AGENT_API_SWIFT_BYTES = 4200`) in `core/modules/agent/agent_api.dm` so short replies avoid BYOND's
  <= 4096-byte ~100ms send delay.
