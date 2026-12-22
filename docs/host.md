# Host lifecycle and planned stops

The launcher and the host scripts on the same machine talk to a running world through
`core/modules/host/host_lifecycle.dm`. Players are warned through `core/modules/host/host_countdown.dm`.

## Turning it on

The host writes two files next to the world:

- `config/lifecycle-token.txt`: 32 lowercase hex digits, a secret only the host knows.
- `config/lifecycle-revision.txt`: the commit id (40 hex digits) of the build it started.

The interface stays off until both files exist. Requests only count when they come from `127.0.0.1` and carry the token. A game can move either file by subtyping `/datum/host_lifecycle` and setting `token_path` / `revision_path`.

## Requests

A request is a world/Topic call: `host_lifecycle=1&token=<token>&action=<name>`, plus the action's own parameters and nothing else. Any parameter the action does not know is refused with `malformed_request`. Every answer is JSON: the status snapshot with `ok` and `error`.

| Action | Parameters | What it does |
| --- | --- | --- |
| `status` | none | The snapshot: `revision`, `session`, `port`, `clients`, `ready`, `busy`, `operation`, `shutdown_in`, `shutdown_kind`, `actions`, plus the game's fields |
| `planned_notice` | `seconds` (1-3600), optional `kind` | Counts players down to an update (or `restart`, `maintenance`, `shutdown`). The host carries the stop out when `shutdown_in` reaches 0. If staff call the notice off, `shutdown_in` goes back to null |
| `cancel_notice` | none | Calls off a notice that is still counting down |
| `save_shutdown` | `session`, `operation`, optional `warn` (0-3600) | Warns players for `warn` seconds, then saves through the game and stops the world. If the save fails, the world keeps running and reports `error` `save_failed` |

An action that starts work must carry the world's boot `session` (read it from `status`) and a fresh `operation` id of 32 hex digits. A world never accepts the same operation id twice, and rejects any session from an earlier boot. This means a replayed or stale request does nothing.

## Game hooks

Subtype `/datum/host_lifecycle` and set `host_lifecycle_type`:

- `status_extra(state)`: the game's own status fields (map, save generation).
- `world_ready()`: whether the world has finished starting. `save_shutdown` is refused with `refused:not_ready` before then, so a half-loaded world is never saved over the good save.
- `held_elsewhere()`: whether something else holds the world, such as a save or a load already running.
- `save_generation()`: the id of the last completed save. `save_failed` leaves the status once a later save completes.
- `save_for_stop(operation)`: saves before a stop and returns TRUE on success.
- `stop_world(operation)`: stops the world. The base calls `shutdown()`. A world still running 30 seconds later (`stop_wait`) plays on and reports `stop_failed`.

The game adds its own actions, such as handovers or moving players, by subtyping `/datum/host_action`:

- `name`: the action's name.
- `params` / `optional`: the parameters it requires or accepts.
- `operation`: `HOST_OP_NONE`, `HOST_OP_NEW` or `HOST_OP_CURRENT`.
- `perform(L, input, state)`: does the work and returns an error text or null. It must not sleep, so spawn any longer work and let the host follow it through `status`.

The Topic keyword is `host_lifecycle`. If a game's launcher already uses another keyword, subtype `/datum/world_topic/host_lifecycle` with that keyword. The lifecycle checks whichever keyword routed the request.

## Countdowns

`host_countdown().countdown(kind, seconds, reason)` sleeps until the time is up. It returns TRUE when the time runs out, and FALSE when staff call it off (`cancel(by)`) or a newer countdown replaces it. Players get a reminder at each of `marks`. `remaining()` and `status_text()` feed status panels.

Subtype `/datum/host_countdown` and set `host_countdown_type` to change how the countdown behaves:

- `say(kind, seconds, first)` and `say_cancelled(kind)`: how players hear it.
- `announce(event, kind, seconds, reason)`: what Discord hears.
- The `headline`, `detail` and `noun` texts.
- `before_stop(kind, serial)`: holds the stop while something unsafe is happening.
