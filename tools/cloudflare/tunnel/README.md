# Cloudflare Tunnel (`cloudflared`) Ingress for Discord Activity, Web Play & BSM Operator API

Routes all HTTPS and WebSocket web traffic to `127.0.0.1` loopback services over an outbound-only
**100% free Cloudflare Named Tunnel** (`cloudflared`), so the Linux host opens **zero** public HTTP
or WebSocket ports on its cloud firewall/VCN Security List.

## What Rides the Tunnel

1. **`play.example.com` -> `http://127.0.0.1:47302` (`tools/discord_activity/server.mjs`)**:
   - **Discord Activity & Browser WebGL2 Play**: live 15x15 view, full browser play, TGUI sandboxed
     windows (`/window/<game>/<land>/<name>`), moving limbs, tilted 2.5D view, and Discord OAuth2
     PKCE sign-in (`/auth/login`, `/auth/callback`, `/auth/logout`).
   - **Hotel Delphine**: social hub tab and room/moderation APIs when the `hotel` companion world
     and plugin are active.
   - **Planners**: building/floorplan sheets (`/api/plan`, `/plan/*`) when enabled for a game.
   - **Gameplay Recording & Overwatch Replay Viewer**: `/replay.html` + `replay.js` tamper-evident
     evidence bundle viewer.
   - **Browser Proximity & Radio Voice (`voice_gateway.mjs`)**: `GET /api/voice?view=<id>` RFC 6455
     WebSocket upgrade (`cloudflared` proxies HTTP/1.1 `Upgrade: websocket` natively over the
     tunnel to `127.0.0.1:47302`, which bridges audio frames to the loopback Rigmesh
     `ProximityVoiceServer` on `127.0.0.1:47400`).
2. **`ops.example.com` -> `http://127.0.0.1:47310` (Headless BSM `Manager.Cli` Operator API)**:
   - Loopback-only operator REST endpoints (`/api/health`, `/api/status`, `/api/journal`,
     `/api/commands`) protected by **two independent authentication layers**:
     1. **Cloudflare Access (Zero Trust Free plan - up to 50 users at $0/month)** at Cloudflare's
        edge, blocking unauthenticated traffic before it ever enters the tunnel.
     2. **`Manager.Cli` Bearer Token** (`--token-file`, constant-time check on `127.0.0.1`).

> BYOND Dream Seeker game connections (`byond://host:port`) use BYOND's raw binary TCP protocol and
> connect directly to the host's public TCP ports (gate/doorman/relay). Only HTTP, HTTPS, and
> WebSocket services ride `cloudflared`.

## Setup

### 1. Create and route the free tunnel

```bash
# Authenticate once and create the named tunnel
cloudflared tunnel login
cloudflared tunnel create byond-host

# Create proxied CNAME records on your Cloudflare Free zone
cloudflared tunnel route dns byond-host play.example.com
cloudflared tunnel route dns byond-host ops.example.com
```

Copy `config.yml.example` to `/etc/cloudflared/config.yml`, substitute `<TUNNEL_UUID>` and your
domain, lock file permissions (`chmod 0600 /etc/cloudflared/*.json /etc/cloudflared/config.yml`),
and verify the ingress table:

```bash
cloudflared tunnel --config /etc/cloudflared/config.yml ingress validate
cloudflared tunnel --config /etc/cloudflared/config.yml ingress rule https://play.example.com/replay.html
cloudflared tunnel --config /etc/cloudflared/config.yml ingress rule https://ops.example.com/api/health
```

### 2. Configure Discord Activity & Browser Voice (`play.example.com`)

1. In `discord-activity.json` (kept private outside git), set:
   - `"port": 47302`
   - `"public_url": "https://play.example.com"`
   - If `voice_gateway` is enabled, include `"https://play.example.com"` (and your Discord Activity
     `https://<application_id>.discordsays.com` origin) in `voice_gateway.allowed_origins` (when
     `allowed_origins` is `[]`, `server.mjs` validates `Origin` against `public_url` and Discord's
     activity proxy automatically).
2. In the [Discord Developer Portal](https://discord.com/developers/applications) for your
   application:
   - **OAuth2 -> Redirects**: add `https://play.example.com/auth/callback`.
   - **Activities -> URL Mappings**: map `/` -> `play.example.com`.
3. Ensure **WebSockets** is enabled on your Cloudflare Free zone (**Network -> WebSockets -> On**,
   enabled by default) so `/api/voice` upgrades cleanly.

### 3. Lock `ops.example.com` behind Cloudflare Access (Zero Trust Free)

Never expose `ops.example.com` without an edge Access policy:

1. Open **Cloudflare Zero Trust -> Access -> Applications -> Add an application -> Self-hosted**.
2. Set **Application domain** to `ops.example.com` (covering all paths).
3. Add an **Allow** policy restricted to your operator email(s) or GitHub user/team identity.
4. For automated CLI or CI scripts querying `ops.example.com`, create a **Service Token** under
   **Access -> Service Auth -> Service Tokens**, add a **Service Auth** policy for that token on
   `ops.example.com`, and pass both Access and BSM headers:
   ```bash
   curl -fsS https://ops.example.com/api/status \
     -H "CF-Access-Client-Id: $CF_ACCESS_CLIENT_ID" \
     -H "CF-Access-Client-Secret: $CF_ACCESS_CLIENT_SECRET" \
     -H "Authorization: Bearer $(cat /etc/civ13/bsm-operator.token)"
   ```

### 4. Public status without hitting `ops.example.com`

Do **not** expose `ops.example.com` publicly for server-status badges or launcher discovery.
Instead, configure `Manager.Cli daemon` with `--status-push-url https://assets.example.com/status.json`
and `--status-token-file /etc/civ13/r2-status.token` so public status is pushed periodically to
`tools/cloudflare/asset-edge-worker/worker.mjs` and served 100% from Cloudflare's free edge cache.
