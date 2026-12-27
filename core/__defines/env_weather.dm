// Environmental weather field grid defines (core/modules/env_sim/env_field_grid.dm, ss_env_weather.dm).

#define CORE_HAS_ENV_WEATHER 1

// Coarse grid geometry and bounded per-tick slice budgets.
#define ENV_WEATHER_CELL_SIZE 16
#define ENV_WEATHER_STEP_BUDGET 128
#define ENV_WEATHER_SURVEY_BUDGET 64

// Atmospheric pressure bounds and standard sea-level reference (hPa).
#define ENV_WEATHER_SEA_LEVEL_HPA 1013.25
#define ENV_WEATHER_MIN_HPA 870
#define ENV_WEATHER_MAX_HPA 1080

// Unconditionally stable per-second field relaxation rates.
#define ENV_WEATHER_TEMP_RATE 0.1
#define ENV_WEATHER_DEW_RATE 0.08
#define ENV_WEATHER_PRESSURE_RATE 0.15
#define ENV_WEATHER_CLOUD_RATE 0.2

// Soil moisture drying and wet-precipitation recharge rates (per second).
#define ENV_WEATHER_SOIL_DRY_BASE 0.008
#define ENV_WEATHER_SOIL_WET_RAIN 0.12

// Pure-scalar serialization schema version.
#define ENV_WEATHER_SCHEMA_VERSION 1

// Discrete precipitation kind identifiers.
#define ENV_PRECIP_NONE 0
#define ENV_PRECIP_DRIZZLE 1
#define ENV_PRECIP_RAIN 2
#define ENV_PRECIP_SLEET 3
#define ENV_PRECIP_FREEZING_RAIN 4
#define ENV_PRECIP_SNOW 5
#define ENV_PRECIP_SANDSTORM 6
