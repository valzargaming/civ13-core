// Environmental ocean dynamics defines (core/modules/env_sim/env_ocean_grid.dm, ss_env_ocean.dm).

#define CORE_HAS_ENV_OCEAN 1

// Coarse grid geometry and bounded per-tick processing budget.
#define ENV_OCEAN_CELL_SIZE 16
#define ENV_OCEAN_STEP_BUDGET 128

// Current velocity and Ekman wind-drift coupling constants.
#define ENV_OCEAN_MAX_CURRENT 0.4
#define ENV_OCEAN_EKMAN_COEFF 0.012

// Significant wave height bounds, calm decay, and upwind swell advection rate.
#define ENV_OCEAN_MAX_WAVE_H 12.0
#define ENV_OCEAN_MIN_WAVE_H 0.01
#define ENV_OCEAN_WAVE_DECAY 0.96
#define ENV_OCEAN_SWELL_ADVECT 0.25

// Coastal storm surge caps and inverted-barometer reference constants.
#define ENV_OCEAN_MAX_SURGE_M 4.5
#define ENV_OCEAN_INV_BARO_M_PER_HPA 0.01
#define ENV_OCEAN_REF_PRESSURE_HPA 1013.25

// Pure-scalar serialization schema version for to_list() / from_list().
#define ENV_OCEAN_SCHEMA_VERSION 1
