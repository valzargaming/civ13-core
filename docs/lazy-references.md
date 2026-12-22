# Lazy references and lazy fields

A field that points at something elsewhere in the world (a ladder's other end, a followed mob, a connected drone)
must survive saves, loads, unloaded areas and travel to other regions. A raw pointer does none of that, and it keeps a
deleted object alive. Lazy references do all of it.

## Which kind of field

| The field points at | Declare and set it with | Saved as |
| --- | --- | --- |
| Something elsewhere in the world | `LAZY_VAR(/obj/structure/drone, drone)` and `SET_LAZY(drone, D)` | `drone_ref`, a lazy reference |
| Something the holder carries (in its contents) | a plain `var/obj/item/cell/cell` | the object, with its holder |
| Someone busy right now, not saved | a `var/tmp/mob/user` and `SET_WEAK(user, M)` | not saved |
| Several things elsewhere | `var/datum/lazy_list/followers` (`add`, `remove`, `has`, `live`, `prune`) | lazy references |

```dm
/obj/structure/ladder
	LAZY_VAR(/obj/structure/ladder, target)

/obj/structure/ladder/proc/link_to(obj/structure/ladder/other)
	SET_LAZY(target, other)        // other.SET_LAZY... -> SET_LAZY_ON(other, target, src)

/obj/structure/ladder/proc/climb(mob/M)
	if (target)                    // reads as usual
		M.forceMove(target.loc)
```

- `LAZY_VAR` declares the field as `tmp` and a saved `<name>_ref` beside it, so reading code never changes.
- After a load, `lazy_ref_note_restored(D)` binds every lazy field of `D`: at once when the target is loaded, or the
  moment it arrives later in the load.
- When the target is destroyed, lazy and weak fields are cleared, so they never keep a deleted object alive. That
  happens right after the target's `Destroy()`, which can still use them ("if (user.seat == src) free the user").

## Converting a field a game already saves

A save made before the change holds the field itself and no `<name>_ref`. The game's loader asks
`lazy_field_saved_raw(owner, field, saved_fields)` for each saved field. When it answers TRUE, the loader sets the
field as before (although it is `tmp` now) and passes it to `lazy_fields_adopt(owner, fields)`. The field gets its lazy
reference when the load ends, so converting it costs no world its links.

A target in nullspace is saved only through a raw pointer to it: move it into its holder instead of converting the
field. Code that copies fields by name sets them with `set_link_field(field, value)`.

## The save guard

A field that still points straight at something elsewhere is fixed when the world saves:

- The game's saver passes each field that holds a movable through `lazy_ref_guard(owner, field, value)`. A carried
  thing or a plain value comes back unchanged. A movable outside the owner comes back as a lazy reference, and a
  destroyed one as null.
- The loader passes the saved value through `lazy_ref_guard_restore(owner, field, value)`, which binds the field
  again and returns the live target. `lazy_ref_guard_restore_fields(owner, fields)` does it for every field a load
  just set.
- A target may have been written by an earlier level's file before any link gave it a persistent id. When the load
  ends, `lazy_ref_settle_waiting()` looks on the reference's last tile and storey (and inside what stands there) for the one
  thing of the target's type without an id, gives it the id and binds the links. Two candidates bind neither, and
  neither does one object that two ids would claim. A failed load passes `guess = FALSE` and skips this. The saver
  should record the place where the target's own level wrote it (it may have moved since), not where it stands now.
- A reference imported as an empty shell (past an importer's defer depth) and bound before its fields arrive is
  bound again when `lazy_ref_note_restored()` sees it.
- Each fixed field is noted once per type and field in `lazy_ref_report()`, with a count and no values or names.
  `flush()` writes it to `data/logs/raw_refs.json`. `tools/refs/check_refs.py --from-report` turns the report into
  a code fix.
- `core_hooks().lazy_guard_skip(owner, field, value)` lets a game keep a raw pointer it already saves another way.
