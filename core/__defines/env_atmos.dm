// Environmental atmospherics and underwater simulation defines (core/modules/env_sim/).

#define CORE_HAS_ENV_ATMOS 1

// Ideal gas, thermal and physical constants.
#define ENV_R_IDEAL_GAS 8.31446
#define ENV_TILE_VOLUME_M3 2.5
#define ENV_MIN_AIR_VOL_M3 0.05
#define ENV_TCMB 2.7
#define ENV_T20C 293.15
#define ENV_MAX_TEMP_K 5000
#define ENV_ONE_ATM_KPA 101.325
#define ENV_STOREY_HEIGHT_M 2.5
#define ENV_LITERS_PER_M3 1000
#define ENV_SEAWATER_DENSITY 1025
#define ENV_STD_GRAVITY 9.80665

// Topology limits and multi-storey bitmask encoding (-8..15 fits 24-bit BYOND bitmasks).
#define ENV_MAX_ZONE_TILES 4096
#define ENV_TOPOLOGY_BUDGET_PER_TICK 128
#define ENV_STOREY_MIN -8
#define ENV_STOREY_MAX 15
#define ENV_STOREY_ALL 0xFFFFFF
#define ENV_STOREY_BIT(s) (1 << ((s) + 8))

// Solver convergence tolerances, flux scaling and bounded breach pull limits.
#define ENV_EPSILON_KPA 0.05
#define ENV_EPSILON_K 0.05
#define ENV_EPSILON_WATER 0.001
#define ENV_BREACH_PULL_KPA 25
#define ENV_MAX_PULL_ATOMS 8
#define ENV_GAS_CONDUCTANCE_COEFF 1.0
#define ENV_THERMAL_CONDUCTANCE_COEFF 0.15
#define ENV_LIQUID_CONDUCTANCE_COEFF 0.04

// Built-in ambient environment profile IDs.
#define ENV_AMBIENT_EARTH "earth"
#define ENV_AMBIENT_ORBIT_VACUUM "orbit_vacuum"
#define ENV_AMBIENT_LUNAR_VACUUM "lunar_vacuum"
#define ENV_AMBIENT_MARS_THIN "mars_thin"
#define ENV_AMBIENT_TOXIC_PLANET "toxic_planet"
#define ENV_AMBIENT_CRYO_PLANET "cryo_planet"
#define ENV_AMBIENT_OCEAN_SHELF "ocean_shelf"
#define ENV_AMBIENT_OCEAN_OPEN "ocean_open"
#define ENV_AMBIENT_OCEAN_DEEP "ocean_deep"
#define ENV_AMBIENT_OCEAN_ABYSS "ocean_abyss"

// Portal behavior bitflags (/datum/env_portal.flags).
#define ENV_PORTAL_OPEN (1<<0)
#define ENV_PORTAL_BREACH (1<<1)
#define ENV_PORTAL_LIQUID (1<<2)
#define ENV_PORTAL_PIPE (1<<3)
#define ENV_PORTAL_VERTICAL (1<<4)

// Airlock 7-state FSM identifiers (/datum/env_airlock_fsm.state).
#define ENV_AIRLOCK_IDLE_CLOSED "idle_closed"
#define ENV_AIRLOCK_CYCLING_IN "cycling_in"
#define ENV_AIRLOCK_OPEN_IN "open_in"
#define ENV_AIRLOCK_CYCLING_OUT "cycling_out"
#define ENV_AIRLOCK_OPEN_OUT "open_out"
#define ENV_AIRLOCK_FLOODING "flooding"
#define ENV_AIRLOCK_DRAINING "draining"

// Airlock FSM action bitmask returned by /datum/env_airlock_fsm/proc/step().
#define ENV_AIRLOCK_ACT_OPEN_IN (1<<0)
#define ENV_AIRLOCK_ACT_OPEN_OUT (1<<1)
#define ENV_AIRLOCK_ACT_PUMP_IN (1<<2)
#define ENV_AIRLOCK_ACT_PUMP_OUT (1<<3)
#define ENV_AIRLOCK_ACT_FLOOD (1<<4)
#define ENV_AIRLOCK_ACT_DRAIN (1<<5)

// Physiological exposure thresholds (kPa and water fill fraction 0..1).
#define ENV_O2_MIN_KPA 16
#define ENV_CO2_WARN_KPA 2
#define ENV_CO2_TOX_KPA 5
#define ENV_TOXIC_WARN_KPA 0.5
#define ENV_PRESSURE_VACUUM_KPA 20
#define ENV_PRESSURE_LOW_KPA 50
#define ENV_PRESSURE_HIGH_KPA 325
#define ENV_PRESSURE_CRUSH_KPA 550
#define ENV_WATER_WADE_FILL 0.5
#define ENV_WATER_DROWN_FILL 0.85
