# Side view

`core/modules/camera/side_view.dm` draws a cutaway picture of a map's storeys, and of stacked z-levels, seen from the side. It is meant for submarines, ships and tall buildings, where a view from above shows one deck at a time.

It is a prototype. No game uses it yet, and nothing runs until a game makes a `/datum/side_view`.

## How it draws

The picture is a slice. Columns run across the way the camera looks, rows are the storeys, and each cell is filled from the cut backwards: what stands on the cut tile, then the tile behind it, a little darker each time, until a wall closes the view. Everything nearer than the cut is left out, so moving the cut walks through a hull from side to side.

BYOND icons are drawn from above, so this is not a true side view:

- People, machines and crates stand upright and look as they do on the map. Facings are turned to the camera, so someone walking along a hull shows in profile.
- Floors are squashed into a thin slab and walls are stretched from floor to ceiling.
- Ladders and stairs are not drawn from their icons. The core draws a ladder or a flight of steps from the floor it stands on up to the next one, through the slab between them. Stairs climb the way they face: up to the side, or step over step when they climb towards or away from the camera.
- Something else that only makes sense from above (a rug, a chalk mark) looks wrong until the game returns a side icon for it from `side_look()`.

## Using it

```dm
/datum/side_view/submarine
	see_invisible = 60 // when the game hides other storeys by invisibility

/datum/side_view/submarine/fluid_share(turf/T, storey)
	return my_water_share(T, storey)

/datum/side_view_camera/submarine/usable()
	return ..() && viewer_is_at_the_station(viewer)

var/datum/side_view/submarine/V = new(station, WEST) // looks west, so north is right
V.left = 8
V.right = 8
new /datum/side_view_camera/submarine(user, V, "CENTER-8,CENTER")
```

The camera owns the view and closes itself when `usable()` says no. `move_cut(1)` and `move_cut(-1)` step the cut, and `turn_about()` looks from the other side. For another window, give a `screen_loc` on a second map control.

| Proc on `/datum/side_view` | The game answers |
| --- | --- |
| `kind_of(A)` | Hidden, floor, wall, standing, ladder or stairs. The default reads `density` and `opacity`, and draws whatever `storey_connector()` names as a ladder. Games with floor pieces, roofs, cables or see-through effects override it |
| `side_look(A, facing)` | A side icon for A, or null to use its own |
| `climb_rise(A)` | How many storeys a ladder or stairs goes up from its floor. The default is 1; -1 for a hatch that leads down; 0 for an end whose other half is drawn already |
| `fluid_share(T, storey)` | How full of water the room is, 0 to 1 |
| `darkness(T, storey)` | How black the room is drawn, 0 to 255 |

Storeys come from the places hooks ([places.md](places.md)): `storey_of()`, `storey_range()`, `level_above()` and `level_below()`.

## Limits

- It ignores line of sight. The game decides who may have the picture.
- The world builds each picture again every `refresh` (half a second). A 17 by 5 tile slice of three storeys on a Civ13 submarine took 8 to 15 ms, so one viewer costs 2 to 3% of the server and ten would cost too much. A busy game should share one picture between viewers or refresh less often.
- `cap` limits the things copied into one picture.
- It has been drawn from a running world by byond-devtools, not looked at in Dream Seeker. Each copy relies on a KEEP_TOGETHER group inside another one, which is the first thing to check there.
