# Civ13 core

[![Core CI](https://github.com/valzargaming/civ13-core/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/valzargaming/civ13-core/actions/workflows/ci.yml)
[![BYOND build](https://github.com/valzargaming/civ13-core/raw/badges/byond-build.svg)](tools/byond/version.json)
![Platforms](https://img.shields.io/badge/platforms-Linux%20%7C%20Windows-blue)
![DM](https://img.shields.io/badge/language-DM-orange)
[![License: AGPL-3.0](https://img.shields.io/badge/license-AGPL--3.0-blue)](LICENSE)

The engine layer of [Civilization 13](https://github.com/Civ13/Civ13), packaged as a framework for any
SS13-family game on BYOND. A game includes `core.dme`, pins a core version and builds its own content on top.
Civ13 is the first game on it. Station Crew (a traditional station round) and Pocket Stronghold 13 are next.

Civ13 core is its own framework. It borrows from /tg/station where tg's approach is good, but it is not a tg
fork and it does not promise tg's interfaces. Each core system is designed for long-running, persistent,
multi-server worlds first.

## Why build on Civ13 core instead of forking /tg/station

| | Civ13 core | A /tg/station fork |
| --- | --- | --- |
| **Starting point** | A small engine layer. You add only the systems your game needs | A complete space station game. You start by deleting or working around the station, jobs, antagonists and maps you don't want |
| **Staying current** | Pin a core version, then bump it when you're ready. Your game code is yours, so there are no upstream merges | You keep merging a very active upstream into a diverging fork. Merges get harder every month, and most forks stop syncing |
| **Persistence** | Built in: lazy references survive saves and level edges, objects have persistent ids, and repositories can load what isn't in memory. A generic sparse saver writes only the cells players changed | Round-based. Every round starts from the map, so long-term persistence is a custom project |
| **Several servers, one world** | Region hosting and transfers come from Civ13's shard group: worlds that link to each other, a gateway, and characters and cargo that travel between regions through a journalled transfer agent | One server, one world. Linking servers is out of scope |
| **Multi-storey maps** | Storeys: several floors on one z-level, so every floor of a building or a multi-deck vehicle shares one level. Mappers still draw in ordinary z-levels, and an automated build step converts each map | Stacked z-levels with open-space turfs: each floor is a separate level |
| **Finding objects** | Repositories with pluggable cache backends (weak, memory with time to live, more to come) look objects up by id. No world scans | Global lists and `for (... in world)` loops, which get slower as worlds grow |
| **Game-specific rules** | Kept out of the core. The core asks the game through one hooks datum (`/datum/core_hooks`), so nothing in the core names your maps, jobs or factions | Station assumptions live in base types: access, departments, the shuttle, game modes |
| **CI** | Lean and focused on compilation, like DiscordPHP's: the core compiles cleanly on Linux and Windows (including opt-in flags), passes DreamChecker zero-diagnostics linting, boots, and runs unit tests for its companion tools. Game repositories run only their own checks | You inherit tg's full CI and its maintenance load |
| **Global initialiser size** | Registries are created on first use, so the core adds nothing to BYOND's capped global initialiser | Large eager global lists |
| **Built-in services** | Civ13's enhancements come as core modules: 2.5D free-view rendering, area-driven lazy daylight, Sparse Bubble Atlas virtualization and dormancy, environmental simulation, assembly core, two-player trade tables, chat translation and runechat, the agent and operator API, Ask for Help, Discord verification/bridge/voice/Activity web client, gameplay recording, and pop-out MFD windows | Add-ons you write or port yourself |
| **Tooling** | Built for the same ecosystem as Civ13: the BYOND server manager launcher (several games, one host), byond-devtools (map render, lint, edit, storey conversion, MCP server), and the CivilizationBot Discord bridge | tgstation-server and tg's own tools |
| **Licence** | AGPL-3.0, the same as tg, so code can move between the two | AGPL-3.0 |

### When a tg fork is still the better choice

Pick tg if you want a classic station round running this month and its content library (thousands of items,
every job, every antagonist) matters more than persistence or several linked servers. Civ13 core gives you
the foundations, and your game supplies the content.

## Storeys: several floors on one tile

BYOND allows one turf and one area per tile of a z-level. A building's upper floor, a ship's lower deck and a
cellar can't each have their own turf on the same tile. /tg/station solves this with more z-levels, one per floor.
Civ13 folds the floors onto one z-level as storeys.

### How storeys get around one turf per tile

| What a turf normally gives a floor | How a storey gets it |
| --- | --- |
| Something to stand on | The ground storey keeps the tile's turf. Every other storey's floor is an object (a floor piece) that wears the look of the turf it stands in for |
| Walls | A wall piece on that storey. Rock that nobody dug is no object at all: a rock face appears only beside a dug tile |
| Empty air | Nothing. Only floors someone built or mapped exist, so empty storeys cost no memory |
| Which floor a thing is on | A storey number on the thing (`storey_of()`); 0 is the ground and negative storeys are cellars and holds. A held thing counts as being on its holder's storey |
| Footsteps, slowdown, flooding, fire | Asked of the floor piece on the thing's storey, through the game's storey helpers, instead of the turf |
| Moving, reach, sight, blasts | Storey-aware helpers (`core/datums/places.dm`). Another floor blocks reach unless stairs or a ladder join the two, and things on other storeys are hidden from view |

Mappers never place floor pieces by hand. They draw each floor as an ordinary z-level, and the build step
(`tools/storeys/build_storeys.py` with byond-devtools, [docs/storey-maps.md](docs/storey-maps.md)) folds the levels
into storeys:

- a floor turf becomes a floor piece in its look;
- a dense turf becomes a wall piece;
- open air or undug rock becomes nothing;
- stairs become stairs between storeys;
- everything else moves onto its storey's floor.

### What the storeys of a tile share

- **The area.** One area per tile, so its storeys share it. Facts that differ by floor, such as rooms or
  temperature, live on the pieces or in the game's room records.
- **Lighting corners.** In Civ13 a lamp upstairs still casts a glow on the room below, as a sensory effect.
  Anything that needs light to work, such as reading or creatures that shun light, counts only light from its own
  storey or from storeys open to it.
- **Turf procs.** `ChangeTurf()` and a turf's `density` describe the ground storey only. Code that asks "can I walk
  here" or "is this blocked" must ask the storey helpers on a storey map, not the turf.

### How this differs from /tg/station

| | Civ13 storeys | /tg/station multi-z |
| --- | --- | --- |
| Floors on a tile | Many storeys on one z-level; upper floors are objects | One turf per z-level; each floor is its own level |
| Memory | Only built floors cost anything | Every tile of every level is a turf (255 x 255 x 5 is about 325,000 turfs) |
| Seeing other floors | Each storey is hidden or shown per viewer; turfs are never put in `vis_contents` (it costs bandwidth) | Open-space turfs show the level below through `vis_contents` and transparency planes |
| Above and below | `place_above()` and `place_below()` walk storeys inside a turf, then the next z-level | `GET_TURF_ABOVE` / `GET_TURF_BELOW` from the mapping subsystem's level links |
| Falling, gas, light | Stop at a floor piece, pass where a floor is open | Pass through open-space turfs; each level has its own atmos and lighting |
| Areas | One per tile, shared by its storeys | One per tile on each level |
| Maps | Drawn in z-levels, folded into storeys by the build step, which runs in CI and on host updates | Drawn and run as z-levels |
| Mixing both | The places helpers walk storeys, then stacked z-levels, so one game can use both | Z-levels only |

## What is in the core today

### Foundation and persistence

| System | Files | Status |
| --- | --- | --- |
| Datum lifecycle (`qdel`, `Destroy`) and weak references (see [docs/lifecycle.md](docs/lifecycle.md)) | `core/datums/datum.dm`, `core/datums/weakref.dm` | In core |
| Game hooks (world id, storeys, load state, rendering, logging) | `core/datums/hooks.dm` | In core |
| Lazy references, lazy and weak fields, lazy lists, the save guard and its raw reference report (see [docs/lazy-references.md](docs/lazy-references.md)) | `core/datums/lazy_ref.dm`, `core/datums/lazy_fields.dm` | In core |
| Repositories and cache backends (see [docs/repositories.md](docs/repositories.md)) | `core/datums/repository.dm` | In core |
| Subsystem scheduler, callbacks and timers: priority-shared tick slices, reusable scratch queues, fast initialization tick budget, demand-driven `SS_IDLE_NEXT_FIRE` / `wake()` sleeping, and binary min-heap timers (see [docs/scheduler.md](docs/scheduler.md)) | `core/controllers/scheduler.dm`, `core/controllers/subsystems/timer.dm`, `core/datums/callback.dm` | In core |
| Signals, components, traits with sources, and elements (shared behaviour datums; see [docs/components.md](docs/components.md)) | `core/datums/signals.dm`, `core/datums/components.dm`, `core/datums/traits.dm`, `core/datums/elements.dm` | In core |
| Text and safe Markdown helpers (basic Markdown to safe HTML, link allow list) | `core/datums/text.dm`, `core/datums/markdown.dm` | In core |
| Stream saves (out-of-process 64-bit): 32-bit `call_ext` / `byond:` shim, 64-bit helper process, live `.live` checkpoints, and opt-in RAM scratch (see [tools/savestream/README.md](tools/savestream/README.md)) | `core/modules/persistence/save_stream.dm`, `tools/savestream/` | In core |
| Unloaded store HTTP client and loopback SQLite WAL gateway (`127.0.0.1` only, `X-Storage-Token`, validated keys and payload cap) for unloaded persistent objects | `core/modules/persistence/unloaded_store.dm`, `tools/storage/unloaded_store_gateway.py` | In core |
| Generic sparse saver (per-level untouched-tile baselines: `uniform`, `ground`, `generated`, and `authored` shipped-map prints, opt-in `O(1)` per-chunk dirty tracking, cached turf defaults, plain-cell RLE templates, link closure, and atomic saves; see [docs/sparse-saver.md](docs/sparse-saver.md)) | `core/modules/persistence/sparse_saver.dm`, [docs/sparse-saver.md](docs/sparse-saver.md) | In core |

### World, storeys and rendering

| System | Files | Status |
| --- | --- | --- |
| Places across storeys and z-levels: storey of a thing, above and below, open floors, reach, vertical walks, what an effect touches | `core/datums/places.dm`, [docs/places.md](docs/places.md) | In core |
| Sparse Bubble Atlas: packs disconnected player clusters on huge logical maps (`19,968 x 16,128`) into compact `10 x 10` micro-slots with void gutters, `O(1)` coordinate translation, in-slot re-centering, off-screen bubble merging, multi-slot compaction, and quantized elastic `world.maxx x world.maxy` shrink (`VIRTUAL` mode), plus 1:1 active interest-bubble dormancy, ambient tick striding (`sparse_atlas_should_tick_ambient`), and coarse environmental cell culling for fixed `.dmm` persistence/continent/ocean/orbit/round worlds (`OVERLAY` mode) | `core_sparse_atlas.dme`, `core/modules/sparse_atlas/`, [docs/sparse-bubble-atlas.md](docs/sparse-bubble-atlas.md) | In core |
| Area-driven lazy daylight: shared `O(#areas)` daylight images on the lighting plane, on-demand per-turf lighting overlays for lamps, coalesced multi-corner `queue_unlight` / `flush_unlights` batching, and population-scaled overlay pooling | `core_lazy_daylight.dme`, `core/modules/lighting/lazy_daylight.dm` | In core |
| Opt-in multi-storey spatial index (`-DCORE_OPTIN_STOREY_INDEX`): per-turf `storey_pieces`, holder-chain lookups, and per-storey opacity | `core/modules/storeys/storey_index.dm` | In core |
| Storey pieces and storey gameplay (lofts, decks, rock storeys) | Each game's own types (Civ13 `code/modules/multiz`, PS13 `dwarfs/code/modules/storeys`), on the core's place helpers | Stays in games |
| 2.5D free-view renderer: arbitrary-angle map rotation (`map_turn`), per-client override images, depth ordering, tilted walls, hills, mirrors, sofas, upright text plane, and filming camera helpers | `core/modules/free_view/`, `core/icons/free_view_tiles.dmi` | In core |
| Side view (prototype, unused until a game asks for it): a cutaway picture of storeys and stacked z-levels from the side, with a movable cut, water levels and hooks for side icons | `core/modules/camera/side_view.dm`, [docs/side-view.md](docs/side-view.md) | In core |
| Moving limbs: arms, legs and head that move apart in any clothes, with poses, gaits, single movements and routines; masks and looks come from the game | `core/modules/limbs/`, [docs/limbs.md](docs/limbs.md) | In core |
| Whole-body transform motion: foot-pivot `animate()` sequences that settle back to rest without cutting movement glides | `core/modules/body_motion/body_motion.dm` | In core |
| Turning swings: a vehicle that turned on the server in one go is shown swinging round, riders, their steps and cameras with it | `core/modules/vehicles/turn_swing.dm`, `swing_helpers.dm`, [docs/turn-swings.md](docs/turn-swings.md) | In core |
| Solar, cloud, wall projection, and hill shadows | `core/modules/shadows/` (`solar.dm`, `cloud.dm`, `wall_projection.dm`, `hill_shade.dm`) | In core |
| Visibility and line of sight: exact-contact 2D SAT geometric LOS, heightfield LOS, and multi-storey invisibility-band sight helpers | `core/modules/visibility/` (`los_geometry.dm`, `los_heightfield.dm`, `storey_sight.dm`) | In core |
| Asset streaming and runtime sound cache: manifest validator, pluggable UI delivery (lazy `browse_rsc` or CDN/webroot hashed URLs), dynamic `preload_rsc` `.zip` packs, demand-driven `load_resource()` prefetching, lazy runtime sound handle caching (`core_sound_file`) to keep large `.ogg` tracks out of compiled `.rsc` bundles, deterministic pack builder, zero-dependency Cloudflare R2 publisher, and Worker CDN | `core_assets.dme`, `core/modules/assets/`, `tools/assets/build_packs.py`, `tools/assets/publish_r2.py`, `tools/cloudflare/`, [docs/asset-streaming.md](docs/asset-streaming.md) | In core |

### Simulation and gameplay systems

| System | Files | Status |
| --- | --- | --- |
| Environmental simulation: zone-graph atmospherics, airlock FSM, pipe networks, underwater hydrostatics, stateful ocean dynamics, coarse weather fields, solar wind and radiation shielding, gravity, and volumetric fog physics + client viewport renderer | `core_env_sim.dme`, `core/modules/env_sim/`, `core/icons/weather_fog.dmi`, `tools/sprites/create_weather_fog.py` | In core |
| Assembly core: typed slot hosts, internal bus graphs (`power`, `fuel`, `torque`, `fluid`, `signal`, `load`), 3D layered blueprints (`C13ASM/2`), unified runtime assemblies/bodies with MFD v2 providers, and design plans/sessions | `core_assembly.dme`, `core/modules/assembly/`, [docs/assembly-core.md](docs/assembly-core.md) | In core |
| Trade between two players: mutual offer table where offered goods stay on their owners until both agree to the exact revision shown, with in-game window hooks and Discord Activity / browser panel support | `core/modules/trade/trade_table.dm`, `tools/discord_activity/public/trade.js` | In core |
| Rulesets: how a round plays apart from the map; included rulesets, rules as traits, settings, start, end and report | `core/modules/rounds/rulesets.dm`, [docs/rounds.md](docs/rounds.md) | In core |
| Tech levels: named levels and techs per scope (world, land, faction), asked by name instead of era numbers, with save data | `core/modules/tech/tech_levels.dm`, [docs/tech-levels.md](docs/tech-levels.md) | In core |
| Chat translation: players read other players' words in their own language (server side, cached, rate limited) | `core/modules/chat/chat_translate.dm` | In core |
| Runechat: bucket-wheel floating speech caption scheduler replacing per-listener atoms and `spawn()` coroutines | `core/modules/chat/runechat.dm` | In core |
| Frequency pub-sub bus: O(tuned receivers) radio, relay, and telecom subscriber registry replacing full-mob scans | `core/modules/comms/frequency_bus.dm` | In core |
| MFD frame: pop-out display windows, timed readings, pages, paced orders; sources answer `mfd_*` procs | `core/modules/mfd/mfd.dm` | In core |
| MFD page layouts (the window's look per source kind) | Each game's own UI through `mfd_frame().page_html()` (Civ13 `code/modules/mfd/mfd_page.dm`) | Stays in games |

### Networking, Discord, agents and host

| System | Files | Status |
| --- | --- | --- |
| Region directory: group settings, peer records, doorman sleep states, polling with timeouts | `core/modules/regions/region_directory.dm` | In core |
| Transfer agent client: journalled effects, save captures, reconciliation after a load, hold | `core/modules/regions/transfer_agent.dm` | In core |
| Character travel and the gateway: escrowed departures, arrivals waiting for their player, replays, home routing | `core/modules/regions/region_travel.dm` | In core |
| Remote lookups: find and read a thing that travelled to another region, by persistent id (forward records, private Topic with the group token, allowed fields only) | `core/modules/regions/remote_lookup.dm`, [docs/remote-lookups.md](docs/remote-lookups.md) | In core |
| Agent API and jobs: authenticated `world/Topic` control for LLM players, staff tools and bots (scopes, lockout, rate limit, audit, secrets hidden by name, paged var reads, immediate or background jobs; game actions by subtype) | `core/modules/agent/agent_api.dm`, `agent_jobs.dm` | In core |
| Agent panel watch: incremental live operator map view streaming appearance and tile deltas around any target | `core/modules/agent/panel_watch.dm` | In core |
| Agent characters and admin verb calls | Each game's own bodies and staff ranks, built as `/datum/agent_action` subtypes (Civ13 `code/modules/agent_control`) | Stays in games |
| Ask for Help: questions to a helper bridge through a spool folder, hashed accounts, per-account and global limits, conversation turns, Markdown `answer_markup()` | `core/modules/help/player_help.dm` | In core |
| Ask for Help window (layout and theme) | Each game's own UI, drawn from `answer_markup()` (Civ13 `code/game/mob/player_help.dm`) | Stays in games |
| Discord account links, bridge, bans, tickets, and voice (Social SDK world side): verification codes, queued world/bot relays, local ban store and away notices, per-ticket private threads, voice roster leases and proximity volumes | `core/modules/discord/` (`discord_link.dm`, `discord_bridge.dm`, `discord_bans.dm`, `discord_tickets.dm`, `discord_voice.dm`) | In core |
| Discord Activity and web client: game-neutral proxy and WebGL 2 browser client for watching and playing saved characters (see [tools/discord_activity/README.md](tools/discord_activity/README.md)) | `core/modules/discord/discord_activity.dm`, `tools/discord_activity/` | In core |
| Gameplay recording, anti-cheat ring buffers, Overwatch deathcams, tamper-evident evidence bundles, unified GitHub/Discord ticket attachment uploader, verifier/MP4 exporter, and web replay viewer | `core/modules/recording/`, `tools/recording/`, `tools/discord_activity/public/replay.html`, [docs/recording.md](docs/recording.md) | In core |
| `world/Topic` routing and host lifecycle: launcher status and ping, region directory, agent API, flood guard, planned stop countdowns, save and stop, game handlers by subtype | `core/modules/host/world_topic.dm`, `host_lifecycle.dm`, `host_countdown.dm`, [docs/host.md](docs/host.md) | In core |
| Host I/O, HTTP, status and presence: threaded background file reads/copies/watches (`async_files.dm`), fail-closed async HTTP client and loopback `proc-http` sidecar routing (`http_client.dm`, `sidecar_http.dm`), CivilizationBot `serverdata.txt` writer (`serverdata.dm`), and privacy-preserving launcher region/map presence (`launcher_presence.dm`) | `core/modules/host/` | In core |

### Companion tools and sidecars

| System | Files | Status |
| --- | --- | --- |
| Storey lookup check and fixer: finds tile lookups that see every storey (`locate() in T`, `for (... in T)`), CI ratchet against a baseline, rewrites them with `storey_locate`/`storey_contents` | `tools/storeys/check_storey_lookups.py`, [docs/storey-lookups.md](docs/storey-lookups.md) | In core |
| Raw reference check, fixer and PR review helper: finds fields that point straight at other objects, CI ratchet against a baseline, rewrites them as lazy or weak fields, reads the save guard's report | `tools/refs/check_refs.py`, `tools/refs/ci_review.py`, [docs/raw-references.md](docs/raw-references.md) | In core |
| Z-level to storey map build step: games declare maps and profiles in `storeys.json`, one command for CI, PCs and host updates | `tools/storeys/build_storeys.py`, [docs/storey-maps.md](docs/storey-maps.md) | In core |
| ReactPHP loopback sidecars: `proc-db` (SQLite WAL gateway), `proc-http` (outbound HTTP gateway), `proc-rustg` worker, supervisor, and experimental game-server / DM VM / WorldState / NetProto stack | `tools/sidecars/reactphp/` | In core |
| DreamChecker linter: pinned `valzargaming/byond-dreamchecker` submodule enforcing zero diagnostics in CI | `tools/dreamchecker/` | In core |
| Local CI attestation and Rigmesh build sync: game-neutral `local-ci/attested` receipt signing/verification (`<!-- offline-ci-report v1 -->`) and opt-in loopback RM01 build delegation with SHA-256 artifact sync | `tools/ci/local_ci_attest.py`, `tools/build/rigmesh_build_sync.py` | In core |

## Using it

1. Add this repository to your game as a git submodule at `core/`, pinned to a commit:
   `git submodule add https://github.com/valzargaming/civ13-core core`. Clone games with
   `git clone --recurse-submodules`, and have build scripts, CI (`actions/checkout` with `submodules: recursive`)
   and host updates run `git submodule update --init --recursive`, so the core and its `tools/dreamchecker`
   submodule always match the game's pin. Moving to a newer core is an ordinary PR that bumps the submodule;
   Dependabot can open those.
2. Include `core\core.dme` before your own sources, above `// BEGIN_INCLUDE` (Dream Maker sorts that block).
   A game that adopts the core step by step can include its modular entry points instead:
   - `core\core_base.dme` - datum lifecycle, signals, callbacks, saved references, repositories, places and text (without the scheduler, timers or host modules);
   - `core\core_timers.dme` - `core_base.dme` plus the scheduler and timers;
   - `core\core_sparse_atlas.dme` - Sparse Bubble Atlas coordinate virtualization and interest-bubble dormancy (include after `core_timers.dme`);
   - `core\core_lazy_daylight.dme` - area-driven lazy daylight and population-scaled lighting overlay pooling (include after `core_base.dme` or `core_timers.dme`);
   - `core\core_env_sim.dme` - environmental simulation (include after `core_timers.dme`);
   - `core\core_assets.dme` - asset streaming (include after `core_base.dme` or `core_timers.dme`);
   - `core\core_assembly.dme` - assembly core (include after `core_base.dme`, and after `core\core\modules\mfd\mfd.dm` for MFD v2);
   - individual modules by file (for example, `core\core\modules\host\world_topic.dm`), until the game is ready for `core.dme`.
   Define `-DCORE_OPTIN_STOREY_INDEX` if you also want `core/modules/storeys/storey_index.dm` compiled in.
3. Subtype `/datum/core_hooks` for your game and set `core_hook_type` to it, so the core can ask for your
   world id, storeys, load state and logging.
4. Find objects with `repository(kind)` and `atom_repository()`, and keep long-lived links with `lazy_ref()`.
   See [docs/repositories.md](docs/repositories.md).

The BYOND version is pinned in `tools/byond/version.json`.

## Checks

```bash
DreamMaker -max_errors 0 core.dme                                # expect 0 errors, 0 warnings
DreamMaker -DCORE_OPTIN_STOREY_INDEX -max_errors 0 core.dme      # expect 0 errors, 0 warnings
python3 tools/ci/smoke.py --byond-bin <BYOND bin>                # builds and boots the core, prints PASS
python3 -B tools/dreamchecker/dreamchecker_lint.py lint --mode zero --environment core.dme --output .ci/lint
```

CI runs these on Linux and Windows for every push and pull request (using `dm.exe` and `py -3` on Windows),
along with unit tests for the companion tools: Python suites for storeys, raw references, storage, build sync,
asset packs, local-CI attestation, and the C/Python `savestream` suite; Node 22 tests for `tools/discord_activity`;
and PHPUnit for `tools/sidecars/reactphp`. On `main` it also publishes the BYOND build badge: the pinned build
CI compiled with, and whether both platforms passed.

## Licence

GNU Affero General Public License v3.0; see [LICENSE](LICENSE).
