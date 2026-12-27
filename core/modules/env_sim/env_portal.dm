// Portal conductance solver (/datum/env_portal): unconditionally stable gas, thermal and
// hydrostatic liquid equalization for zone <-> zone and zone <-> ambient exterior edges,
// plus bounded breach pull (capped at ENV_MAX_PULL_ATOMS per portal tick).

#define ENV_BREACH_PULL_RADIUS 2
#define ENV_BREACH_PULL_INSPECT_CAP (ENV_MAX_PULL_ATOMS * 4)

/datum/env_portal
	var/datum/env_zone/zone_a = null
	var/datum/env_zone/zone_b = null
	var/datum/env_ambient_profile/ambient_profile = null
	var/conductance = 1.0
	var/turf/portal_turf = null
	var/storey = 0
	var/flags = ENV_PORTAL_OPEN
	var/last_delta_kpa = 0

/datum/env_portal/New(datum/env_zone/za = null, datum/env_zone/zb = null, datum/env_ambient_profile/ext = null, turf/pt = null, s = 0, f = ENV_PORTAL_OPEN, cond = 1.0)
	..()
	zone_a = za
	zone_b = zb
	ambient_profile = ext
	portal_turf = pt
	storey = isnum(s) ? clamp(round(s), ENV_STOREY_MIN, ENV_STOREY_MAX) : 0
	flags = isnum(f) ? f : ENV_PORTAL_OPEN
	conductance = isnum(cond) ? max(0, cond) : 1.0
	if (istype(zone_a) && !QDELETED(zone_a))
		LAZYADD(zone_a.portals, src)
		if (flags & ENV_PORTAL_OPEN)
			zone_a.wake()
	if (istype(zone_b) && !QDELETED(zone_b) && zone_b != zone_a)
		LAZYADD(zone_b.portals, src)
		if (flags & ENV_PORTAL_OPEN)
			zone_b.wake()

/datum/env_portal/Destroy(force = FALSE)
	if (istype(zone_a))
		LAZYREMOVE(zone_a.portals, src)
		if (zone_a.hull_leak_portal == src)
			zone_a.hull_leak_portal = null
	if (istype(zone_b))
		LAZYREMOVE(zone_b.portals, src)
	zone_a = null
	zone_b = null
	ambient_profile = null
	portal_turf = null
	return ..()

/// Steps flux across this portal over dt seconds.
/// Returns TRUE if any meaningful gas, thermal, water or breach-pull work occurred.
/datum/env_portal/proc/step_flux(dt = 1)
	if (!(flags & ENV_PORTAL_OPEN) || conductance <= 0 || !isnum(dt) || dt <= 0)
		last_delta_kpa = 0
		return FALSE
	if (!istype(zone_a) || QDELETED(zone_a))
		last_delta_kpa = 0
		return FALSE
	if (istype(zone_b) && !QDELETED(zone_b))
		if (zone_a == zone_b)
			last_delta_kpa = 0
			return FALSE
		return _step_zone_to_zone(dt)
	if (istype(ambient_profile))
		return _step_zone_to_ambient(dt)
	last_delta_kpa = 0
	return FALSE

/// Strictly mass- and energy-conserving equalization between zone_a and zone_b.
/datum/env_portal/proc/_step_zone_to_zone(dt)
	var/moved_any = FALSE
	var/Pa = zone_a.pressure_kpa()
	var/Pb = zone_b.pressure_kpa()
	var/dP = Pa - Pb
	last_delta_kpa = dP

	if (abs(dP) > ENV_EPSILON_KPA)
		var/Va = zone_a.air_volume_m3()
		var/Vb = zone_b.air_volume_m3()
		var/datum/env_zone/donor = dP > 0 ? zone_a : zone_b
		var/datum/env_zone/receiver = dP > 0 ? zone_b : zone_a
		var/T_donor = clamp(donor.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
		var/abs_dP = abs(dP)
		// Exact analytical equilibrium transfer (no overshoot regardless of dt or conductance).
		var/dn_eq = (abs_dP * Va * Vb * ENV_LITERS_PER_M3) / (ENV_R_IDEAL_GAS * T_donor * (Va + Vb))
		var/dn_raw = conductance * ENV_GAS_CONDUCTANCE_COEFF * abs_dP * dt
		var/dn = min(dn_raw, dn_eq, donor.total_moles())
		if (dn > 0)
			var/list/moved = donor.remove_gas(dn)
			receiver.add_gas(moved[1], moved[2], moved[3], moved[4], moved[5])
			moved_any = TRUE

	// Conductive thermal equalization conserving na*Ta + nb*Tb.
	var/na = zone_a.total_moles()
	var/nb = zone_b.total_moles()
	if (na > 0 && nb > 0)
		var/Ta = clamp(zone_a.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
		var/Tb = clamp(zone_b.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
		if (abs(Ta - Tb) > ENV_EPSILON_K)
			var/T_eq = (na * Ta + nb * Tb) / (na + nb)
			var/alpha = clamp(conductance * ENV_THERMAL_CONDUCTANCE_COEFF * dt, 0, 0.5)
			var/dE = na * (Ta - T_eq) * alpha
			zone_a.temp_k = clamp(Ta - dE / na, ENV_TCMB, ENV_MAX_TEMP_K)
			zone_b.temp_k = clamp(Tb + dE / nb, ENV_TCMB, ENV_MAX_TEMP_K)
			zone_a.wake()
			zone_b.wake()
			moved_any = TRUE

	// Liquid water equalization (vertical drop or horizontal level matching).
	if (zone_a.water_tiles > 0 || zone_b.water_tiles > 0)
		if (flags & ENV_PORTAL_VERTICAL)
			var/datum/env_zone/upper = zone_a
			var/datum/env_zone/lower = zone_b
			if (zone_b.min_storey > zone_a.min_storey)
				upper = zone_b
				lower = zone_a
			var/free_lower = max(0, lower.tile_count - lower.water_tiles)
			if (upper.water_tiles > ENV_EPSILON_WATER && free_lower > ENV_EPSILON_WATER)
				var/dw_drop = min(upper.water_tiles, free_lower, conductance * 0.5 * dt)
				if (dw_drop > 0)
					var/wt = upper.water_temp_k
					var/rem = upper.remove_water(dw_drop)
					lower.add_water(rem, wt)
					moved_any = TRUE
		else if (zone_a.tile_count > 0 && zone_b.tile_count > 0)
			var/fa = zone_a.water_fill()
			var/fb = zone_b.water_fill()
			if (abs(fa - fb) > ENV_EPSILON_WATER)
				var/total_tiles = zone_a.tile_count + zone_b.tile_count
				var/fill_eq = (zone_a.water_tiles + zone_b.water_tiles) / total_tiles
				var/target_a = fill_eq * zone_a.tile_count
				var/dw_eq = zone_a.water_tiles - target_a
				var/alpha_w = clamp(conductance * 0.25 * dt, 0, 0.5)
				var/dw = dw_eq * alpha_w
				if (dw > 0)
					var/wt_a = zone_a.water_temp_k
					var/rem_a = zone_a.remove_water(dw)
					if (rem_a > 0)
						zone_b.add_water(rem_a, wt_a)
						moved_any = TRUE
				else if (dw < 0)
					var/wt_b = zone_b.water_temp_k
					var/rem_b = zone_b.remove_water(-dw)
					if (rem_b > 0)
						zone_a.add_water(rem_b, wt_b)
						moved_any = TRUE

	if ((flags & ENV_PORTAL_BREACH) && abs(last_delta_kpa) >= ENV_BREACH_PULL_KPA)
		if (_run_breach_pull())
			moved_any = TRUE

	return moved_any

/// Flux equalization between zone_a and an infinite exterior ambient_profile reservoir.
/datum/env_portal/proc/_step_zone_to_ambient(dt)
	var/moved_any = FALSE

	// Underwater liquid exterior: hydrostatic water ingress/egress + air-pocket compression.
	if (ambient_profile.is_liquid || (flags & ENV_PORTAL_LIQUID))
		var/ext_hydro = isturf(portal_turf) ? env_hydrostatic_kpa(portal_turf, storey) : ambient_profile.hydrostatic_kpa
		if (ext_hydro <= 0)
			ext_hydro = ambient_profile.hydrostatic_kpa > 0 ? ambient_profile.hydrostatic_kpa : ambient_profile.pressure_kpa
		var/grav = max(0, ambient_profile.gravity_g)
		var/int_hydro = zone_a.pressure_kpa() + env_water_column_kpa(zone_a.water_fill() * ENV_STOREY_HEIGHT_M, grav)
		var/dP_hyd = ext_hydro - int_hydro
		// Sign convention: positive last_delta_kpa means interior > exterior.
		last_delta_kpa = -dP_hyd

		if (dP_hyd > ENV_EPSILON_KPA)
			var/flooded = env_underwater_flood_zone(zone_a, ext_hydro, conductance, dt, ambient_profile.temp_k, grav)
			if (flooded > 0)
				moved_any = TRUE
		else if (dP_hyd < -ENV_EPSILON_KPA)
			if (zone_a.water_tiles > ENV_EPSILON_WATER)
				var/dw_raw = conductance * ENV_LIQUID_CONDUCTANCE_COEFF * sqrt(-dP_hyd) * dt
				var/drained = zone_a.remove_water(min(dw_raw, zone_a.water_tiles))
				if (drained > 0)
					moved_any = TRUE
			else if (zone_a.pressure_kpa() > ext_hydro + ENV_EPSILON_KPA)
				var/excess_p = zone_a.pressure_kpa() - ext_hydro
				var/Va_l = zone_a.air_volume_m3()
				var/Ta_l = clamp(zone_a.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
				var/dn_bubble_eq = (excess_p * Va_l * ENV_LITERS_PER_M3) / (ENV_R_IDEAL_GAS * Ta_l)
				var/dn_bubble = min(conductance * ENV_GAS_CONDUCTANCE_COEFF * excess_p * dt, dn_bubble_eq, zone_a.total_moles())
				if (dn_bubble > 0)
					zone_a.remove_gas(dn_bubble)
					moved_any = TRUE

		if ((flags & ENV_PORTAL_BREACH) && abs(last_delta_kpa) >= ENV_BREACH_PULL_KPA && moved_any)
			_run_breach_pull()
		return moved_any

	// Gas or vacuum exterior (Earth, Orbit Vacuum, Lunar Vacuum, Mars, Toxic, Cryo).
	var/Pa = zone_a.pressure_kpa()
	var/P_ext = max(0, ambient_profile.pressure_kpa)
	var/Ta = clamp(zone_a.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
	var/T_ext = clamp(ambient_profile.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
#ifdef CORE_HAS_ENV_WEATHER
	if (isturf(portal_turf) && !ambient_profile.is_liquid && ambient_profile.pressure_kpa > 0 && SSenv_weather && !QDELETED(SSenv_weather) && SSenv_weather.has_grid(portal_turf.z) && core_hooks().env_weather_enabled(portal_turf.z))
		var/w_temp_c = env_weather_temp_c_at(portal_turf)
		if (isnum(w_temp_c))
			T_ext = clamp(w_temp_c + 273.15, ENV_TCMB, ENV_MAX_TEMP_K)
		var/w_p_kpa = env_weather_pressure_kpa_at(portal_turf)
		if (isnum(w_p_kpa) && w_p_kpa > 0)
			P_ext = w_p_kpa
#endif
	var/Va = zone_a.air_volume_m3()
	var/dP = Pa - P_ext
	last_delta_kpa = dP

	if (dP > ENV_EPSILON_KPA)
		var/dn_eq = (dP * Va * ENV_LITERS_PER_M3) / (ENV_R_IDEAL_GAS * Ta)
		var/dn_raw = conductance * ENV_GAS_CONDUCTANCE_COEFF * dP * dt
		var/dn = min(dn_raw, dn_eq, zone_a.total_moles())
		if (dn > 0)
			zone_a.remove_gas(dn)
			moved_any = TRUE
	else if (dP < -ENV_EPSILON_KPA && P_ext > 0)
		var/abs_dP = -dP
		var/dn_eq_in = (abs_dP * Va * ENV_LITERS_PER_M3) / (ENV_R_IDEAL_GAS * T_ext)
		var/dn_raw_in = conductance * ENV_GAS_CONDUCTANCE_COEFF * abs_dP * dt
		var/dn_in = min(dn_raw_in, dn_eq_in)
		if (dn_in > 0)
			zone_a.add_gas(
				dn_in * ambient_profile.o2_frac,
				dn_in * ambient_profile.n2_frac,
				dn_in * ambient_profile.co2_frac,
				dn_in * ambient_profile.toxic_frac,
				T_ext,
			)
			moved_any = TRUE

	// Conductive thermal equalization with non-vacuum exterior atmosphere.
	if (P_ext > 0 && zone_a.total_moles() > 0 && abs(zone_a.temp_k - T_ext) > ENV_EPSILON_K)
		var/alpha = clamp(conductance * ENV_THERMAL_CONDUCTANCE_COEFF * dt, 0, 0.5)
		var/next_t = clamp(zone_a.temp_k + (T_ext - zone_a.temp_k) * alpha, ENV_TCMB, ENV_MAX_TEMP_K)
		if (abs(next_t - zone_a.temp_k) > 1e-4)
			zone_a.temp_k = next_t
			zone_a.wake()
			moved_any = TRUE

	// Standing water inside a breached room drains out into dry exterior or space.
	if (zone_a.water_tiles > ENV_EPSILON_WATER)
		var/dw_drain = min(zone_a.water_tiles, conductance * 0.25 * dt)
		if (dw_drain > 0)
			zone_a.remove_water(dw_drain)
			moved_any = TRUE

	if ((flags & ENV_PORTAL_BREACH) && abs(last_delta_kpa) >= ENV_BREACH_PULL_KPA)
		if (_run_breach_pull())
			moved_any = TRUE

	return moved_any

/// Bounded breach suction/inrush: pulls at most ENV_MAX_PULL_ATOMS movables within
/// ENV_BREACH_PULL_RADIUS tiles of portal_turf on matching storey via core_hooks().env_atom_breach_pull().
/datum/env_portal/proc/_run_breach_pull()
	if (!isturf(portal_turf))
		return FALSE
	var/abs_dp = abs(last_delta_kpa)
	if (abs_dp < ENV_BREACH_PULL_KPA)
		return FALSE
	var/x1 = max(1, portal_turf.x - ENV_BREACH_PULL_RADIUS)
	var/y1 = max(1, portal_turf.y - ENV_BREACH_PULL_RADIUS)
	var/x2 = min(world.maxx, portal_turf.x + ENV_BREACH_PULL_RADIUS)
	var/y2 = min(world.maxy, portal_turf.y + ENV_BREACH_PULL_RADIUS)
	var/turf/sw = locate(x1, y1, portal_turf.z)
	var/turf/ne = locate(x2, y2, portal_turf.z)
	if (!sw || !ne)
		return FALSE

	// Determine donor zone for membership filtering (skipped on synthetic cell-less zones).
	var/datum/env_zone/pull_zone = zone_a
	var/push_inward = FALSE
	if (last_delta_kpa < 0)
		if (istype(zone_b) && !QDELETED(zone_b))
			pull_zone = zone_b
		else
			push_inward = TRUE
	var/filter_cells = istype(pull_zone) && length(pull_zone.cells)

	var/datum/core_hooks/hooks = core_hooks()
	var/pulled = 0
	var/checked = 0
	for (var/turf/T in block(sw, ne))
		if (T == portal_turf)
			continue
		if (filter_cells && !pull_zone.has_cell(T, storey))
			continue
		var/turf/toward = portal_turf
		if (push_inward)
			var/in_dir = get_dir(portal_turf, T)
			var/turf/in_step = in_dir ? get_step(T, in_dir) : null
			if (in_step)
				toward = in_step
		for (var/atom/movable/AM in storey_contents_at(T, storey))
			if (QDELETED(AM))
				continue
			checked++
			if (hooks.env_atom_breach_pull(AM, toward, abs_dp))
				pulled++
			if (pulled >= ENV_MAX_PULL_ATOMS || checked >= ENV_BREACH_PULL_INSPECT_CAP)
				return pulled > 0
	return pulled > 0

#undef ENV_BREACH_PULL_RADIUS
#undef ENV_BREACH_PULL_INSPECT_CAP
