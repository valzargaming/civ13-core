# Cloudflare Worker + R2 Multi-Game Asset CDN & Status Edge

A zero-dependency Cloudflare Worker (`worker.mjs`) that serves `civ13-core` Asset Streaming
outputs (`packs/*`, `ui/*`, `manifest.json`) for multiple games from a single **100% free
Cloudflare R2** bucket, plus an edge-cached public status endpoint (`/status.json` and
`/<game>/status.json`) so launcher discovery, web status badges, and sleeping-world status
checks cost **0 requests on the game host**.

## Free-Tier Budget Design ($0/month)

Cloudflare's free tier includes:
- **R2 Storage**: 10 GB-month storage, 1,000,000 Class A writes/month, 10,000,000 Class B reads/month,
  **$0 egress fees**.
- **Cloudflare Workers Free**: 100,000 Worker requests/day + `caches.default` edge caching on custom
  domains (and optional Cache Rules on the zone so edge cache hits bypass Worker invocations entirely).

How this stack stays comfortably inside the free tier across 10+ hosted games:
1. **Shared multi-game R2 bucket with an 8.5 GiB guard**: `tools/assets/publish_r2.py` namespaces each
   game under `<game>/` (`civ13/`, `tdm/`, `pocket-stronghold/`, `kepler-station/`, etc.), enforces an
   `8.5` GiB bucket-wide cap by default, skips already-uploaded hashed files, and prunes old pack/UI
   generations while keeping the latest 3 manifest generations.
2. **Zero repeat R2 Class B reads on immutable assets**: `/<game>/packs/<pack>_<sha8>.zip` and
   `/<game>/ui/<asset>` carry content hashes in their filenames, emit
   `Cache-Control: public, max-age=31536000, immutable`, and populate `caches.default` on the first
   fetch. Subsequent `GET`, `HEAD`, `If-None-Match`, and HTTP `Range` requests at that Cloudflare PoP
   are served directly from edge cache with **0 R2 reads**.
3. **Zero-404 atomic manifest cutover**: `publish_r2.py` uploads all new `packs/*` and `ui/*` objects
   first, `HEAD`-verifies every file referenced by `manifest.json`, and uploads `/<game>/manifest.json`
   **last**. The Worker serves `/<game>/manifest.json` with `Cache-Control: no-cache, must-revalidate`
   so worlds and clients observe rotated pack hashes immediately after cutover.
4. **Edge-cached public status**: BSM (`Manager.Cli`) pushes sanitized host/game status via
   `PUT /status.json` (or `PUT /<game>/status.json`) authenticated by `X-Status-Token`. Public
   `GET /status.json` and `GET /<game>/status.json` responses are cached at the Cloudflare edge
   (default 30s `s-maxage`), shielding the host completely from status polling spikes.

## Routes

| Method | Route | Cache Policy | Description |
| :--- | :--- | :--- | :--- |
| `GET`, `HEAD` | `/healthz` | `no-store` | Worker liveness probe (`{"ok":true}`) |
| `GET`, `HEAD` | `/<game>/packs/<pack>_<sha8>.zip` | `public, max-age=31536000, immutable` + `caches.default` | Deterministic BYOND `client.preload_rsc` `.zip` packs (`Range`, `ETag`, CORS) |
| `GET`, `HEAD` | `/<game>/ui/<rel_path>` | `public, max-age=31536000, immutable` + `caches.default` | Content-hashed UI webroot assets (`Range`, `ETag`, CORS) |
| `GET`, `HEAD` | `/<game>/manifest.json` | `no-cache, must-revalidate` | Current game manifest (`ETag` + `If-None-Match` `304` supported) |
| `GET`, `HEAD` | `/status.json` | `public, max-age=15, s-maxage=30, stale-while-revalidate=60` | Combined public host/games status JSON |
| `GET`, `HEAD` | `/<game>/status.json` | `public, max-age=15, s-maxage=30, stale-while-revalidate=60` | Per-game status JSON (direct object, or extracted from root `status.json`'s `games` list/map) |
| `PUT`, `POST` | `/status.json`, `/<game>/status.json` | Refreshes `caches.default` immediately | Authenticated status push (`X-Status-Token` header, `<= 65536` bytes JSON object) |

Internal R2 prefixes (such as `<game>/_history/generations.json` written by `publish_r2.py`) and
any path containing `..`, `.`, `\`, `//`, or percent-encoded traversal tokens (`%2e`, `%2f`, `%5c`,
`%00`) are strictly rejected before touching R2.

## BYOND 516 TLS 1.2 & HTTP `/packs/` Compatibility

BYOND 516 Dream Seeker downloads `client.preload_rsc` `.zip` URLs through its native HTTP/WinINet
client rather than the embedded WebView2/CEF browser control. To guarantee trouble-free `.zip`
downloads across Windows and Linux/Wine Dream Seeker clients on a Cloudflare Free zone:

1. **TLS 1.2 compatibility (recommended primary setup)**:
   - In Cloudflare Dashboard -> **SSL/TLS -> Edge Certificates**:
     - Keep **Universal SSL** enabled.
     - Set **Minimum TLS Version** to **TLS 1.2** (do **not** set Minimum TLS Version to TLS 1.3,
       because legacy WinINet/Wine Schannel stacks often negotiate TLS 1.2 ECDHE cipher suites).
   - Verify a real Windows/Wine BYOND 516 Dream Seeker client fetches `https://assets.example.com/<game>/packs/<pack>_<sha8>.zip`.
2. **Optional plain-HTTP fallback scoped strictly to `/<game>/packs/*.zip`**:
   - If legacy Wine/Windows 7 clients fail TLS handshakes, disable zone-wide **Always Use HTTPS** in
     Cloudflare Dashboard -> **SSL/TLS -> Edge Certificates** and set `FORCE_HTTPS_EXCEPT_PACKS = "true"`
     in `wrangler.toml`.
   - With `FORCE_HTTPS_EXCEPT_PACKS = "true"`, the Worker redirects `http://` -> `https://` (`308`)
     for `/<game>/ui/*`, `/<game>/manifest.json`, and `/status.json`, while serving
     `http://assets.example.com/<game>/packs/<pack>_<sha8>.zip` directly without redirect.

## Deployment

1. Create a free R2 bucket in Cloudflare (or via Wrangler):
   ```bash
   npx wrangler r2 bucket create byond-game-assets
   ```
2. Copy `wrangler.toml.example` to a private deployment config (outside git), set your zone's custom
   domain route (`assets.example.com/*` - required because Cloudflare only enables `caches.default`
   on custom domain routes, not `*.workers.dev`), and deploy:
   ```bash
   npx wrangler secret put STATUS_PUSH_TOKEN
   npx wrangler deploy
   ```
3. Optional Cloudflare Free Cache Rule (saves against the 100k/day Worker request quota):
   - In Cloudflare Dashboard -> **Caching -> Cache Rules**, add a rule matching:
     `Hostname equals assets.example.com` and `URI Path matches regex ^/[a-z0-9_-]+/(packs|ui)/`
     -> **Eligible for cache**, **Edge TTL: Respect origin**. Cloudflare's CDN tier will then serve
     cached packs and UI assets before even invoking the Worker.
4. Create an R2 API Token scoped to **Object Read & Write** on `byond-game-assets` only, store its
   credentials in a private file outside the repository (e.g. `/etc/civ13/r2-credentials.json` with
   mode `0600`), and publish assets with `tools/assets/publish_r2.py`.

## Tests

Run the zero-dependency unit test suite with Node 22+:

```bash
node --test tools/cloudflare/asset-edge-worker/test_worker.mjs
```
