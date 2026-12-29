# Sparse Bubble Atlas

BYOND represents every z-level as a dense `(1, 1)`-anchored C++ turf pointer array of size
`world.maxx x world.maxy`, costing roughly `6.75 bytes` per tile slot even when unloaded tiles are
bare `world.turf` filler. On a `19,968 x 16,128` world (`322,043,904` tiles), placing even one
player near the far northeast corner of a `1:1` z-level allocates `2.07 GiB` of empty turf slots.
On fixed `.dmm` continent, ocean, orbit, and persistent worlds (`500 x 350` up to `2,000 x 2,000`),
full-map coarse weather and ocean solvers also step every cell continuously even when nobody is
online or all players occupy one small settlement.

`core_sparse_atlas.dme` (`core/modules/sparse_atlas/`) provides a game-neutral
`/datum/sparse_bubble_atlas` managed per z-level by `SSsparse_atlas` (`sparse_atlas_ss()`),
operating in two modes selected via `core_hooks().sparse_atlas_mode(z)`:

## 1. `SPARSE_ATLAS_MODE_VIRTUAL` (Physical Bubble Virtualization)

For streamed, procedural, or tile-pack worlds whose logical `width x height` far exceeds active
loaded ground:

- **Physical slot packing with void gutters:** Active square clusters are assigned contiguous slots
  on a compact 2D physical grid (`slot_squares x slot_squares`, default `20 x 20` squares =
  `640 x 640` tiles per unit slot), surrounded by an impassable filler gutter
  (`gutter_squares = 2` squares = `64` tiles) and a reserved southwest corner
  (`1..min_grid`) so compiled `/obj/map_metadata` markers at `(1, 1)` or `(1, 32)` are never touched.
- **Constant intra-bubble Euclidean offset:** Inside each `/datum/atlas_bubble`, physical and
  logical coordinates differ by a constant integer square offset `(off_cx, off_cy)`:
  `px = wx + off_x`, `py = wy + off_y`. Local tile geometry, `block()`, `range()`, lighting
  corners, multi-tile vehicles, projectiles, and 2.5D free-view rendering work unchanged.
- **`O(1)` coordinate translation:** `slot_map` maps any physical tile `(px, py)` to its owning
  bubble in `O(1)` (`bubble_at_phys_tile()`, `phys_to_world_xy()`, `sparse_atlas_world_x(A)`,
  `sparse_atlas_world_y(A)`), returning `null` inside void gutters.
- **In-slot re-centering, multi-slot expansion, and off-screen merging:**
  - When a player walks across the world and trailing squares behind them unload,
    `_accommodate_in_bubble()` re-centers the bubble inside its existing physical slot without
    growing `world.maxx` or `world.maxy`, relocating resident squares in topological non-overlapping
    order via `core_hooks().sparse_atlas_relocate_square()`.
  - Wide connected settlements or convoys expand into contiguous `span_x x span_y` slot rectangles
    (zero relocation when extending east/north into free adjacent slots).
  - When two separate bubbles approach within `merge_gap_squares` (`6` squares = `192` tiles, well
    outside visual and keep ranges), `merge_bubbles()` unifies them into one bubble offset before
    the players ever enter sight of each other.
  - Even **four players standing simultaneously in all four corners** of a `19,968 x 16,128` world
    occupy a `2 x 2` bubble grid (`~1,536 x 1,536` physical tiles = `~15 MiB` of turf slots instead
    of `2,074 MiB`). When everyone leaves, `prune_and_shrink(TRUE)` returns `world.maxx x world.maxy`
    to `32 x 32`.

## 2. `SPARSE_ATLAS_MODE_OVERLAY` (1:1 Interest-Bubble Dormancy)

For fixed `.dmm` maps (persistent continents, ocean shards, orbit lot worlds, stations, and round
modes) whose landmarks, edge crossings, and world saves require `1:1` coordinates (`off_x = 0, off_y = 0`):

- `SSsparse_atlas` polls `core_hooks().sparse_atlas_interest_points(z)` (connected players, active
  NPC anchors, online safehouses/beds, active ships, occupied orbital stations) and coalesces nearby
  boxes into 1:1 `/datum/atlas_bubble` regions (`sync_overlay_interests()`).
- When `core_hooks().sparse_atlas_hibernates_env(z)` is `TRUE` and `atlas.is_idle()`,
  `SSenv_weather` and `SSenv_ocean` pause solver ticks on `z` at `O(0)` CPU.
- When `core_hooks().sparse_atlas_cull_dormant_env(z)` is `TRUE`, cells inside or near active
  bubbles step every pass while distant wilderness cells step once every
  `SPARSE_ATLAS_DORMANT_STRIDE` (`8`) sweeps, preserving continuous continental meteorology and
  ocean state while cutting background solver work up to `8x`.

## Hooks and helpers

- `sparse_atlas_ss()` / `sparse_atlas_for(z, create)` - subsystem singleton and per-z atlas lookup.
- `sparse_atlas_world_x(A)`, `sparse_atlas_world_y(A)`, `sparse_atlas_world_xy(A)` - `O(1)` logical coordinates of any atom or turf.
- `sparse_atlas_turf_at(wx, wy, z, create_bubble)` - resolves logical `(wx, wy)` to a physical `/turf`.
- `core_hooks().sparse_atlas_mode(z)` - `SPARSE_ATLAS_MODE_DISABLED`, `VIRTUAL`, or `OVERLAY`.
- `core_hooks().sparse_atlas_logical_size(z)` - `list(width, height)` for virtualized levels.
- `core_hooks().sparse_atlas_interest_points(z)` / `sparse_atlas_overlay_radius(z)` - active interest sources in `OVERLAY` mode.
- `core_hooks().sparse_atlas_hibernates_env(z)` / `sparse_atlas_cull_dormant_env(z)` - `env_sim` dormancy and background-stride controls.
- `core_hooks().sparse_atlas_can_relocate_bubble(z, B)`, `sparse_atlas_relocate_square(...)`, `sparse_atlas_on_bubble_shifted(...)`, `sparse_atlas_before_grid_resize(...)`, `sparse_atlas_on_grid_resized(...)` - square relocation and resize callbacks for streamed ground loaders.
