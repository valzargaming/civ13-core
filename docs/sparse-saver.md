# Generic sparse saver

A saved level writes only the cells that differ from what an untouched cell of
that level is. A *baseline* (`/datum/sparse_baseline`) says what an untouched
cell is, so worlds with generated terrain, open sky or orbit levels, or fixed
station maps never write hundreds of thousands of unchanged tiles.

## Choosing baselines for a level

Games declare each level's baselines through `core_hooks().sparse_baselines(z)`
in the order a cell is checked against them:

```dm
/datum/sparse_baseline/uniform/open_space
	turf_type = /turf/space

/datum/core_hooks/my_game/sparse_baselines(z)
	if (z == 1)
		return list(/datum/sparse_baseline/authored, /datum/sparse_baseline/uniform/open_space)
	return null // defaults to /datum/sparse_baseline/ground
```

- A cell the **first** baseline calls untouched is omitted from the save.
- A cell a **later** baseline calls untouched costs one template number in the
  level's run-length plain-cell grid (for example, a station hull wall breached
  to open space).
- Every other empty turf whose changed fields are plain scalars also goes into
  the run-length plain-cell grid (up to 255 templates per level).
- Every remaining changed cell (turfs holding saveable contents or non-scalar
  fields) is written in full.
- Returning an empty `list()` saves that level in full with no sparse header.

## Built-in baselines

| Baseline | `kind` | An untouched cell is |
| --- | --- | --- |
| `/datum/sparse_baseline/uniform` | `"uniform"` | An explicit `turf_type` (and optional `area_type`), such as open air, space vacuum, or test fixtures |
| `/datum/sparse_baseline/ground` | `"ground"` | The most common unchanged `(turf, area)` pair sampled across the level |
| `/datum/sparse_baseline/generated` | `"generated"` | What a deterministic generator lays at `(x, y)` from `cell_type(x, y)`, `cell_fields(x, y)` and `seed` |
| `/datum/sparse_baseline/authored` | `"authored"` | What the shipped map placed there at startup (`record_authored_map()`) |

### Generated levels (`generated`)

Subtype `/datum/sparse_baseline/generated` and answer `cell_type(x, y)` and
optional `cell_fields(x, y)` from `(x, y, z, seed)` alone. The seed comes from
`seed` on the baseline or `core_hooks().sparse_seed(z)` and is stored in the
sparse header; loading a save against a different seed fails closed before any
tile is touched.

### Shipped maps (`authored`)

For fixed maps that players modify over time:

1. Call `sparse_saver().record_authored_map()` after the map has settled and
   before gameplay begins (`core_hooks().sparse_settle_map()` runs first). Each
   cell gets a startup digest of everything the saver would write for it, nested
   containers included.
2. At save time, cells whose digest still matches startup are left out. If a
   saved movable points to or from an object on an untouched cell (via a
   `LAZY_VAR` or raw movable field), both cells are promoted to full cells so
   restored links never duplicate or orphan their peer.
3. At load time, `load_world()` preflights every level first and verifies that
   all kept cells on the running server still match their startup prints. If
   people have already played on the server, the load refuses cleanly before
   clearing anything (`"Restart the server to load this save."`). Untouched
   cells stay as the current map built them, so map updates take effect
   everywhere players did not build or change.

## Saving and loading

```dm
// Atomic folder save (writes to <folder>.pending/ with complete.txt last, then swaps):
var/list/summary = sparse_saver().save_world("data/world_save/current/")

// Preflighted multi-level load (recovers .pending/ or .prev/ if interrupted mid-swap):
if (!sparse_saver().load_world("data/world_save/current/"))
	core_hooks().log_core(sparse_saver().last_error)

// Single-level /savefile helpers:
var/savefile/F = new("data/z1.sav")
sparse_saver().write_level_savefile(F, 1)
var/list/header = sparse_saver().read_savefile_header(F)
sparse_saver().read_level_savefile(F, 1)
```

## Hooks and atom callbacks

- `core_hooks().sparse_baselines(z)` - ordered baseline list for level `z` (`null` = `ground`, `list()` = full).
- `core_hooks().sparse_saved_levels()` - z-levels saved by `save_world()` when `levels` is omitted.
- `core_hooks().sparse_seed(z)` - seed for `generated` baselines on level `z`.
- `core_hooks().sparse_should_save(M)` - which movables save with their cell (`/obj` below invisibility 101 by default).
- `core_hooks().sparse_runtime_var(A, name)` and `A.sparse_runtime_var(name)` - runtime-only fields excluded from saves and prints.
- `A.sparse_map_rebuilt_var(name)` - map-derived fields (such as cable joins) ignored by authored prints and rejoined in `core_hooks().sparse_level_loaded(z)`.
- `core_hooks().sparse_change_turf(T, turf_path)` - game-specific turf replacement hook (for example `T.ChangeTurf(turf_path)`).
- `core_hooks().sparse_atom_extra_save(A)` / `sparse_atom_extra_load(A, extra)` - extra per-atom state such as reagents, materials, or baseturfs.
- `A.sparse_before_save()` / `A.sparse_after_load()` - per-atom pre-save and post-load lifecycle hooks.
- Lazy references (`LAZY_VAR`, `/datum/lazy_ref`, and the raw-pointer `lazy_ref_guard()`) round-trip automatically and settle across levels before `sparse_after_load()` runs.
