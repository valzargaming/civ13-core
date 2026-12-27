// Assembly Core defines: game-neutral multi-component slots, typed internal bus graphs,
// 3D layered blueprints (C13ASM/2), unified assemblies/bodies, and design plans.

#define CORE_HAS_ASSEMBLY 1

// Signals emitted by Assembly Core datums and components.
#define COMSIG_ASSEMBLY_MUTATED "assembly_mutated" // (reason, detail)
#define COMSIG_SLOT_INSTALLED "assembly_slot_installed" // (slot_type, datum/part)
#define COMSIG_SLOT_REMOVED "assembly_slot_removed" // (slot_type, datum/part)
#define COMSIG_DESIGN_PLAN_SAVED "design_plan_saved" // (datum/design_plan/plan, mob/user)

// Typed internal bus categories for /datum/assembly_bus_graph.
#define ASSEMBLY_BUS_POWER "power"
#define ASSEMBLY_BUS_FUEL "fuel"
#define ASSEMBLY_BUS_TORQUE "torque"
#define ASSEMBLY_BUS_FLUID "fluid"
#define ASSEMBLY_BUS_SIGNAL "signal"
#define ASSEMBLY_BUS_LOAD "load"

// Unified runtime body kinds for /datum/assembly_body.
#define ASSEMBLY_BODY_STATIC "static"
#define ASSEMBLY_BODY_MOBILE_GRID "mobile_grid"
#define ASSEMBLY_BODY_RAIL_CONSIST "rail_consist"
#define ASSEMBLY_BODY_TURF_HULL "turf_hull"
#define ASSEMBLY_BODY_SINGLE_ATOM "single_atom"

// Modular perimeter edge sides on a 3D assembly cell.
#define ASSEMBLY_EDGE_N "N"
#define ASSEMBLY_EDGE_S "S"
#define ASSEMBLY_EDGE_E "E"
#define ASSEMBLY_EDGE_W "W"

// Canonical blueprint text encoding prefix and schema version.
#define ASSEMBLY_BLUEPRINT_PREFIX "C13ASM/2"
#define ASSEMBLY_BLUEPRINT_VERSION 2

// Topological construction stage order constants.
#define ASSEMBLY_STAGE_BASE 1
#define ASSEMBLY_STAGE_UNDERCARRIAGE 2
#define ASSEMBLY_STAGE_EDGES 3
#define ASSEMBLY_STAGE_ROOF 4
#define ASSEMBLY_STAGE_SLOTS 5
#define ASSEMBLY_STAGE_BUSES 6

// Design finding severities (compatible with games that define DESIGN_* themselves).
#ifndef DESIGN_ERROR
#define DESIGN_ERROR 1
#endif
#ifndef DESIGN_WARNING
#define DESIGN_WARNING 2
#endif
#ifndef DESIGN_NOTE
#define DESIGN_NOTE 3
#endif
