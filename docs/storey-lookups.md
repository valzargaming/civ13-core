# Storey lookups

A turf on a storey map holds several floors. `locate(/obj/bed) in T` and `for (var/mob/M in T)` see what stands
on every storey of T, so a bed in the loft above, or a body in the cellar below, answers for the tile beside
someone. Most storey bugs come from this: items made on the ground under an upper floor, bodies on another storey
acting as walls, water or fire passing through floors.

## Helpers (core/datums/places.dm)

| Instead of | Use |
| --- | --- |
| `locate(type) in T` | `storey_locate(type, T, who)`: the first thing of type on who's storey of T |
| `for (var/x in T)` | `for (var/x in storey_contents(T, who))` |
| a known storey number | `storey_locate_at(type, T, storey)`, `storey_contents_at(T, storey)` |

`who` is whoever is asking (usually `src`; a held item counts as being on its holder's storey). While the
game's `storeys_in_use()` hook is FALSE the tile is looked up as it is, so a world without storeys pays nothing. Once
storeys are in use every tile is sorted by storey, also one with only the ground storey: someone in a loft never finds
what is on the open ground beside it, nor someone on the ground what flies overhead.

A lookup that must see every storey (an explosion that breaks every floor, clearing a tile, map generation) says so
with `// any storey` on its line.

## The check (tools/storeys/check_storey_lookups.py)

    python3 tools/storeys/check_storey_lookups.py scan  --dme game.dme [--config storeys.json]
    python3 tools/storeys/check_storey_lookups.py check --dme game.dme --baseline storey-baseline.json [--allowed-baseline base.json] [--base-scan scan.json] [--json]
    python3 tools/storeys/check_storey_lookups.py baseline --dme game.dme --baseline storey-baseline.json [--next --allowed-baseline base.json]
    python3 tools/storeys/check_storey_lookups.py fix   --dme game.dme --baseline storey-baseline.json (--new | --prefix code/x | --file code/x.dm)

It flags `locate(type) in X` (also written `locate(type, X)`), `for (var/... in X)` and `for (M in X)` when X is a tile: `get_turf()`, `get_step()`
and their kin, `locate(x, y, z)`, a typed turf variable or field (the variable of a loop over tiles included), `loc`
in a proc of a type that stands on a tile (`loc_is_tile`), `M.loc` with M of such a type, and `T.contents` for any of
those. Text inside a string is not code and is skipped (an
`[interpolation]` is still read). `check` fails on lookups the baseline doesn't list. Entries that are
gone are only a note (`stale` in the JSON), because two merges that cross can leave one on the base branch and that is
not the next pull request's fault; `fix --new` lowers them. With `--allowed-baseline` (the base branch's copy) it also
fails when the submitted baseline adds an entry or raises a count, so the baseline only shrinks. `--base-scan` takes a
baseline written from the base branch's code: only lookups found there may use the list, so a leftover entry can't let
its lookup back in. Entries are counted per file, proc and line text, so moving a
line doesn't change them.

`fix` rewrites flagged lookups in procs of a type that has a storey of its own (`who_roots`) to ask about src's
storey, and one in `M.loc` to ask about M's. A lookup in a global proc, a turf or a plain datum is listed for a person, who picks whose storey it means,
and so is `locate(src) in T`: it asks whether that very thing is there, which a type lookup can't say.

Check the asker before keeping a rewrite. Effects, roofs and covers have no storey of their own (smoke, a spray
puff, a chimney looking at the fireplace below), and an airship aloft answers with its sky storey: those lookups
need a storey passed in, or `// any storey` when the code filters by storey itself.

### When the tool starts to see more

A wider tool finds lookups the base branch's tool can't, and the older check would call their baseline entries grown.
Raise `TOOL` in the script and write the baseline with `baseline --next --allowed-baseline <base branch's copy>`: what
the base branch doesn't list goes under `next`, which older tools ignore. The next plain `baseline` folds it in;
`fix` lowers the counts and keeps the two parts apart.

The config is JSON. Every key is optional:

| Key | Default | Meaning |
| --- | --- | --- |
| `locate`, `contents` | `storey_locate`, `storey_contents` | The game's helper names, if it has its own |
| `who_roots` | `/obj`, `/mob`, `/atom/movable` | Procs of these types are fixed with src as the asker |
| `loc_is_tile` | `/mob`, `/obj/structure`, `/obj/machinery` | Types whose `loc` is a tile |
| `skip_prefixes` | none | Files the check ignores (the game's own storey helpers) |
| `any_storey_types` | none | Types that belong to the whole tile rather than one storey (roofs, lighting overlays, map markers); lookups for them are never flagged |

Game CI runs it like the raw reference check: the base branch's tool and baseline decide, a fix commit is pushed to
same-repository branches when it compiles, and anything else becomes a review (`tools/refs/ci_review.py report
--kind storeys`). Tests: `tools/storeys/test_check_storey_lookups.py`.
