// Immutable singleton ambient environment profiles (zero per-turf allocations).
// Unenclosed exterior turfs resolve O(1) via env_profile_at() -> env_ambient_profile(id).

// Uninitialized global registry: built lazily on first lookup (0 opcodes in global init).
var/global/list/env_ambient_profiles

/datum/env_ambient_profile
	var/id = null
	var/pressure_kpa = ENV_ONE_ATM_KPA
	var/o2_frac = 0.21
	var/n2_frac = 0.79
	var/co2_frac = 0
	var/toxic_frac = 0
	var/temp_k = ENV_T20C
	var/is_liquid = FALSE
	var/hydrostatic_kpa = 0
	var/water_depth_m = 0
	var/orbital_rad_exposure = 1.0
	var/atmo_rad_shield = 0
	var/mag_rad_shield = 0
	var/gravity_g = 1.0

/datum/env_ambient_profile/proc/o2_kpa()
	return is_liquid ? 0 : pressure_kpa * o2_frac

/datum/env_ambient_profile/proc/n2_kpa()
	return is_liquid ? 0 : pressure_kpa * n2_frac

/datum/env_ambient_profile/proc/co2_kpa()
	return is_liquid ? 0 : pressure_kpa * co2_frac

/datum/env_ambient_profile/proc/toxic_kpa()
	return is_liquid ? 0 : pressure_kpa * toxic_frac

/// Helper to construct a single immutable ambient profile datum.
/proc/_env_make_ambient_profile(id, pressure_kpa, o2_frac, n2_frac, co2_frac, toxic_frac, temp_k, is_liquid, hydrostatic_kpa, water_depth_m, orbital_rad_exposure, atmo_rad_shield, mag_rad_shield, gravity_g)
	var/datum/env_ambient_profile/P = new
	P.id = id
	P.pressure_kpa = pressure_kpa
	P.o2_frac = o2_frac
	P.n2_frac = n2_frac
	P.co2_frac = co2_frac
	P.toxic_frac = toxic_frac
	P.temp_k = clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
	P.is_liquid = is_liquid ? TRUE : FALSE
	P.hydrostatic_kpa = hydrostatic_kpa
	P.water_depth_m = water_depth_m
	P.orbital_rad_exposure = orbital_rad_exposure
	P.atmo_rad_shield = clamp(atmo_rad_shield, 0, 1)
	P.mag_rad_shield = clamp(mag_rad_shield, 0, 1)
	P.gravity_g = max(0, gravity_g)
	return P

/// Lazily populates the 10 built-in ambient environment singletons.
/proc/_env_init_ambient_profiles()
	env_ambient_profiles = list(
		ENV_AMBIENT_EARTH = _env_make_ambient_profile(
			ENV_AMBIENT_EARTH, ENV_ONE_ATM_KPA, 0.21, 0.79, 0, 0, ENV_T20C,
			FALSE, 0, 0, 1.0, 0.75, 0.85, 1.0
		),
		ENV_AMBIENT_ORBIT_VACUUM = _env_make_ambient_profile(
			ENV_AMBIENT_ORBIT_VACUUM, 0, 0, 0, 0, 0, ENV_TCMB,
			FALSE, 0, 0, 1.0, 0, 0, 0
		),
		ENV_AMBIENT_LUNAR_VACUUM = _env_make_ambient_profile(
			ENV_AMBIENT_LUNAR_VACUUM, 0, 0, 0, 0, 0, 173,
			FALSE, 0, 0, 1.0, 0, 0.05, 0.16
		),
		ENV_AMBIENT_MARS_THIN = _env_make_ambient_profile(
			ENV_AMBIENT_MARS_THIN, 0.65, 0, 0.04, 0.96, 0, 213,
			FALSE, 0, 0, 0.6, 0.05, 0.05, 0.38
		),
		ENV_AMBIENT_TOXIC_PLANET = _env_make_ambient_profile(
			ENV_AMBIENT_TOXIC_PLANET, 140, 0.10, 0.50, 0.25, 0.15, 320,
			FALSE, 0, 0, 0.9, 0.80, 0.60, 1.15
		),
		ENV_AMBIENT_CRYO_PLANET = _env_make_ambient_profile(
			ENV_AMBIENT_CRYO_PLANET, 85, 0, 0.98, 0.02, 0, 110,
			FALSE, 0, 0, 0.35, 0.60, 0.40, 0.85
		),
		ENV_AMBIENT_OCEAN_SHELF = _env_make_ambient_profile(
			ENV_AMBIENT_OCEAN_SHELF, 300, 0, 0, 0, 0, 287,
			TRUE, 300, 30, 1.0, 0.75, 0.85, 1.0
		),
		ENV_AMBIENT_OCEAN_OPEN = _env_make_ambient_profile(
			ENV_AMBIENT_OCEAN_OPEN, 1000, 0, 0, 0, 0, 281,
			TRUE, 1000, 100, 1.0, 0.75, 0.85, 1.0
		),
		ENV_AMBIENT_OCEAN_DEEP = _env_make_ambient_profile(
			ENV_AMBIENT_OCEAN_DEEP, 3000, 0, 0, 0, 0, 277,
			TRUE, 3000, 300, 1.0, 0.75, 0.85, 1.0
		),
		ENV_AMBIENT_OCEAN_ABYSS = _env_make_ambient_profile(
			ENV_AMBIENT_OCEAN_ABYSS, 6000, 0, 0, 0, 0, 275,
			TRUE, 6000, 1000, 1.0, 0.75, 0.85, 1.0
		),
	)

/// Returns the immutable /datum/env_ambient_profile singleton for id, or null if unknown.
/proc/env_ambient_profile(id)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_ambient_profile // checked by DreamChecker; nothing at compile time
#endif
	if (istype(id, /datum/env_ambient_profile))
		return id
	if (!istext(id))
		return null
	if (!env_ambient_profiles)
		_env_init_ambient_profiles()
	return env_ambient_profiles[id]

/// Registers or replaces an ambient profile in the lazy registry (for game-defined custom environments).
/proc/env_register_ambient_profile(datum/env_ambient_profile/P)
	if (!istype(P) || !istext(P.id))
		return FALSE
	if (!env_ambient_profiles)
		_env_init_ambient_profiles()
	env_ambient_profiles[P.id] = P
	return TRUE
