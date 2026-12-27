// Underwater hydrostatics, hull structural crush checks, water ingress/draining,
// and Boyle's-law air-pocket compression helpers.

/// Pure hydrostatic pressure formula P = P0 + rho * g * depth (returned in kPa).
/proc/env_depth_hydrostatic_kpa(depth_m, surface_kpa = ENV_ONE_ATM_KPA, gravity_g = 1.0, water_density = ENV_SEAWATER_DENSITY)
	var/p0 = isnum(surface_kpa) ? max(0, surface_kpa) : ENV_ONE_ATM_KPA
	var/d = isnum(depth_m) ? max(0, depth_m) : 0
	var/g = isnum(gravity_g) ? max(0, gravity_g) : 1.0
	var/rho = isnum(water_density) ? max(0, water_density) : ENV_SEAWATER_DENSITY
	return p0 + (rho * ENV_STD_GRAVITY * g * d) / 1000

/// Pure liquid column pressure head rho * g * height (returned in kPa).
/proc/env_water_column_kpa(height_m, gravity_g = 1.0, water_density = ENV_SEAWATER_DENSITY)
	var/h = isnum(height_m) ? max(0, height_m) : 0
	var/g = isnum(gravity_g) ? max(0, gravity_g) : 1.0
	var/rho = isnum(water_density) ? max(0, water_density) : ENV_SEAWATER_DENSITY
	return (rho * ENV_STD_GRAVITY * g * h) / 1000

/// Returns external hydrostatic depth pressure in kPa at (T, storey), or 0 when not submerged
/// in a liquid ambient profile. Adjusts for multi-storey depth offset (negative storey = deeper).
/proc/env_hydrostatic_kpa(turf/T, storey = 0)
	if (!isturf(T))
		return 0
	var/s = isnum(storey) ? clamp(round(storey), ENV_STOREY_MIN, ENV_STOREY_MAX) : 0
	var/datum/env_ambient_profile/P = env_profile_at(T, s)
	if (!P || (!P.is_liquid && P.hydrostatic_kpa <= 0))
		return 0
	var/base_kpa = P.hydrostatic_kpa > 0 ? P.hydrostatic_kpa : env_depth_hydrostatic_kpa(P.water_depth_m, ENV_ONE_ATM_KPA, P.gravity_g)
#ifdef CORE_HAS_ENV_OCEAN
	if (env_ocean_grid_for(T.z, FALSE))
		var/surge_m = max(0, env_ocean_surge_at(T))
		if (surge_m > 0)
			base_kpa += env_water_column_kpa(surge_m, P.gravity_g)
#endif
	if (!s)
		return base_kpa
	var/delta_m = -s * ENV_STOREY_HEIGHT_M
	var/offset_kpa = (ENV_SEAWATER_DENSITY * ENV_STD_GRAVITY * max(0, P.gravity_g) * delta_m) / 1000
	return max(ENV_ONE_ATM_KPA, base_kpa + offset_kpa)

/// Returns the internal hydrostatic backpressure at the floor of Z: P_air + rho * g * h_water (kPa).
/proc/env_zone_internal_hydrostatic_kpa(datum/env_zone/Z)
	if (!istype(Z) || QDELETED(Z))
		return 0
	var/grav = 1.0
	if (istext(Z.ambient_profile_id))
		var/datum/env_ambient_profile/P = env_ambient_profile(Z.ambient_profile_id)
		if (P)
			grav = max(0, P.gravity_g)
	return Z.pressure_kpa() + env_water_column_kpa(Z.water_fill() * ENV_STOREY_HEIGHT_M, grav)

/// Computes the equilibrium water fill fraction (0..1) where Z's compressed air pocket plus
/// internal water column head balances external hydrostatic pressure ext_hydro_kpa.
/proc/env_underwater_equilibrium_fill(datum/env_zone/Z, ext_hydro_kpa, gravity_g = 1.0)
	if (!istype(Z) || QDELETED(Z) || Z.tile_count <= 0)
		return 0
	if (!isnum(ext_hydro_kpa) || ext_hydro_kpa <= 0)
		return 0
	var/n = Z.total_moles()
	if (n <= 0)
		return 1
	var/E = (n * ENV_R_IDEAL_GAS * clamp(Z.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)) / ENV_LITERS_PER_M3
	var/total_vol = Z.tile_count * ENV_TILE_VOLUME_M3
	// First-pass air-only Boyle equilibrium, refined once with resulting water column head.
	var/v_air_0 = E / max(0.01, ext_hydro_kpa)
	var/fill_0 = clamp(1 - (v_air_0 / total_vol), 0, 1)
	var/head_kpa = env_water_column_kpa(fill_0 * ENV_STOREY_HEIGHT_M, gravity_g)
	var/p_air_target = max(0.01, ext_hydro_kpa - head_kpa)
	var/v_air_eq = max(ENV_MIN_AIR_VOL_M3, E / p_air_target)
	return clamp(1 - (v_air_eq / total_vol), 0, 1)

/// Floods water into Z under external hydrostatic pressure ext_hydro_kpa without overshooting
/// Boyle's-law air-pocket pressure equilibrium. Returns tile volumes of water added.
/proc/env_underwater_flood_zone(datum/env_zone/Z, ext_hydro_kpa, conductance = 1.0, dt = 1, water_temp_k = 281, gravity_g = 1.0)
	if (!istype(Z) || QDELETED(Z) || Z.tile_count <= 0)
		return 0
	if (!isnum(ext_hydro_kpa) || ext_hydro_kpa <= 0 || !isnum(conductance) || conductance <= 0 || !isnum(dt) || dt <= 0)
		return 0
	var/int_hydro = Z.pressure_kpa() + env_water_column_kpa(Z.water_fill() * ENV_STOREY_HEIGHT_M, gravity_g)
	var/dP_hyd = ext_hydro_kpa - int_hydro
	if (dP_hyd <= ENV_EPSILON_KPA)
		return 0
	var/eq_fill = env_underwater_equilibrium_fill(Z, ext_hydro_kpa, gravity_g)
	var/eq_tiles = eq_fill * Z.tile_count
	var/max_inflow = max(0, eq_tiles - Z.water_tiles)
	if (max_inflow <= 0)
		return 0
	var/dw_raw = conductance * ENV_LIQUID_CONDUCTANCE_COEFF * sqrt(dP_hyd) * dt
	var/dw = min(dw_raw, max_inflow)
	if (dw <= 0)
		return 0
	return Z.add_water(dw, water_temp_k)

/// Drains up to max_tiles of water from Z, optionally respecting pump head vs exterior backpressure.
/// Returns tile volumes of water removed.
/proc/env_underwater_drain_zone(datum/env_zone/Z, max_tiles, backpressure_kpa = 0, pump_head_kpa = 0)
	if (!istype(Z) || QDELETED(Z) || Z.water_tiles <= 0 || !isnum(max_tiles) || max_tiles <= 0)
		return 0
	var/eff_tiles = max_tiles
	if (isnum(pump_head_kpa) && pump_head_kpa > 0 && isnum(backpressure_kpa) && backpressure_kpa > 0)
		var/available_head = Z.pressure_kpa() + pump_head_kpa
		if (available_head < backpressure_kpa)
			return 0
		var/margin = clamp((available_head - backpressure_kpa) / max(1, pump_head_kpa), 0.1, 1.0)
		eff_tiles = max_tiles * margin
	return Z.remove_water(eff_tiles)

/// Evaluates hull structural pressure stress on a submerged zone Z.
/// When external hydrostatic pressure exceeds Z.hull_rating_kpa, creates or updates a proportional
/// structural leak portal (ENV_PORTAL_BREACH | ENV_PORTAL_LIQUID). Returns TRUE while stressed.
/proc/env_underwater_check_hull_stress(datum/env_zone/Z)
	if (!istype(Z) || QDELETED(Z))
		return FALSE
	var/datum/env_ambient_profile/P = istext(Z.ambient_profile_id) ? env_ambient_profile(Z.ambient_profile_id) : null
	var/turf/sample_t = null
	if (length(Z.cells))
		sample_t = Z.cells[1]
		if (!P)
			P = env_profile_at(sample_t, Z.min_storey)
	if (!P || !P.is_liquid)
		if (Z.hull_leak_portal && !QDELETED(Z.hull_leak_portal))
			qdel(Z.hull_leak_portal)
			Z.hull_leak_portal = null
		return FALSE

	var/ext_kpa = sample_t ? env_hydrostatic_kpa(sample_t, Z.min_storey) : (P.hydrostatic_kpa > 0 ? P.hydrostatic_kpa : P.pressure_kpa)
	var/rating = max(0, Z.hull_rating_kpa)
	var/excess_kpa = ext_kpa - rating
	if (excess_kpa > ENV_EPSILON_KPA)
		var/leak_cond = clamp((excess_kpa / max(100, rating)) * 0.15, 0.02, 1.0)
		if (!Z.hull_leak_portal || QDELETED(Z.hull_leak_portal))
			var/pflags = ENV_PORTAL_OPEN | ENV_PORTAL_BREACH | ENV_PORTAL_LIQUID
			Z.hull_leak_portal = new /datum/env_portal(Z, null, P, sample_t, Z.min_storey, pflags, leak_cond)
			Z.sealed = FALSE
		else
			Z.hull_leak_portal.conductance = leak_cond
			Z.hull_leak_portal.ambient_profile = P
			Z.hull_leak_portal.flags |= (ENV_PORTAL_OPEN | ENV_PORTAL_BREACH | ENV_PORTAL_LIQUID)
		return TRUE

	if (Z.hull_leak_portal && !QDELETED(Z.hull_leak_portal))
		qdel(Z.hull_leak_portal)
		Z.hull_leak_portal = null
		var/has_other_breach = FALSE
		if (Z.portals)
			for (var/datum/env_portal/EP in Z.portals)
				if (!QDELETED(EP) && (EP.flags & ENV_PORTAL_BREACH) && (EP.flags & ENV_PORTAL_OPEN))
					has_other_breach = TRUE
					break
		if (!has_other_breach)
			Z.sealed = TRUE
	return FALSE
