# Datum lifecycle

`core/datums/datum.dm`. Destroy things with `qdel(D)`, never `del`.

`qdel(D, force)`:

1. marks D as being destroyed (`QDELETED(D)` and `QDESTROYING(D)` are TRUE from here, so two things that destroy each
   other don't loop and a weak reference to D stops resolving);
2. sends `COMSIG_QDELETING`;
3. calls `D.Destroy(force)`, where a type lets go of what it holds. Weak and lazy fields that point at D still do, so
   it can free whoever uses it (`if (user.seat == src)`);
4. sends `COMSIG_QDELETED`, which clears those fields (not when D asked to live);
5. drops D's components, signals and `tag` (BYOND never frees a datum with a tag);
6. hands D to `core_hooks().qdel_finish(D, hint)`, which by default takes it off the map so BYOND can free it, and
  deletes natively what never goes away by itself (a turf, an image, anything that asked for it).

`/atom/movable/Destroy()` destroys what the thing still holds, because BYOND never frees a container that has contents. A
type that spills its contents moves them out before it calls `..()`.

`Destroy()` returns a hint:

| Hint | Meaning |
| --- | --- |
| `QDEL_HINT_QUEUE` (also no return value) | Forget D. A turf or an image is deleted natively, because neither goes away when nothing refers to it |
| `QDEL_HINT_LETMELIVE` | Keep D: it is no longer marked, unless `force` was passed |
| `QDEL_HINT_IWILLGC` | D frees itself or stays in use (a turf that is only being replaced) |
| `QDEL_HINT_HARDDEL` | For a game's own collector: delete D natively later. The core only drops it |
| `QDEL_HINT_HARDDEL_NOW` | Delete D natively at once |

A game with its own garbage collector overrides `qdel_finish(datum/D, hint)` and queues D there; without `..()` it also
deletes turfs, images and `QDEL_HINT_HARDDEL_NOW` natively itself. One that measures clean-up overrides
`qdel_destroy(datum/D, force)`, which runs `Destroy()` and returns its hint. Set `core_hook_type` from
a global variable's initialiser when the game does this: map objects are made, and may be destroyed, before `/world/New()`.

Something that is not a datum is logged and deleted natively.
