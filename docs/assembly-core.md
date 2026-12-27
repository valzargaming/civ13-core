# Assembly Core and MFD v2

Game-neutral foundation for multi-component assemblies (vehicles, vessels, buildings, machines,
furniture, computers, weapons) and composable multi-function displays. Nothing in `core/`
names a game's parts, maps, eras, or rules; games supply part catalogs, skins, cost tables,
validation checks, and movement physics on top.

## Modules (`core_assembly.dme`)

Include `core.dme`, or include `core_assembly.dme` after `core_base.dme` (and after
`core/modules/mfd/mfd.dm` when MFD v2 integration is wanted).

| File | Types | Purpose |
| --- | --- | --- |
| `core/__defines/assembly.dm` | `CORE_HAS_ASSEMBLY`, `COMSIG_ASSEMBLY_MUTATED`, `ASSEMBLY_BUS_*`, `ASSEMBLY_BODY_*`, `ASSEMBLY_BLUEPRINT_PREFIX` | Shared signals and constants |
| `core/modules/assembly/slot_host.dm` | `/datum/component/slot_host`, `/datum/assembly_part` | Typed slot capacities, capability aggregation, deterministic `faults()`, install/remove hooks, and automatic `COMSIG_QDELETING` cleanup |
| `core/modules/assembly/bus_graph.dm` | `/datum/assembly_bus_graph`, `/datum/assembly_bus_node`, `/datum/assembly_bus_edge` | Typed internal buses (`power`, `fuel`, `torque`, `fluid`, `signal`, `load`), reachability, shortest path, Edmonds-Karp `max_flow()`, `bus_balance()`, and cell/edge/node damage severing |
| `core/modules/assembly/blueprint.dm` | `/datum/assembly_blueprint`, `/datum/assembly_cell_spec` | 3D `(lx, ly, storey)` layered blueprints (base, skinned edges `N/S/E/W`, roof, undercarriage, typed slots, buses), deterministic BOM and topological stage compiler, canonical `C13ASM/2` encode/decode with MD5 check, and lossless `diff_against()` |
| `core/modules/assembly/assembly.dm` | `/datum/assembly`, `/datum/assembly_body` (5 subtypes), `/datum/assembly_cell`, `/datum/assembly_blueprint_preview` | Unified runtime assembly with dirty-cached mass, 3D center of mass, capabilities, and faults via `COMSIG_ASSEMBLY_MUTATED`, plus composable MFD page providers and read-only blueprint preview |
| `core/modules/assembly/design_plan.dm` | `/datum/piece_plan`, `/datum/design_plan`, `/datum/design_session`, `/proc/design_sessions()` | Staged piece-by-piece accounting, polymorphic plans with `COMSIG_DESIGN_PLAN_SAVED` save hooks, and a lazy unified session registry with bounded undo/redo |

## Slot host (`slot_host.dm`)

Attach `/datum/component/slot_host` to any datum or atom. Installed parts can be any `/datum`
(or `/obj/item`) implementing the polymorphic `assembly_*` hooks, or stock `/datum/assembly_part`.

```dm
var/datum/component/slot_host/SH = host.AddComponent(
	/datum/component/slot_host,
	list("powerplant" = 1, "seat" = 2),
	list("powerplant" = 1),
)
SH.install_part(engine)
var/list/caps = SH.capabilities()
var/list/faults = SH.faults()
```

Every install, remove, capacity change, or `qdel()` of an installed part emits
`COMSIG_ASSEMBLY_MUTATED` on the parent datum.

## Internal bus graph (`bus_graph.dm`)

`/datum/assembly_bus_graph` tracks directed or undirected edges across the six standard bus
types (`power`, `fuel`, `torque`, `fluid`, `signal`, `load`). Nodes anchor to optional local
cell keys `"lx,ly,storey"` and edges declare optional `via_cells`, so `sever_cell("0,1,0")`
severs every node and conduit passing through a damaged cell in one call.

```dm
var/datum/assembly_bus_graph/G = new
G.add_node(ASSEMBLY_BUS_TORQUE, "engine", 400, 0, "0,0,0")
G.add_node(ASSEMBLY_BUS_TORQUE, "axle", 0, 250, "0,2,0")
G.add_edge(ASSEMBLY_BUS_TORQUE, "engine", "axle", TRUE, 350, 0, list("0,1,0"))
G.can_reach(ASSEMBLY_BUS_TORQUE, "engine", "axle") // TRUE
G.sever_cell("0,1,0")                              // severs the shaft passing through (0,1,0)
G.can_reach(ASSEMBLY_BUS_TORQUE, "engine", "axle") // FALSE
```

## Blueprints and canonical `C13ASM/2` codec (`blueprint.dm`)

Every preset, surveyed assembly, and player plan shares one canonical 3D schema:

- `set_cell(lx, ly, storey, base_kind, base_material, base_skin, mass)` builds arbitrary
  connected polygons across negative and positive storeys.
- `C.set_edge(side, part_id, material, skin, armour, max_hp, mass)` attaches skinned modular
  perimeter parts on `N`, `S`, `E`, or `W`, decoupling visual skins from part types.
- `compile_bom(cost_catalog)` returns deterministic sorted `items` and `materials` counts.
- `compile_stages(cost_catalog)` topologically orders build steps (`base` lowest storey first,
  then `undercarriage`, `edges`, `roof`, `slots`, `buses`) and `to_piece_plan()` emits a ready
  `/datum/piece_plan`.
- `encode()` outputs `C13ASM/2:<md5-8>:<canonical-json>`; `assembly_blueprint_decode()` checks
  the prefix, MD5 checksum, version, cell coordinates, and edge sides before constructing a
  blueprint.
- `diff_against(target)` losslessly compares a blueprint against another blueprint or a live
  `/datum/assembly`, reporting missing/extra/changed cells, bases, edges, roofs,
  undercarriages, slots, and missing/extra/damaged buses.

## Unified runtime assembly and dirty cache (`assembly.dm`)

`/datum/assembly` binds one `/datum/assembly_body` (`static`, `mobile_grid`, `rail_consist`,
`turf_hull`, or `single_atom`), live `/datum/assembly_cell` entries, and a
`/datum/assembly_bus_graph`.

- `total_mass()`, `center_of_mass()`, `capabilities()`, and `faults()` are cached and only
  recompute when `COMSIG_ASSEMBLY_MUTATED` fires from a cell, slot host, bus graph, or dynamic
  `set_extra_mass()` change.
- `assembly_instantiate(bp)` instantiates a live assembly from any blueprint, and
  `survey_blueprint()` exports it back losslessly so `instantiate -> survey` roundtrips cleanly.

## MFD v2 (`core/modules/mfd/mfd.dm`)

MFD v2 stays backwards compatible with existing `/atom` MFD sources while upgrading the core
protocol (`CORE_HAS_MFD_V2`):

- **`/datum` sources:** All `mfd_*` hooks live on `/datum` (with `/atom/mfd_title()` keeping
  `"[name]"`), so `/datum/assembly`, `/datum/assembly_blueprint_preview`, and pure-datum
  controllers open directly without fake out-of-world `/obj` proxies.
- **Composable page providers:** Sources may return `/datum/mfd_page_provider` instances from
  `mfd_providers(user)` (sorted stably by `priority`). `/datum/assembly` automatically composes
  its overview provider, custom providers, and providers contributed by installed slot parts.
  `/datum/assembly_blueprint_preview` runs the same providers against a read-only virtual
  assembly for zero-drift blueprint previews.
- **Ready handshake and MD5 diffing:** `show_display()` initializes `last_reading_digest` from
  `md5(first_json)` to eliminate the duplicate push on the first poll tick. Once the client
  sends `mfd=mfd_ready` (or calls `mark_ready()`), stationary displays stop periodic `repeat`
  rebroadcasts while still pushing immediately whenever the digest changes.
- **Revisioned static payloads:** Sources or providers may return a non-null revision from
  `mfd_static_revision()` and static data from `mfd_static()`. Static data is embedded on open
  and resent only when the revision or page changes (or on pre-ready retry / forced sync).
- **Timers, escaping, slots, and payloads:** Displays poll via a single `TIMER_LOOP` canceled in
  `Destroy()`; embedded initial JSON escapes `<`, U+2028, and U+2029; `close_all()` closes all
  open slots for a mob (including extra slots past `slots`); `max_value_length` defaults to 256
  (overridable per frame or via `mfd_max_value_length()`) alongside optional structured JSON
  `payload` handling via `mfd_order_payload()`.
