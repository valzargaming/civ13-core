// Area-driven Lazy Daylight definitions (core/modules/lighting/lazy_daylight.dm).
// Draws plain daylight once per area on the lighting plane and allocates per-turf
// lighting overlays and corners on demand only while a light source shines on a turf.

#define CORE_HAS_LAZY_DAYLIGHT 1

// Default population-scaled spare overlay pool sizing.
#define LAZY_DAYLIGHT_MIN_POOL 32
#define LAZY_DAYLIGHT_PER_VISITOR_POOL 64
#define LAZY_DAYLIGHT_MAX_POOL 768
