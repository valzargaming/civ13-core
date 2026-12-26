// Pull-based localized radiation sources: z-bucketed registry with inverse-square
// falloff capped at min(radius, ENV_RAD_MAX_SOURCE_RANGE) and integer Bresenham
// barrier attenuation (zero per-tick raycasts, zero range()/oview() scans).

#define ENV_RAD_FLOOR_TRANSMISSION 0.5
#define ENV_RAD_MIN_TRANSMISSION 0.001

/datum/env_rad_source
	var/x = 0
	var/y = 0
	var/z = 0
	var/storey = 0
	// Dose rate at zero distance before attenuation.
	var/intensity = 0
	// Maximum effective radius in tiles (further capped by ENV_RAD_MAX_SOURCE_RANGE).
	var/radius = 0
	var/active = TRUE
	// Core smoothing radius r0 for inverse-square falloff I / (1 + (d / r0)^2).
	var/falloff_scale = 1
	// Internal z-bucket key while registered so Destroy()/set_pos() always clean the right bucket.
	var/tmp/_registered_z = 0

/datum/env_rad_source/New(nx = 0, ny = 0, nz = 0, nintensity = 0, nradius = 0, nstorey = 0)
	..()
	x = nx
	y = ny
	z = nz
	intensity = nintensity
	radius = nradius
	storey = nstorey

/datum/env_rad_source/Destroy(force = FALSE)
	env_rad_unregister_source(src)
	return ..()

/// Updates the source's coordinates and re-buckets cleanly if its z-level changed while registered.
/datum/env_rad_source/proc/set_pos(nx, ny, nz, nstorey = null)
	var/was_registered = _registered_z > 0
	if (was_registered && _registered_z != nz)
		env_rad_unregister_source(src)
	x = nx
	y = ny
	z = nz
	if (!isnull(nstorey))
		storey = nstorey
	if (was_registered && !_registered_z && z > 0)
		env_rad_register_source(src)

/// Convenience wrapper moving the source to turf T (and optional storey).
/datum/env_rad_source/proc/move_to(turf/T, nstorey = null)
	if (!isturf(T))
		return FALSE
	set_pos(T.x, T.y, T.z, nstorey)
	return TRUE

/// Registers S in the z-bucketed radiation source registry.
/proc/env_rad_register_source(datum/env_rad_source/S)
	if (!istype(S) || QDELETED(S) || !isnum(S.z) || S.z < 1)
		return FALSE
	if (S._registered_z && S._registered_z != S.z)
		env_rad_unregister_source(S)
	var/datum/subsystem/env_radiation/R = env_radiation_ss()
	var/zkey = "[S.z]"
	LAZYINITLIST(R.sources_by_z)
	var/list/bucket = R.sources_by_z[zkey]
	if (!bucket)
		bucket = list()
		R.sources_by_z[zkey] = bucket
	if (!(S in bucket))
		bucket += S
	S._registered_z = S.z
	return TRUE

/// Unregisters S from its z-bucket in the radiation source registry.
/proc/env_rad_unregister_source(datum/env_rad_source/S)
	if (!istype(S))
		return FALSE
	var/old_z = S._registered_z ? S._registered_z : S.z
	S._registered_z = 0
	if (!SSenv_radiation || !SSenv_radiation.sources_by_z || !old_z)
		return FALSE
	var/zkey = "[old_z]"
	var/list/bucket = SSenv_radiation.sources_by_z[zkey]
	if (!bucket)
		return FALSE
	bucket -= S
	if (!length(bucket))
		SSenv_radiation.sources_by_z -= zkey
		if (!length(SSenv_radiation.sources_by_z))
			SSenv_radiation.sources_by_z = null
	return TRUE

/// Pull-based local radiation rate at (T, storey): evaluates only active sources on T.z
/// within min(radius, ENV_RAD_MAX_SOURCE_RANGE) using inverse-square falloff and integer
/// Bresenham barrier stepping via core_hooks().env_cell_rad_wall_atten().
/proc/env_rad_local_rate_at(turf/T, storey = 0)
	if (!isturf(T) || !SSenv_radiation || !SSenv_radiation.sources_by_z)
		return 0
	var/list/bucket = SSenv_radiation.sources_by_z["[T.z]"]
	if (!length(bucket))
		return 0

	var/datum/core_hooks/hooks = core_hooks()
	var/tx = T.x
	var/ty = T.y
	var/tz = T.z
	var/total_local = 0

	for (var/datum/env_rad_source/S in bucket)
		if (QDELETED(S) || !S.active || S.intensity <= 0 || S.radius <= 0)
			continue
		var/max_r = min(S.radius, ENV_RAD_MAX_SOURCE_RANGE)
		var/dx_signed = tx - S.x
		var/dy_signed = ty - S.y
		var/ds = abs(storey - S.storey)
		if (abs(dx_signed) > max_r || abs(dy_signed) > max_r || ds > max_r)
			continue
		var/dist_sq = dx_signed * dx_signed + dy_signed * dy_signed + ds * ds
		if (dist_sq > max_r * max_r)
			continue

		var/r0 = S.falloff_scale > 0 ? S.falloff_scale : 1
		var/raw_rate = S.intensity / (1 + dist_sq / (r0 * r0))
		var/transmission = 1.0

		// Vertical floor attenuation when source and target are on different storeys.
		if (ds > 0)
			var/low_s = min(S.storey, storey)
			var/high_s = max(S.storey, storey)
			for (var/s = low_s; s < high_s; s++)
				if (hooks.storey_floor_between(T, s))
					transmission *= ENV_RAD_FLOOR_TRANSMISSION
					if (transmission <= ENV_RAD_MIN_TRANSMISSION)
						transmission = 0
						break

		// Integer Bresenham barrier walk across strictly intermediate tiles (no allocations).
		if (transmission > 0 && (S.x != tx || S.y != ty))
			var/adx = abs(dx_signed)
			var/ady = abs(dy_signed)
			var/step_x = S.x < tx ? 1 : -1
			var/step_y = S.y < ty ? 1 : -1
			var/err = adx - ady
			var/cx = S.x
			var/cy = S.y
			var/steps = 0
			while ((cx != tx || cy != ty) && steps < ENV_RAD_MAX_SOURCE_RANGE)
				var/e2 = err * 2
				if (e2 > -ady)
					err -= ady
					cx += step_x
				if (e2 < adx)
					err += adx
					cy += step_y
				steps++
				if (cx == tx && cy == ty)
					break
				var/turf/step_t = locate(cx, cy, tz)
				if (step_t)
					var/atten = clamp(hooks.env_cell_rad_wall_atten(step_t, storey), 0, 1)
					if (atten > 0)
						transmission *= (1 - atten)
						if (transmission <= ENV_RAD_MIN_TRANSMISSION)
							transmission = 0
							break

		if (transmission > 0)
			total_local += raw_rate * transmission

	return total_local

#undef ENV_RAD_FLOOR_TRANSMISSION
#undef ENV_RAD_MIN_TRANSMISSION
