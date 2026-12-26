// Environmental radiation and solar wind defines (core/modules/env_sim/env_rad_*.dm, ss_env_radiation.dm).

#define CORE_HAS_ENV_RADIATION 1

// Solar wind and CME flare state machine levels.
#define ENV_SOLAR_CALM 0
#define ENV_SOLAR_ELEVATED 1
#define ENV_SOLAR_CME_WARNING 2
#define ENV_SOLAR_CME_STORM 3

// Local source pull-based evaluation cap (tiles), water attenuation coefficient (1/m),
// and Geiger dosimeter LPFILTER time constant.
#define ENV_RAD_MAX_SOURCE_RANGE 12
#define ENV_RAD_WATER_MU 0.18
#define ENV_RAD_GEIGER_RC 3

// Discrete dosimeter alarm tiers.
#define ENV_RAD_TIER_SAFE 0
#define ENV_RAD_TIER_ELEVATED 1
#define ENV_RAD_TIER_HAZARD 2
#define ENV_RAD_TIER_CRITICAL 3

// Dose-rate thresholds corresponding to ENV_RAD_TIER_*.
#define ENV_RAD_RATE_ELEVATED 1.0
#define ENV_RAD_RATE_HAZARD 10.0
#define ENV_RAD_RATE_CRITICAL 50.0
