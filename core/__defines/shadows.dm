// Shared constants for game-neutral solar astronomy, cloud attenuation,
// wall shadow projection, and hill shading (core/modules/shadows/).
// Sky defines are guarded with #ifndef so games that already define them
// compile cleanly with zero redefinition warnings.

#ifndef SUN_SKY_AIR
#define SUN_SKY_AIR "air"
#endif
#ifndef SUN_SKY_DUST
#define SUN_SKY_DUST "dust"
#endif
#ifndef SUN_SKY_NONE
#define SUN_SKY_NONE "none"
#endif

// Solar geometry defaults (Earth axial tilt in degrees, min shadow elevation).
#define SHADOW_SUN_AXIAL_TILT 23.44
#define SHADOW_SUN_MIN_ELEVATION 2

// Daylight curve defaults.
#define SHADOW_SUN_LIGHT_FLOOR 0.7
#define SHADOW_SUN_TWILIGHT_LIGHT 0.25
#define SHADOW_SUN_TWILIGHT_DEPTH 12
#define SHADOW_SUN_MIDNIGHT_LIGHT 0.5
#define SHADOW_SUN_FULL_MOON_LIGHT 0.08

// Daylight colour defaults.
#define SHADOW_SUN_TINT_NEUTRAL_EL 40
#define SHADOW_SUN_TINT_LOW_R 1.18
#define SHADOW_SUN_TINT_LOW_G 1.00
#define SHADOW_SUN_TINT_LOW_B 0.78
#define SHADOW_SUN_TINT_DUST_HIGH_R 1.08
#define SHADOW_SUN_TINT_DUST_HIGH_G 1.00
#define SHADOW_SUN_TINT_DUST_HIGH_B 0.90
#define SHADOW_SUN_TINT_DUST_LOW_R 0.95
#define SHADOW_SUN_TINT_DUST_LOW_G 0.98
#define SHADOW_SUN_TINT_DUST_LOW_B 1.10

// Cloud attenuation defaults.
#define SHADOW_CLOUD_THIN 0.2
#define SHADOW_CLOUD_THICK 0.8
#define SHADOW_CLOUD_STEPS 4
#define SHADOW_CLOUD_LOSS 0.9
#define SHADOW_CLOUD_POOL_LOSS 0.5

// Wall shadow bitmask sampling defaults.
#define SHADOW_WALL_REACH 3
#define SHADOW_WALL_SAMPLES 8
#define SHADOW_WALL_HALF_WIDTH 0.13

// Hill cast-shadow defaults.
#define SHADOW_HILL_LEVEL_TILES 1
#define SHADOW_HILL_RANGE 24
#define SHADOW_HILL_PENUMBRA 0.5
#define SHADOW_HILL_PENUMBRA_SPREAD 0.12
#define SHADOW_HILL_RELIEF 1.6
#define SHADOW_HILL_LIGHT_STEP 0.22
