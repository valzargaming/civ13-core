# Discord Activity Proxy & Web Client

A game-neutral [Discord Activity](https://docs.discord.com/developers/activities/overview)
proxy and browser/WebGL2 client for BYOND games using `core/modules/discord/discord_activity.dm`.
**My character** shows a player the 15x15 tiles around their character, live, and **Play**
lets them play it from Discord or a normal browser. Beside the chat line they pick Say, Emote
or Command (`commands.js`). Optional game plugins (such as `planners` or `hotel`) can be
wired by a consuming game repository without modifying `core`.

```
Discord client -> Discord's proxy -> HTTPS tunnel -> server.mjs (127.0.0.1) -> each world's world/Topic
```

- **Who is asking** comes from Discord. Inside Discord, with proxy authentication on, its
  proxy signs every request with the application's key. Opened in a browser, the page asks
  the visitor to sign in with Discord using OAuth2 with PKCE (no client secret) and keeps a
  signed session cookie; the Discord access token is used once to identify them and is not
  stored. A request with neither gets only the page, or a JSON `signed_out` refusal.
- **Who may see what** is decided by the game on every frame: a player sees the characters
  of the BYOND keys verified to their Discord account, nobody else's.
- **Someone without a BYOND key** can make one character when the game allows it, once
  the bot vouches for their Discord account. The page keeps a random device ID in a cookie,
  which bans follow.
- **Its token** (`<group root>/discordplay-token.txt`, or `token_file` per game) can only
  watch, play, and run optional planner actions for the player who asks. It stays on the host
  and is never sent to the page or logged. A world that refuses it is left alone for ten
  minutes, because five refusals lock the host's other tools out too.
- **Discord's page rules** (Content-Security-Policy) run script files and code made while
  running, but no inline scripts. `page-shim.js` runs game-window scripts as files and wires
  up `on...` attributes, and `dialog-bridge.js` routes `alert`/`confirm`/`prompt` to modal
  `<dialog>` elements.
- **The view** is drawn with WebGL 2 (`scene.js` works out what lies where, `paint.js`
  draws it), as smoothly as the device can: walks slide between the game's updates. A
  device without WebGL 2 uses `byond-devtools`' renderer in a worker (`draw.js`). Each
  picture is sent once, and whole icon files are never sent.
- **Frames**: the page keeps four requests open, each answered with one frame, so frames keep
  coming however long an answer travels. The service asks a world 20 times a second for each
  viewer; more viewers share what the world says it can take (`rate`).
- **Playing** works for a player's own saved characters while nobody plays them in the game.
  `play.js` sends clicks, steps, hotkeys, the right-click menu (press and hold on a phone),
  chat and answers, and shows chat, inspector panels, questions and windows. `keys.js` lists
  the keys and buttons and `choices.js` lays menus out in columns with number keys. Windows
  are the game's own pages in a sandboxed frame (`game-page.js`).
- **Interact** in the right-click menu and the Tile list is a plain click with the hand in use, for things carried or beside
  the character. The page adds it, in place of a game's own `interact`, which typed commands still find.
- **Walking by a click**: a plain click on far ground, or Walk here in the right-click menu (`walkto`), walks there
  where the game plans routes: it overrides `start_walk_to()`, `click_walks()`, `offers_walk_to()` and
  `walk_to_next()` of `/datum/discord_activity`. A held walking key takes over. **Click to walk** in the page's menu
  turns the plain click off or on for that device.
- **The new page** (`frame.js`, `frame.css`) stands beside the old one: **New page** in the page's menu goes to it
  and back, for that device. The picture is 21x15 tiles or 15x15 (Settings, or drag the edges), the story with its
  channels and a typed line is under it, and side tabs are beside it. The page names no game. A game fills it in by
  overriding these procs of `/datum/discord_activity`:
  - `page_frame(W, M)`: its tabs, gauges and channels. Null, the default, offers no new page.
  - `page_panel(W, M, panel)`: the blocks of the open tab. The kinds are listed over `BLOCKS` in `frame.js`; bodies
    for aiming, worn things and wounds are drawn from the character's own limb masks.
  - `page_act(W, M, part, value)`: what a press does. The game checks it again; the page is never trusted.
  - `page_dances(W, M, name)`: the dances by kind, and the poses of one for its preview (`moves.js`).

  While the side tabs show, the picture has no hands or slots on it, so their boxes take what those took: a click uses
  what is in hand on the thing, Shift, Ctrl, Alt and the middle button go with it, and a mouse or a finger drags it onto
  another box, a slot, a bag or the picture; in a tab that scrolls, a finger rests on it for a moment first. The menu of a worn
  thing also takes it off. A `worn` slot tells `hand` and its own number after whether the held thing fits, a `bag` block its
  bag as `id`, and one whose places are slots of their own, as hands are, the empty ones as `free`, all from `W.menu_id()`.
- **Drags** (`drag`) go from a thing (`id`) or a tile (`x`, `y`) to a thing (`to`) or a tile (`tx`, `ty`), and reach the game as
  its own `MouseDrop()`. One that begins on bare ground takes up the thing beside the pointer on that tile, for things as
  thin as a cable; with none there, a longer one goes from tile to tile.
- **Typed commands** (`orders.js`) name a thing: `take axe`, `chop 2.oak` (the second nearest), `give bread to man`,
  `north 3`, `take stick; take flint` (five at most). The page finds the thing among what the character sees or carries,
  walks there and sends what a click or the thing's own menu would, so a typed command can do nothing a click can't. A
  command of the character's own with exactly that name comes first. Any click, walking key or press ends what is left.
  A game may override, on `/datum/discord_activity`:
  - `page_carried(W, M)`: what is in the hands, worn and in bags, as `[id, name, "hand" | "worn" | "bag"]`.
  - `is_working(W, M)`: whether the character is in the middle of timed work; the next command waits for its end.
  - `stride_begins(W, M)` and `stride_danger(W, M)`: why a typed walk must stop now, as a line of chat, or null.
- **Places in words** (`place.js`): when the character comes to a place, the story tells its name and text, the ways on,
  who is about and what there is to see, and each name is a link. The game gives the place; people and things come from the
  picture, so the words never tell more than it shows. `look` tells it again, `up` and `down` take the stairs, and
  `go to` takes a way on by its name. **Both**, **Picture** and **Story** over the story choose what stands there. In
  Story the place stays over the lines with how far everything is, and the story says who comes. A game overrides:
  - `page_place(W, M)`: `id`, `name`, `text`, and if it has them `note`, `details` and `ways` as `[key, name]`; `unseen`
    for somebody who can't see. Null for no place, FALSE to stay with the last one, as in a doorway.
  - `page_way(W, M, key)`: starts the walk to a way on. `page_detail(W, M, name)`: tells a detail of the place.
- **The map** (`map.js`) is what the character has seen, drawn from the picture's own colours: a round one beside the
  gauges, and the **Map** tab with places to go back to. It stays on the player's device (IndexedDB), one map for each
  character and land, so saves don't grow. `go to` a known place, or a click on the map, looks for a way over ground that
  was seen and walks it a stretch at a time; `remember camp` and `forget camp` name places. A game overrides:
  - `page_land(W, M)`: the land, as `id`, `storey`, `name` and `who`. The id has to change with every new round. Null for
    no map, as aboard a ship.
  - `page_sight(W, M, known)`: the tiles the character makes out now, without the dark ones.
  - `page_ground(W, M, T)`: `.` ground, `#` something in the way, `+` a door, `<` stairs, or null for none of it.
  - `walk_to_ground(W, M, T, storey)`: starts one stretch of the walk. `known` in `page_place()` keeps that place's name.
- **Leaving and coming back**: the story opens with what happened to the character since the player left. A tab with the id
  `rest` is the one about leaving: a typed `leave` opens it, and the blocks `leave` and `go` are made for it. **Stop
  playing** asks once more only when the character is in danger. A game overrides:
  - `page_recap(W, M)`: plain sentences about the time away, from what the character can tell. `W.recap` keeps them.
  - `page_risk(W, M)`: why this is a bad place to leave the character, or null.
- **Trade** (`trade.js`): while the character trades with somebody, a **Trade** tab shows what each side gives. Typed `offer`,
  `take back`, `agree` and `end trade` do the same. `core/modules/trade/trade_table.dm` keeps the trade, also for those who
  play without the page: a game calls `trade_desk().ask(M, other)` and answers the `trade_` hooks in `core/datums/hooks.dm`.
  `page_item(W, thing)` is how a thing looks in its boxes.
- **Moving limbs** (`limbs.js`) and **Tilted view** (`tilt.js`) render animated limbs and
  angled walls/objects when the world supplies `limbs`/`walls` frame metadata.
  Until the player presses the button, `discord_watch` has no `tilt`, and the game shows what suits the
  map. After that it is 1 or 0.
- **Movements that play once** (a gate that opens, a lever thrown) show when the game plays them
  with the core's `show_flick(state, thing)` in place of `flick(state, thing)`. **Smoke and
  sparks** (`particles.js`) rise from whatever has `particles`, without their gradients and
  depth. What `animate()` moves isn't seen, and a device without WebGL 2 shows neither.
- **Sound** (`sound.js`) fetches audio files from `/sound/` and plays them by distance and
  panning.

## Run it

Needs Node 22 or newer and a checkout of `byond-devtools` on the machine that hosts the
worlds.

```
node tools/discord_activity/server.mjs --config D:/private/discord-activity.json
```

```json
{
  "port": 47302,
  "application_id": "<Discord application ID>",
  "public_key": "<its public key, from General Information>",
  "public_url": "https://discord-app.example.com",
  "group_root": "D:/Worlds/group",
  "devtools": "D:/GitHub/byond-devtools",
  "servers": ["<Discord server ID>"]
}
```

- `servers` lists the Discord servers whose members may use it. `players` (user IDs) lets
  single people in anywhere, and `"everyone": true` lets in anyone who can open it. With none
  of them it answers nobody.
- `public_url` is the address browsers use to reach it. Discord sign-in returns to
  `<public_url>/auth/callback`. If omitted, the service derives it from forwarded host/proto
  headers.
- When `games` is omitted, `group_root` is served as the single default game (`default_game_id`,
  default `civ13`). To host one or more custom games, pass a `games` map:

```json
{
  "port": 47302,
  "application_id": "<Discord application ID>",
  "public_key": "<its public key, from General Information>",
  "devtools": "D:/GitHub/byond-devtools",
  "servers": ["<Discord server ID>"],
  "profile_origin": null,
  "games": {
    "kepler-station": {
      "name": "Kepler Station",
      "group_root": "D:/KeplerStation",
      "token_file": "D:/KeplerStation/discordplay-token.txt",
      "tgui_dir": "tgui/public",
      "tgui_regex": "^(tgui(?:-common|-panel)?\\.bundle)\\.(js|css)$",
      "icon_dirs": ["icons"],
      "sound_dirs": ["sound"],
      "lobby_land": null,
      "slots": [],
      "planners": false,
      "single_world": { "id": "station", "port": 2506 }
    }
  }
}
```

  `single_world` is used only when `launcher-host-status.json` is absent. Window assets are
  served from `/window/<game>/<land>/<name>` (and `/window/<land>/<name>` for the first
  configured game) and restricted to `tgui_dir` and `tgui_regex` with symlink-escape checks.
  The icon fonts of a tgui window (`font-awesome.css`, `v4shim.css`, `tgfont.css` and their font
  files) come from the game's `html/font-awesome/` and `tgui/packages/tgfont/static/`.

A game that supports only some of the keys names them in `offered_presses()`; the page then leaves
out the other buttons and keys. `command_refusal()` decides which commands still run while a
character can't act, and what the player is told about the rest.

## Parameterization & Optional Plugins

Game-specific defaults can be overridden via config keys, CLI flags, `createApp(config, options)`,
or environment variables:

| Setting | Config key | CLI flag | Env var | Default |
| :--- | :--- | :--- | :--- | :--- |
| Default game ID | `default_game_id` | `--game-id` | `DISCORD_ACTIVITY_GAME_ID` | `civ13` |
| Default game name | `default_game_name` | `--game-name` | `DISCORD_ACTIVITY_GAME_NAME` | `Civ13` |
| Page title | `app_name` | `--app-name` | - | First game name |
| Default TGUI dir | `default_tgui_dir` | `--tgui-dir` | `DISCORD_ACTIVITY_TGUI_DIR` | `UI/tgui` |
| Default TGUI regex | `default_tgui_regex` | `--tgui-regex` | `DISCORD_ACTIVITY_TGUI_REGEX` | `civ13-tgui` / `civ13-tgui-bootstrap` JS/CSS with optional hex hash |
| Profile proxy origin | `profile_origin` | `--profile-origin` / `--no-profile` | `DISCORD_ACTIVITY_PROFILE_ORIGIN` | `https://civ13.com` |
| Session cookie | `session_cookie` | `--session-cookie` | `DISCORD_ACTIVITY_SESSION_COOKIE` | `civ13_session` |
| OAuth state cookie | `state_cookie` | `--state-cookie` | `DISCORD_ACTIVITY_STATE_COOKIE` | `civ13_oauth_state` |
| Device cookie | `device_cookie` | `--device-cookie` | `DISCORD_ACTIVITY_DEVICE_COOKIE` | `civ13_device` |
| Plugin base dir | `plugin_dir` | `--plugin-dir` | `DISCORD_ACTIVITY_PLUGIN_DIR` | Module dir |
| Planners module | `planners_module` | `--planners-module` / `--no-planners` | `DISCORD_ACTIVITY_PLANNERS_MODULE` | `<plugin_dir>/planners.mjs` |
| Hotel module | `hotel_module` | `--hotel-module` | `DISCORD_ACTIVITY_HOTEL_MODULE` | `<plugin_dir>/hotel.mjs` |
| Hotel static dir | `hotel_dir` | `--hotel-dir` | `DISCORD_ACTIVITY_HOTEL_DIR` | `<plugin_dir>/hotel` |
| Extra static dirs | `public_dirs` | `--public-dir` | `DISCORD_ACTIVITY_PUBLIC_DIRS` | `[]` |
| Fallback repo root | `repo_root` | `--repo-root` | - | `../..` |
| Chat translator proxy | `translator_url` | `--translator-url` | - | `null` |

When `translator_url` is set to a loopback HTTP URL (`http://127.0.0.1:<port>` or `http://localhost:<port>`),
authenticated browser and Discord Activity sessions can call `POST /api/translate` with `{ text, source, target }`
(bounded size and timeout) without routing translation through DreamDaemon `world/Topic`.

`planners` and `hotel` are loaded dynamically at startup when configured; if the plugin modules
or static folders are absent on disk, startup continues cleanly with those features disabled.
`public/app.js` also loads `./planners.js` dynamically on demand and hides the Planners tab
when the plugin is absent or disabled for the active game.

## Browser sign-in

Outside Discord the page shows a **Sign in with Discord** prompt linking to `/auth/login`.
That sends the browser to Discord's OAuth2 authorization page and returns to `/auth/callback`,
where the one-time code is exchanged with S256 PKCE and no client secret.

`GET /api/auth/me` reports whether the visitor is signed in. `POST /api/auth/logout` and
`GET /auth/logout` clear the browser session.

## Browser voice gateway (optional)

Standalone web browser players can use proximity and radio voice through an authenticated
WebSocket-to-RMAD v1 TCP bridge (`voice_gateway.mjs`) targeting a Rigmesh
`ProximityVoiceServer`. It is **disabled by default**. Enable it with `voice_gateway` in
config or CLI flags:

```json
{
  "voice_gateway": {
    "router_host": "127.0.0.1",
    "router_port": 47400,
    "token_url": "http://127.0.0.1:47401/voice/token",
    "codec": "ima_adpcm",
    "allowed_origins": []
  }
}
```

CLI overrides: `--voice-router host:port`, `--voice-token-url <url>`, `--voice-world <id>`,
and `--voice-codec ima_adpcm|s16le`.

- `GET /api/voice/config` returns non-secret capabilities (`voice_enabled`, `codec`,
  `codec_id`, `sample_rate`, `frame_samples`, `ws_path`). `/api/modes` also includes
  `voice_enabled`.
- `GET /api/voice?view=<id>` upgrades to RFC 6455 WebSocket only after strict `Origin`
  verification (CSWSH protection), Discord proxy signature or signed browser session cookie,
  `servers`/`players`/`everyone` allowlist check, and ownership check on `view`.
- Uses canonical Rigmesh `RMAD` v1 codec IDs (`0 = s16le`, `2 = ima_adpcm`), self-contained
  mono IMA-ADPCM blocks (48 kHz, 480 samples / 10 ms), server-enforced `stream_id` and PTT
  gating, bounded backpressure, and rate limiting.
- `public/voice.js` + `public/voice-worklet.js` run cleanly under strict CSP (no inline
  scripts or blob URLs), with `AudioWorklet` + `ScriptProcessorNode` fallback, a bounded
  per-speaker jitter buffer (40 ms target / 80 ms cap), and additive multi-speaker mixing.

## Tests

Run the standalone server, topic, sprite, and plugin tests (mocking `decodeDmi`, Topic TCP,
and optional plugins with zero external checkouts or npm installs):

```
node --test tools/discord_activity/test_server.mjs
```
