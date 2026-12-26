// Radiation profiles: orbital/planetary magnetosphere, atmospheric attenuation,
// base solar wind flux, and CME multiplier presets (created lazily on first use).

/datum/env_rad_profile
	var/id = null
	// Base solar wind dose rate during ENV_SOLAR_CALM before attenuation.
	var/base_solar_flux = 1.0
	// Exposure multiplier for orbital/planetary geometry (0 = fully shadowed, 1 = full exposure).
	var/orbital_exposure = 1.0
	// Magnetosphere shielding fraction (0..1).
	var/mag_shield = 0.0
	// Atmospheric column shielding fraction (0..1).
	var/atmo_shield = 0.0
	// Optional active magnetosphere boost (0..1) from station/planetary generators.
	var/mag_shield_bonus = 0.0
	// Additional multiplier applied during ENV_SOLAR_CME_STORM.
	var/cme_multiplier = 1.0

/datum/env_rad_profile/New(id = null, base_solar_flux = 1.0, orbital_exposure = 1.0, mag_shield = 0.0, atmo_shield = 0.0, cme_multiplier = 1.0)
	..()
	if (!isnull(id))
		src.id = id
	src.base_solar_flux = base_solar_flux
	src.orbital_exposure = orbital_exposure
	src.mag_shield = mag_shield
	src.atmo_shield = atmo_shield
	src.cme_multiplier = cme_multiplier

/// Effective magnetosphere shielding fraction clamped to [0, 1].
/datum/env_rad_profile/proc/effective_mag_shield(extra_bonus = 0)
	return clamp(mag_shield + mag_shield_bonus + extra_bonus, 0, 1)

/// Effective atmospheric shielding fraction clamped to [0, 1].
/datum/env_rad_profile/proc/effective_atmo_shield()
	return clamp(atmo_shield, 0, 1)

/// Unshielded-by-structure transmission multiplier: orbital_exposure * (1 - mag) * (1 - atmo).
/datum/env_rad_profile/proc/transmission_factor(extra_mag_bonus = 0)
	return max(0, orbital_exposure) * (1 - effective_mag_shield(extra_mag_bonus)) * (1 - effective_atmo_shield())

/// Incoming solar dose rate before local roof/hull/water shielding for a given solar state and state multiplier.
/datum/env_rad_profile/proc/solar_rate_unshielded(solar_state, state_multiplier = 1.0, extra_mag_bonus = 0)
	var/mult = max(0, state_multiplier)
	if (solar_state == ENV_SOLAR_CME_STORM)
		mult *= max(0, cme_multiplier)
	return max(0, base_solar_flux) * mult * transmission_factor(extra_mag_bonus)

// Lazy registries: uninitialized globals add zero opcodes to BYOND's global initialiser.
var/global/list/_env_rad_profiles
var/global/list/_env_rad_ambient_cache

/proc/_env_rad_init_profiles()
	_env_rad_profiles = list()
	var/datum/env_rad_profile/earth = new("earth", 1.0, 1.0, 0.85, 0.95, 1.0)
	var/datum/env_rad_profile/orbit = new("orbit_vacuum", 1.0, 1.0, 0.0, 0.0, 1.5)
	var/datum/env_rad_profile/lunar = new("lunar_vacuum", 1.0, 1.0, 0.0, 0.0, 1.5)
	var/datum/env_rad_profile/mars = new("mars_thin", 0.6, 0.7, 0.05, 0.15, 1.2)
	var/datum/env_rad_profile/toxic = new("toxic_planet", 1.0, 0.8, 0.5, 0.9, 1.0)
	var/datum/env_rad_profile/cryo = new("cryo_planet", 0.5, 0.6, 0.4, 0.8, 1.0)
	var/datum/env_rad_profile/ocean = new("ocean", 1.0, 1.0, 0.85, 0.95, 1.0)

	_env_rad_profiles["earth"] = earth
	_env_rad_profiles["orbit_vacuum"] = orbit
	_env_rad_profiles["lunar_vacuum"] = lunar
	_env_rad_profiles["mars_thin"] = mars
	_env_rad_profiles["toxic_planet"] = toxic
	_env_rad_profiles["cryo_planet"] = cryo
	_env_rad_profiles["ocean_shelf"] = ocean
	_env_rad_profiles["ocean_open"] = ocean
	_env_rad_profiles["ocean_deep"] = ocean
	_env_rad_profiles["ocean_abyss"] = ocean

#ifdef CORE_HAS_ENV_ATMOS
	_env_rad_profiles[ENV_AMBIENT_EARTH] = earth
	_env_rad_profiles[ENV_AMBIENT_ORBIT_VACUUM] = orbit
	_env_rad_profiles[ENV_AMBIENT_LUNAR_VACUUM] = lunar
	_env_rad_profiles[ENV_AMBIENT_MARS_THIN] = mars
	_env_rad_profiles[ENV_AMBIENT_TOXIC_PLANET] = toxic
	_env_rad_profiles[ENV_AMBIENT_CRYO_PLANET] = cryo
	_env_rad_profiles[ENV_AMBIENT_OCEAN_SHELF] = ocean
	_env_rad_profiles[ENV_AMBIENT_OCEAN_OPEN] = ocean
	_env_rad_profiles[ENV_AMBIENT_OCEAN_DEEP] = ocean
	_env_rad_profiles[ENV_AMBIENT_OCEAN_ABYSS] = ocean
#endif

/// Returns a preset /datum/env_rad_profile by id (or returns id unchanged if already a profile), or null.
/proc/env_rad_profile(id)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_rad_profile
#endif
	if (istype(id, /datum/env_rad_profile))
		return id
	if (!istext(id) || !length(id))
		return null
	if (!_env_rad_profiles)
		_env_rad_init_profiles()
	return _env_rad_profiles[id] || _env_rad_profiles[lowertext(id)]

/// Registers or replaces a named radiation profile in the lazy registry.
/proc/env_rad_register_profile(datum/env_rad_profile/P)
	if (!istype(P) || !istext(P.id) || !length(P.id))
		return FALSE
	if (!_env_rad_profiles)
		_env_rad_init_profiles()
	_env_rad_profiles[P.id] = P
	return TRUE

#ifdef CORE_HAS_ENV_ATMOS
/// Returns a lazily cached /datum/env_rad_profile derived from an /datum/env_ambient_profile.
/proc/env_rad_profile_from_ambient(datum/env_ambient_profile/AP)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_rad_profile
#endif
	if (!istype(AP))
		return null
	if (istext(AP.id) && _env_rad_ambient_cache && _env_rad_ambient_cache[AP.id])
		return _env_rad_ambient_cache[AP.id]
	var/cme_mult = (AP.mag_rad_shield < 0.2 && AP.atmo_rad_shield < 0.2) ? 1.5 : 1.0
	var/datum/env_rad_profile/P = new(
		AP.id,
		1.0,
		isnum(AP.orbital_rad_exposure) ? max(0, AP.orbital_rad_exposure) : 1.0,
		isnum(AP.mag_rad_shield) ? clamp(AP.mag_rad_shield, 0, 1) : 0.0,
		isnum(AP.atmo_rad_shield) ? clamp(AP.atmo_rad_shield, 0, 1) : 0.0,
		cme_mult,
	)
	if (istext(AP.id))
		LAZYSET(_env_rad_ambient_cache, AP.id, P)
	return P
#endif

/// Resolves the effective /datum/env_rad_profile at (T, storey):
/// core_hooks().env_rad_profile_at(T.z) -> ambient profile -> Earth baseline.
/proc/env_rad_resolve_profile(turf/T, storey = 0)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_rad_profile
#endif
	if (isturf(T))
		var/raw = core_hooks().env_rad_profile_at(T.z)
		if (istype(raw, /datum/env_rad_profile))
			return raw
		if (istext(raw))
			var/datum/env_rad_profile/named = env_rad_profile(raw)
			if (named)
				return named
#ifdef CORE_HAS_ENV_ATMOS
		var/datum/env_ambient_profile/AP = env_profile_at(T, storey)
		if (AP)
			return env_rad_profile_from_ambient(AP)
#endif
	return env_rad_profile("earth")
