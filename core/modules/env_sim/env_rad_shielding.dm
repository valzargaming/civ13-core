// Radiation shielding: zone-cached structural + water-column exponential attenuation
// (1 - exp(-ENV_RAD_WATER_MU * depth_m)) and O(1) tile shielding lookup.

#define ENV_RAD_EULER_E 2.718281828
#define ENV_RAD_SHIELD_SAMPLE_CAP 256
#define ENV_RAD_STOREY_HEIGHT_M 2.5

/// Exponential water-column shielding fraction: 1 - exp(-ENV_RAD_WATER_MU * depth_m), clamped to [0, 1].
/proc/env_rad_water_attenuation(depth_m)
	if (!isnum(depth_m) || depth_m <= 0)
		return 0
	if (depth_m >= 80)
		return 1
	return clamp(1 - (ENV_RAD_EULER_E ** (-ENV_RAD_WATER_MU * depth_m)), 0, 1)

/// Combines independent structural shielding (0..1) with water-column attenuation at depth_m (meters).
/proc/env_rad_combine_shield(struct_shield, depth_m = 0)
	var/s = clamp(isnum(struct_shield) ? struct_shield : 0, 0, 1)
	var/w = env_rad_water_attenuation(depth_m)
	return clamp(1 - (1 - s) * (1 - w), 0, 1)

#ifdef CORE_HAS_ENV_ATMOS
/// Computes and caches Z.rad_shield_factor on topology build/change using core_hooks().env_cell_rad_shield()
/// combined with ambient and internal water-column exponential attenuation.
/proc/env_rad_compute_zone_shield(datum/env_zone/Z)
	if (!istype(Z) || QDELETED(Z))
		return 0
	var/datum/core_hooks/hooks = core_hooks()
	var/total_struct = 0
	var/cell_count = 0
	var/turf/sample_turf = null
	var/sample_storey = 0

	var/list/cells = Z.cells
	var/n_turfs = length(cells)
	if (n_turfs)
		var/low_s = isnum(Z.min_storey) ? max(ENV_STOREY_MIN, Z.min_storey) : 0
		var/high_s = isnum(Z.max_storey) ? min(ENV_STOREY_MAX, Z.max_storey) : 0
		if (low_s > high_s)
			low_s = 0
			high_s = 0
		var/stride = n_turfs > ENV_RAD_SHIELD_SAMPLE_CAP ? max(1, round(n_turfs / (ENV_RAD_SHIELD_SAMPLE_CAP / 2))) : 1
		var/idx = 0
		var/ground_bit = ENV_STOREY_BIT(0)
		for (var/turf/T in cells)
			idx++
			if (stride > 1 && ((idx - 1) % stride))
				continue
			var/mask = cells[T]
			if (!mask)
				continue
			if (!sample_turf)
				sample_turf = T
			if (mask == ground_bit)
				total_struct += clamp(hooks.env_cell_rad_shield(T, 0), 0, 1)
				cell_count++
				continue
			var/matched = FALSE
			for (var/s = low_s; s <= high_s; s++)
				if (mask & ENV_STOREY_BIT(s))
					if (!matched && sample_turf == T)
						sample_storey = s
					matched = TRUE
					total_struct += clamp(hooks.env_cell_rad_shield(T, s), 0, 1)
					cell_count++
			if (!matched)
				for (var/s = ENV_STOREY_MIN; s <= ENV_STOREY_MAX; s++)
					if (mask & ENV_STOREY_BIT(s))
						if (sample_turf == T)
							sample_storey = s
						total_struct += clamp(hooks.env_cell_rad_shield(T, s), 0, 1)
						cell_count++

	var/avg_struct = cell_count > 0 ? (total_struct / cell_count) : 0
	var/depth_m = 0
	var/datum/env_ambient_profile/AP = null
	if (istext(Z.ambient_profile_id))
		AP = env_ambient_profile(Z.ambient_profile_id)
	if ((!AP || AP.water_depth_m <= 0) && sample_turf)
		var/datum/env_ambient_profile/loc_ap = env_profile_at(sample_turf, sample_storey)
		if (loc_ap && loc_ap.water_depth_m > 0)
			AP = loc_ap
	if (AP && isnum(AP.water_depth_m) && AP.water_depth_m > 0)
		depth_m += AP.water_depth_m
	if (isnum(Z.water_tiles) && Z.water_tiles > 0 && isnum(Z.tile_count) && Z.tile_count > 0)
		depth_m += clamp(Z.water_fill(), 0, 1) * ENV_RAD_STOREY_HEIGHT_M

	var/combined = env_rad_combine_shield(avg_struct, depth_m)
	Z.rad_shield_factor = combined
	return combined
#else
/// Selective-include fallback when CORE_HAS_ENV_ATMOS is not compiled in.
/proc/env_rad_compute_zone_shield(datum/Z)
	return 0
#endif

/// O(1) tile shielding lookup (0..1). Uses the cached zone value when enclosed, or
/// cell roof/hull + ambient water-column attenuation on exterior turfs (zero allocations).
/proc/env_rad_shield_at(turf/T, storey = 0)
	if (!isturf(T))
		return 0
#ifdef CORE_HAS_ENV_ATMOS
	var/datum/env_zone/Z = env_zone_at(T, storey, FALSE)
	if (Z)
		if (isnum(Z.rad_shield_factor))
			return clamp(Z.rad_shield_factor, 0, 1)
		return env_rad_compute_zone_shield(Z)
	var/struct_s = core_hooks().env_cell_rad_shield(T, storey)
	var/datum/env_ambient_profile/AP = env_profile_at(T, storey)
	var/depth_m = (AP && isnum(AP.water_depth_m) && AP.water_depth_m > 0) ? AP.water_depth_m : 0
	return env_rad_combine_shield(struct_s, depth_m)
#else
	return clamp(core_hooks().env_cell_rad_shield(T, storey), 0, 1)
#endif

#undef ENV_RAD_EULER_E
#undef ENV_RAD_SHIELD_SAMPLE_CAP
#undef ENV_RAD_STOREY_HEIGHT_M
