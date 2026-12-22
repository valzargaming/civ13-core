# Turning swings

A vehicle made of many tiles turns on the server in one go: every part is set down on its new tile, facing the new way. `core/modules/vehicles/turn_swing.dm` shows players that turn as the whole body swinging round a point. Nothing here moves anything or owns a timer.

## Showing a turn

Note where everything stands before the move, and which way it faces. Then move it all, and call:

```dm
// was_at: thing = the tile it left. dirs: thing = the dir it had.
var/list/left_out = turn_swing_all(was_at, dirs, null, turn_swing_span(was_at))
```

- It finds the turn that carried most of them (`turn_swing_fit()`), a quarter turn either way or a half turn. Pass the angle, in degrees anticlockwise, when you know it.
- Each thing is drawn back where it stood and carried round the pivot on an arc. The swing starts slowly, runs evenly and settles.
- It returns the things that did not move with the body, for you to slide some other way. That is all of them when the moves were not one turn.
- `turn_swing_time(span)` gives the time, 5 to 10 tenths of a second by the body's size, unless you pass one.
- Set `turn_swing_turns()` to return TRUE on things whose icons are seen from above, such as floors and roofs. They turn as they go. Everything else stays upright.
- A body drawn leaning off its tiles passes `lean_from` and `lean_to`, each `list(degrees clockwise, middle x, middle y)`. The swing then runs from the old lean to the new.
- To swing one thing, call `turn_swing(M, pivot x, pivot y, angle, time)`.

Set everything to a whole-tile glide first, or players see it slide from its old tile while it swings.

## Riders who walk

A rider's camera swings with them. A step's own animation would cut the swing off, so draw a step through these:

- `step_lag_drawn(x, y, time)` draws a mob sliding onto its place from x, y pixels off. FALSE means that no swing is running and no map is turned, so slide it your usual way.
- `own_step_animate_flags()` gives the `animate()` flags for a step's other animations.
- `craft_drawing_mob(M, time)` says that something else, such as a glide, is drawing M for that long.

## What the game supplies

Subtype `/datum/core_hooks`. All of them may be left alone.

| Hook | The game returns or does |
| --- | --- |
| `swing_deck_place(M)` | Where M stands on the vehicle: `list(vehicle, x, y)` in pixels from a part of it. Needed when the vehicle can sail on while it swings, so that its way is not taken for M's own steps |
| `swing_lies_with_floor(M)` | TRUE for other things drawn turned with the floor under them |
| `maps_turned()` | TRUE while a player's map is turned from north |
| `camera_shaken(M)` | TRUE while something shakes M's camera |
| `swing_carries_camera(C)` | TRUE when this player's view draws the camera's swing itself |
| `swing_hung(...)`, `swing_drawn(...)`, `swing_shown(...)`, `swing_walked(...)` | Whatever else has to follow: things in a floor's `vis_contents`, shadows, views of the game's own |

## Limits

- The transforms move in straight lines between the arc's keyframes, one each 30 degrees, or 15 for a body 6 tiles or more across. Turning things are drawn 4% larger meanwhile to keep the seams shut.
- The smoke test checks the geometry and where things start. It has no client.
