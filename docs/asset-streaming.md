# Asset streaming

Game-neutral asset streaming for SS13-family games on BYOND 516 (`core_assets.dme`,
`core/modules/assets/`, and `tools/assets/build_packs.py`).

## What it solves (and BYOND 516 limits)

BYOND games often ship hundreds of megabytes of icons, audio, and UI assets. Without streaming:
- `client.preload_rsc` defaults to `1`, blocking first-time joins on a full `.rsc` transfer from DreamDaemon.
- Legacy UI asset caches push files eagerly through DreamDaemon's `browse_rsc()` queue with blocking
  `sleep(1)` / `Topic()` verification loops.

This subsystem splits delivery cleanly across two channels:

1. **UI and browser assets (`asset_ui.dm`):**
   - `webroot` mode serves content-hashed URLs directly from an HTTP(S) CDN or static webroot (`0`
     `browse_rsc()` calls on DreamDaemon).
   - `browse_rsc` fallback sends files lazily per client under content-versioned names, deduplicated
     per client, with no blocking `sleep(1)` `Topic()` verify loop.
2. **World icons and sounds (`asset_stream.dm`):**
   - Sets `client.preload_rsc` to a small content-hashed starter `.zip` pack URL on join, then switches
     dynamically to region, ruleset, zone, or tech-level `.zip` pack URLs as client context changes
     (with oscillation guards, since Dream Seeker permanently caches downloaded `.zip` packs by URL).
   - Queues deduplicated, priority-ordered, throttled `client << load_resource(file, keep_time)`
     warm-ups for compiled resource literals, upgrading `keep_time` when stronger residency is requested
     and allowing re-warm after finite windows expire.

### Important BYOND 516 constraint

Asset streaming reduces **client join latency**, **DreamDaemon egress bandwidth**, and **client
RAM/VRAM residency** - it does **not** reduce 32-bit DreamDaemon server heap for `.dmi` files. Keep
`.dmi` and sound files compiled as `'...'` literals. Never replace compiled literals with runtime
`fcopy_rsc()` or `icon(file(...))` (that increases server heap).

## Modules and selective include

Games that include `core.dme` get asset streaming automatically. Games pulling individual modules
can include `core_assets.dme` after `core_base.dme` or `core_timers.dme`:

- `core/__defines/assets.dm` - defines `CORE_HAS_ASSETS 1`, mode/policy constants, and queue caps.
- `core/modules/assets/asset_manifest.dm` - `/proc/asset_manifest()` lazy manifest parser/validator,
  URL/path sanitizers, and selector matcher.
- `core/modules/assets/asset_ui.dm` - `/proc/asset_ui()` and `/datum/asset_ui_group` for pluggable
  UI delivery (`webroot` or lazy `browse_rsc`).
- `core/modules/assets/asset_stream.dm` - `/proc/asset_streamer()` for `preload_rsc` switching,
  throttled `load_resource()` prefetching, and `#ifdef CORE_HAS_SCHEDULER` background pump
  (`/datum/subsystem/asset_prefetch`, `SS_BACKGROUND`, O(0) CPU when idle).

## `/datum/core_hooks` integration

Override only the hooks your game needs (all default to safe no-ops / BYOND default `preload_rsc = 1`):

| Hook | Purpose |
| --- | --- |
| `asset_cdn_base_url()` | Return an `http(s)://` base URL to override `manifest.json`, `""` to force local delivery, or `null` to use `manifest.json`'s `base_url` |
| `asset_preload_policy()` | Fallback numeric `client.preload_rsc` (`0`, `1`, or `2`) when no CDN pack applies |
| `asset_manifest_path()` | Path to `manifest.json` on disk (loaded lazily on first access) |
| `asset_ui_mode(C, group_id)` | Optional per-client/group override: `"webroot"`, `"browse_rsc"`, or `null` (auto) |
| `asset_client_context(C)` | Optional assoc list of client context (e.g. `list("region" = ..., "ruleset" = ..., "zone" = ..., "tech_level" = ...)`) |
| `asset_pack_ids_for_context(C, context)` | Optional custom ordered list of pack ids; return `null` to use manifest selector matching |
| `asset_files_for_pack(pack_id)` | Compiled `'icons/...'` / `'sound/...'` resource literals to prefetch via `load_resource()` for `pack_id` |

### Typical game lifecycle calls

```dm
// On client connect (early in client/New()):
asset_streamer().sync_client(src)

// On context changes (region travel, round start, zone entry, tech advancement):
asset_streamer().on_region_change(client, region_id)
asset_streamer().on_ruleset_change(client, ruleset_id)
asset_streamer().on_zone_change(client, zone_id)
asset_streamer().on_tech_level_change(client, tech_level_id)

// Broadcast a shared change (for example round ruleset start):
asset_streamer().broadcast_context_change(clients, ASSET_CTX_RULESET, ruleset_id)

// Before opening a UI window:
asset_ui().ensure_group(client, "tgui")
var/js_url = asset_ui().url_for(client, "tgui", "civ13-tgui.js")

// On client disconnect (client/Del()):
asset_streamer().clear_client(src)
```

Games without the core scheduler (`core_base.dme` + `core_assets.dme`) call
`asset_streamer().process_queue()` from their own tick/timer loop.

## Building versioned packs (`tools/assets/build_packs.py`)

When `civ13-core` is vendored as a submodule at `core/`, run:

```bash
# Build deterministic <pack>_<sha8>.zip files, hashed UI files, and manifest.json
python3 core/tools/assets/build_packs.py \
  --config assets.json \
  --root . \
  --out-dir dist/assets \
  --clean

# Verify outputs and manifest match sources in CI (writes nothing)
python3 core/tools/assets/build_packs.py \
  --config assets.json \
  --root . \
  --out-dir dist/assets \
  --check
```

Example `assets.json`:

```json
{
  "schema": 1,
  "base_url": "https://cdn.example.invalid/game",
  "starter_pack": "base",
  "pack_subdir": "packs",
  "ui_subdir": "ui",
  "max_pack_bytes": 52428800,
  "packs": {
    "base": {
      "include": ["icons/ui/**/*.dmi", "sound/ui/*.ogg"],
      "priority": 100,
      "keep_time": -1
    },
    "region_north": {
      "include": ["icons/turf/snow.dmi", "sound/ambience/*.ogg"],
      "priority": 60,
      "keep_time": 600,
      "selectors": {
        "regions": ["north"],
        "rulesets": ["survival"],
        "zones": ["tundra"],
        "tech_levels": ["iron"]
      }
    }
  },
  "ui_groups": {
    "tgui": {
      "files": {
        "app.js": "UI/tgui/app.js",
        "app.css": "UI/tgui/app.css"
      }
    }
  }
}
```

### CDN caching and pack naming

- Every `.zip` pack filename includes its deterministic 8-hex SHA-256 (`<pack>_<sha8>.zip`) and every
  UI file includes its 12-hex SHA-256 (`<stem>.<sha12><ext>`). Serve them with immutable cache headers
  (`Cache-Control: public, max-age=31536000, immutable`).
- Because Dream Seeker caches downloaded `preload_rsc` `.zip` packs permanently by URL/filename, changing
  any packed file automatically rotates `<sha8>` and busts the client cache cleanly without touching
  unchanged packs.
- Already-compressed formats (`.dmi`, `.ogg`, `.png`, `.mp3`, `.woff2`, etc.) default to `ZIP_STORED`
  for fast client extraction; compressible assets (`.wav`, `.css`, `.js`, `.json`, `.svg`, etc.) use
  deterministic `ZIP_DEFLATED`.

## Free Cloudflare R2 + Worker CDN and unattended publishing

`civ13-core` ships a complete zero-dependency edge CDN and S3/R2 publisher so multi-game hosts can
serve asset packs, hashed UI files, and public server status at $0/month inside Cloudflare's free
tier (10 GB R2 storage, zero egress fees, `caches.default` edge caching):

- `tools/cloudflare/asset-edge-worker/` - Cloudflare Worker (`worker.mjs`, `wrangler.toml.example`,
  `README.md`) serving one R2 bucket namespaced by game slug (`/<game>/packs/<pack>_<sha8>.zip`,
  `/<game>/ui/<rel_path>`, `/<game>/manifest.json`, plus edge-cached `/status.json` and
  `/<game>/status.json` updated via `X-Status-Token`).
- `tools/assets/publish_r2.py` - Pure Python 3 stdlib AWS SigV4 publisher and free-tier budget guard.
- `tools/cloudflare/tunnel/` - `cloudflared` loopback ingress template for `tools/discord_activity/`
  and headless operator APIs.

### Atomic unattended update workflow

During an unattended host update, build packs with `--base-url` pointing at the game's Worker route,
publish to R2 **before** restarting or handing over the world, and sync `manifest.json` into the
live server tree:

```bash
# 1. Build deterministic packs and UI assets for this game
python3 core/tools/assets/build_packs.py \
  --config config/assets.json \
  --root . \
  --out-dir dist/assets \
  --base-url https://assets.example.com/my-game \
  --clean

# 2. Atomically publish to Cloudflare R2 (manifest.json uploaded LAST)
python3 core/tools/assets/publish_r2.py \
  --dist-dir dist/assets \
  --game my-game \
  --credentials-file /etc/byond-host/r2-credentials.json \
  --expect-base-url https://assets.example.com/my-game \
  --keep-generations 3 \
  --max-bucket-gib 8.5

# 3. Verify remote R2 state or plan a dry run without writing
python3 core/tools/assets/publish_r2.py \
  --dist-dir dist/assets \
  --game my-game \
  --credentials-file /etc/byond-host/r2-credentials.json \
  --check \
  --json
```

How `publish_r2.py` prevents 404s and stays inside the 10 GB R2 free tier:

1. **Skips unchanged hashes**: Lists the shared bucket once and skips `packs/*` and `ui/*` objects
   whose key, byte size, and MD5 ETag already match, minimizing R2 Class A writes.
2. **Enforces an 8.5 GiB shared bucket cap**: Aborts before writing if projected multi-game bucket
   usage would exceed `--max-bucket-gib` (default `8.5` GiB, configurable up to `9.9` GiB).
3. **Uploads `manifest.json` last**: Uploads all new `packs/*` and `ui/*` objects with
   `Cache-Control: public, max-age=31536000, immutable`, verifies every file in `manifest.json` via
   `HEAD` on R2 (`200 OK` and exact `Content-Length`), and only then uploads `<game>/manifest.json`
   (`Cache-Control: no-cache, must-revalidate`). If compilation or R2 upload fails, the live world
   and live `manifest.json` stay untouched.
4. **Retains recent generations**: Preserves the latest `--keep-generations` (default `3`) manifest
   file sets in `<game>/_history/generations.json` while pruning older unreferenced hashes, so
   in-flight region handovers and connecting players never lose their active pack.

### BYOND 516 TLS 1.2 / HTTP `/packs/` compatibility

BYOND 516 Dream Seeker downloads `client.preload_rsc` `.zip` URLs through its native HTTP/WinINet
client rather than WebView2/CEF:

- On Cloudflare Free zones, keep **Universal SSL** enabled and set **Minimum TLS Version** to
  **TLS 1.2** (never TLS 1.3-only) so Windows and Linux/Wine Dream Seeker clients can negotiate
  TLS 1.2 cipher suites.
- If legacy Wine/Windows clients require plain HTTP for `preload_rsc` `.zip` fetches, turn off
  zone-wide **Always Use HTTPS** and set `FORCE_HTTPS_EXCEPT_PACKS = "true"` on the Worker
  (see [tools/cloudflare/asset-edge-worker/README.md](../tools/cloudflare/asset-edge-worker/README.md)):
  `/<game>/ui/*`, `/<game>/manifest.json`, and `/status.json` redirect (`308`) to `https://`, while
  `/<game>/packs/*.zip` remains reachable over `http://`.
