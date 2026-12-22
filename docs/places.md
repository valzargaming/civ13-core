# Places across storeys and z-levels

`core/datums/places.dm` answers spatial questions in three dimensions: where something is, what is above and below it, and whether something on one floor can reach or affect something on another. The same helpers work on storey maps, on z-level maps and on maps that use both.

A place is a turf plus a storey on it (`/datum/place`). Storeys stack inside a turf and z-levels stack turfs. Walking up from a turf's top storey leads to the lowest storey of the turf above it.

## What the game answers

These are hooks on `/datum/core_hooks`. The defaults describe a flat world with one storey and no stacked levels.

| Hook | Meaning |
| --- | --- |
| `storey_of(A)` | The storey of A. A is always on a turf: held or stored things are passed as their outermost holder |
| `storey_range(T)` | `list(low, high)`: the storeys T has. Negative storeys are cellars and holds |
| `storey_floor_between(T, s)` | TRUE when a floor separates storey `s` from `s + 1` on T |
| `storeys_in_use()` | FALSE while nothing in the world can be off the ground storey. Default TRUE. Override it with a cheap test (no storey pieces made yet) so tile lookups cost nothing until then |
| `storey_connector(A, other)` | TRUE for stairs, ladders and other things that belong to both of their ends. `other` is the thing on the far side, for a connector that only some can reach (a trapdoor, from the stairs under it). An override may leave it out |
| `level_above(z)` / `level_below(z)` | The z-level stacked above or below `z`, or null |
| `open_to_level_above(T)` | TRUE when T's top storey is open to the turf above it (open space, a hole, a shaft) |

## Helpers

| Helper | Use |
| --- | --- |
| `storey_of(A)`, `place_of(A)`, `same_storey(A, B)`, `turf_of(A)`, `outermost_holder(A)` | Where something is. Held items count as being where their holder is |
| `turf_above(T)`, `turf_below(T)`, `place_above(T, s)`, `place_below(T, s)` | The neighbouring places, ignoring floors |
| `storey_open_above(T, s)`, `storey_open_below(T, s)`, `storey_column_open(T, low, high)` | Floors between storeys on one turf |
| `place_open_above(T, s)`, `place_open_below(T, s)` | Whether things can pass, across storeys and levels |
| `vertical_path(T, s, steps)` | The open places above (steps > 0) or below (steps < 0), nearest first, up to the first floor: for smoke, blasts, falling and views |
| `storey_out_of_reach(A, B)`, `in_reach(A, B)` | Reach. Another floor blocks it unless a connector bridges the two |
| `places_connected(A, B)`, `places_blocked(A, B)` | Whether every floor between A and B is open where A or B stands. On one z-level the tiles need no storeys of their own: open air beside a loft joins the ground there to the loft |
| `storey_locate(type, T, who)`, `storey_locate_at(type, T, s)`, `storey_contents(T, who)`, `storey_contents_at(T, s)`, `turf_has_storeys(T)` | Tile lookups on one storey, instead of `locate(type) in T` and `for (var/x in T)`, which see every storey. While `storeys_in_use()` is FALSE they are the plain lookup. After that they always sort by storey: from a loft the open ground beside it is empty, and what flies over a one-storey tile isn't on its ground. See [storey-lookups.md](storey-lookups.md) |
| `places_in_range(center, range, vertical)` | The movables an effect at `center` touches: its own floor within `range`, plus the floors within `vertical` steps that are open at center's column |

A turf counts as the ground of every storey on it, so reach and connection checks pass when one side is a turf, and the game's building rules decide those cases.
