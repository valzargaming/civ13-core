// Game-neutral visibility and multi-storey sight constants.
// Guarded with #ifndef so games may override defaults or include selectively.

#define CORE_HAS_VISIBILITY 1

// Visibility verdicts returned by geometric LoS evaluators.
#ifndef LOS_DENY
#define LOS_DENY 0
#endif
#ifndef LOS_WORLD
#define LOS_WORLD 1
#endif
#ifndef LOS_SURFACE
#define LOS_SURFACE 2
#endif
#ifndef LOS_OWN_SLOT
#define LOS_OWN_SLOT 3
#endif
#ifndef LOS_SELF
#define LOS_SELF 4
#endif

// Height-aware terrain LoS defaults (los_heightfield.dm).
#ifndef LOS_EYE_OFFSET_QUANTUM
#define LOS_EYE_OFFSET_QUANTUM 16
#endif
#ifndef LOS_GROUND_TOP
#define LOS_GROUND_TOP 0.25
#endif
#ifndef LOS_TERRAIN_RELIEF
#define LOS_TERRAIN_RELIEF 0.5
#endif
#ifndef LOS_TERRAIN_ALLOWANCE
#define LOS_TERRAIN_ALLOWANCE 0.5
#endif
#ifndef LOS_SPECKLE_NEIGHBOURS
#define LOS_SPECKLE_NEIGHBOURS 2
#endif
#ifndef LOS_TERRAIN_EPSILON
#define LOS_TERRAIN_EPSILON 0.001
#endif

// Storey invisibility band layout (storey_sight.dm):
// storeys occupy bands 30..99, skipping 60 (observer band).
#ifndef STOREY_FIRST_LEVEL
#define STOREY_FIRST_LEVEL 30
#endif
#ifndef STOREY_OBSERVER_LEVEL
#define STOREY_OBSERVER_LEVEL 60
#endif
#ifndef STOREY_LAST_LEVEL
#define STOREY_LAST_LEVEL 99
#endif
