# Remote lookups

A lazy reference names its target by persistent id. When the target is neither live here nor in the unloaded store,
it may have travelled to another region of the group. Remote lookups find it and read the fields the game allows,
without moving it.

```dm
remote_lookup().configure(group_token)      // the group's shared token, 32+ characters
var/list/answer = remote_lookup().read(ref.target_id, list("name", "health"))
// list("state" = "loaded", "region" = "north", "fields" = list("name" = "Ada", "health" = 80))
remote_lookup().where(ref.target_id)         // "north", or null
```

`state` is one of four values:

- `loaded`: live in that region;
- `unloaded`: in that region's unloaded store;
- `moved`: the trail ends at a forward record;
- `gone`: no region knows the thing.

`read()` returns null when a region on the way can't be reached.

## Finding the region

1. This world: a live object, the unloaded store, or a forward record.
2. The region it was last found in (cached for ten minutes).
3. The game's own index: `core_hooks().locate_remote(id)`, for example a transfer agent that tracks moves.
4. The region that made the id. Ids start with the world id that made them, and
   `core_hooks().region_of_world_id()` turns that world id into a region.

Each world remembers where the things it held went. The game's travel code calls `note_departed(id, region)` when a
thing leaves and `note_arrived(id)` when one comes in. A lookup follows these records across at most four regions and
never asks one region twice. Forward records are kept for the newest 4,096 things; `save_data()` and `load_data()`
let the game store them with its saves.

## Answering other regions

- Worlds ask each other through the private `remote_lookup` Topic keyword with the group token. A host that sends five
  bad tokens is locked out for ten minutes.
- Only fields `core_hooks().remote_field_allowed(field, thing)` allows are answered. Nothing is readable until the
  game allows it. Values are text, numbers or null; anything else reads as null.
- Lookups sleep while they wait for an answer (five seconds per region at most). Call them from code that may sleep.
