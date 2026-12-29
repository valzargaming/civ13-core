# Gameplay Recording, Anti-Cheat Evidence & Deathcams

`core/modules/recording/` provides game-neutral server-side gameplay recording, rolling
anti-cheat ring buffers, Overwatch-style deathcams, tamper-evident evidence bundles, and
unified GitHub/Discord ticket attachment uploads.

## Modules

- `core/__defines/recording.dm` - Schema identifiers (`civ13.core.recording.v1`,
  `rigmesh.byond.live_capture.v1`), capture modes, and safety limits.
- `core/modules/recording/recording_evidence.dm` - Hash-chained JSONL bundle writer
  (`/datum/recording_bundle`, SHA-256 via `rust_g` with explicit MD5 fallback) and
  `/datum/evidence_uploader` (`/proc/evidence_uploader()`).
- `core/modules/recording/recording_manager.dm` - `/datum/gameplay_recorder`
  (`/proc/gameplay_recorder()`), demand-driven `/datum/subsystem/recording` (zero idle
  overhead when no sessions are active), and authenticated `agent_api` actions.

## Capture Modes

1. **On-demand staff recording (`start_staff`)**: Records incremental tile/appearance deltas
   (reusing `/datum/discord_appearance_table` with zero Dream Seeker overhead) and
   authoritative events (`move`, `click`, `action`, `chat`, `combat`, `transfer`, `connect`,
   `disconnect`, `anomaly`, `marker`) around a target mob/ckey or fixed turf.
2. **Rolling ring buffer (`start_ring` / `clip_ring`)**: Keeps the last `N` seconds (default
   `180 s`, max `300 s`) with periodic keyframes in memory. Calling `clip_ring()` freezes
   and writes the prior window into a finalized hash-chained bundle retroactively when a
   cheat report, ahelp, or movement anomaly fires.
3. **Overwatch deathcams (`trigger_deathcam`, `save_deathcam`, `report_deathcam`)**:
   - Opt in per game/ruleset (for example TDM) via `core_hooks().recording_deathcam_enabled(victim, killer)`.
   - Clips the last `recording_deathcam_seconds()` (default `10 s`) from the killer's ring
     buffer (falling back to the victim's ring) with `see_invisible = 0` so invisible staff
     never leak.
   - `save_deathcam(victim_ckey, clip_id)` routes Discord-linked players (`discord_link().linked_id()`)
     to `discord_bridge().send("mail_clip", ...)` requesting a private thread in `#mail` that
     pings the member; unlinked players stay strictly in-game (`delivery = "ingame_only"` via
     DreamSeeker/web viewer hooks).
   - `report_deathcam(victim_ckey, clip_id, reason)` verifies clip ownership and attaches the
     tamper-evident clip descriptor directly to a Discord moderation ticket.
4. **Optional player self-recording (`start_player`)**: Gated by
   `core_hooks().recording_player_allowed()`, enforces per-player duration/session/cooldown
   caps and `see_invisible = 0`.
5. **Rigmesh live Dream Seeker capture (`request_rigmesh_capture`)**: Emits a sanitized
   `rigmesh.byond.live_capture.v1` job spec to `core_hooks().recording_dispatch_rigmesh()`
   and spools `rigmesh_job.json` for pixel-exact live client `ddagrab` capture.

## Ticket & GitHub Attachment Uploads

- `evidence_uploader().upload_github_file(...)` uploads base64 attachments through
  `core_http_client()` with whitespace stripping, optional fallback token support,
  collision-safe `422` nonce retry, strict HTTPS URL validation, and `core_hooks().log_core()`
  diagnostics (never storing or logging credentials).
- `discord_tickets().attach(ckey, author, attachments, message, ...)` and optional
  `attachments` on `discord_tickets().note()` send validated attachment descriptors over
  `discord_bridge()`.

## Companion Tools

```bash
# Verify tamper-evident hash chain and inspect anomalies
python3 tools/recording/verify_bundle.py data/recordings/<id>

# Export MP4/WebM video or a PNG still via ffmpeg
node tools/recording/export_video.mjs data/recordings/<id> --out evidence.mp4 --fps 10 --scale 2
node tools/recording/export_video.mjs data/recordings/<id> --still-at 1.5 --still-out shot.png
```

Open `tools/discord_activity/public/replay.html` in any browser (or DreamSeeker WebView2)
to load `manifest.json` + `stream.jsonl`, verify the SHA-256 chain client-side, scrub
frames at `0.25x-4x`, jump to combat/anomaly/chat events, and inspect tiles.
