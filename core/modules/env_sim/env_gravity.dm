// Environmental gravity API: zero-allocation scalar gravity resolver,
// zone and z-level override setters, and zero-G drift control.

/// Zero-allocation scalar gravity resolver (in G, clamped to [0, ENV_GRAVITY_MAX]).
/// Resolution order:
///   1. zone.gravity_override (when enclosed and set)
///   2. env_gravity_set_z override for T.z
///   3. core_hooks().env_gravity_base_at(T, storey)
///   4. ambient profile gravity_g
///   5. ENV_GRAVITY_EARTH (1.0)
/proc/env_gravity_at(atom/A, turf/T = null, storey = null)
	if (!isturf(T))
		T = isturf(A) ? A : turf_of(A)
	if (!isturf(T))
		return ENV_GRAVITY_EARTH
	var/s = isnum(storey) ? storey : ((A && !isturf(A)) ? storey_of(A) : 0)

#ifdef CORE_HAS_ENV_ATMOS
	var/datum/env_zone/Z = env_zone_at(T, s, FALSE)
	if (Z && isnum(Z.gravity_override))
		return clamp(Z.gravity_override, 0, ENV_GRAVITY_MAX)
#endif

	if (SSenv_gravity && SSenv_gravity.z_gravity)
		var/z_val = SSenv_gravity.z_gravity["[T.z]"]
		if (isnum(z_val))
			return clamp(z_val, 0, ENV_GRAVITY_MAX)

	var/base_g = core_hooks().env_gravity_base_at(T, s)
	if (isnum(base_g))
		return clamp(base_g, 0, ENV_GRAVITY_MAX)

#ifdef CORE_HAS_ENV_ATMOS
	var/datum/env_ambient_profile/AP = env_profile_at(T, s)
	if (AP && isnum(AP.gravity_g))
		return clamp(AP.gravity_g, 0, ENV_GRAVITY_MAX)
#endif

	return ENV_GRAVITY_EARTH

/// Convenience check returning TRUE when effective gravity exceeds ENV_GRAVITY_ZERO_THRESHOLD.
/proc/env_gravity_has_gravity(atom/A, turf/T = null, storey = null)
	return env_gravity_at(A, T, storey) > ENV_GRAVITY_ZERO_THRESHOLD

/// Sets or clears a z-level gravity override (null clears). Returns clamped value or null.
/proc/env_gravity_set_z(z, g)
	if (!isnum(z) || z < 1)
		return null
	return env_gravity_ss().set_z_gravity(z, g)

#ifdef CORE_HAS_ENV_ATMOS
/// Sets or clears a zone gravity override (null clears). Returns clamped value or null.
/proc/env_gravity_set_zone(datum/env_zone/Z, g)
	if (!istype(Z) || QDELETED(Z))
		return null
	if (isnull(g))
		Z.gravity_override = null
		return null
	if (!isnum(g))
		return Z.gravity_override
	var/clamped = clamp(g, 0, ENV_GRAVITY_MAX)
	Z.gravity_override = clamped
	return clamped
#else
/// Selective-include fallback when CORE_HAS_ENV_ATMOS is not compiled in.
/proc/env_gravity_set_zone(datum/Z, g)
	return null
#endif

/// Enqueues AM to drift in direction dir while in zero-G without traction.
/// Returns TRUE if drifting started, FALSE if refused (gravity present, traction held, or invalid).
/proc/env_gravity_start_drift(atom/movable/AM, dir)
	if (!istype(AM) || QDELETED(AM) || !isnum(dir) || !(dir & (NORTH | SOUTH | EAST | WEST)))
		return FALSE
	var/turf/T = isturf(AM.loc) ? AM.loc : null
	if (!T)
		return FALSE
	if (env_gravity_at(AM, T) > ENV_GRAVITY_ZERO_THRESHOLD || core_hooks().env_movable_has_traction(AM, T))
		env_gravity_stop_drift(AM)
		return FALSE
	return env_gravity_ss().start_drift(AM, dir)

/// Stops zero-G drift for AM. Returns TRUE if AM was actively drifting.
/proc/env_gravity_stop_drift(atom/movable/AM)
	if (!SSenv_gravity)
		return FALSE
	return SSenv_gravity.stop_drift(AM)
