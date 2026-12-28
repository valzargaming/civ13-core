// Flat-scalar atmospheric/underwater enclosure datum (/datum/env_zone) and O(1) turf zone caches.
// Memory scales O(zones), with zero per-turf gas allocations and automatic Boyle's-law air-pocket
// compression as water_tiles fills the zone volume.

/turf
	// Ground storey (storey == 0) zone cache; null on unenclosed exteriors.
	var/tmp/datum/env_zone/env_zone = null
	// Non-ground storey zone cache ("-8".."15" -> /datum/env_zone), allocated lazily only when used.
	var/tmp/list/env_zone_storeys = null

/// O(1) turf cache read for (T, storey). Never builds a zone.
/proc/env_turf_zone_get(turf/T, storey = 0)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_zone // checked by DreamChecker; nothing at compile time
#endif
	if (!isturf(T))
		return null
	if (!storey)
		return (T.env_zone && !QDELETED(T.env_zone)) ? T.env_zone : null
	if (!T.env_zone_storeys)
		return null
	var/datum/env_zone/Z = T.env_zone_storeys["[storey]"]
	return (Z && !QDELETED(Z)) ? Z : null

/// O(1) turf cache write for (T, storey). Passing null clears the cache entry cleanly.
/proc/env_turf_zone_set(turf/T, storey, datum/env_zone/Z)
	if (!isturf(T))
		return
	if (!storey)
		T.env_zone = Z
		return
	var/key = "[storey]"
	if (Z)
		LAZYSET(T.env_zone_storeys, key, Z)
	else if (T.env_zone_storeys)
		T.env_zone_storeys -= key
		if (!length(T.env_zone_storeys))
			T.env_zone_storeys = null

/datum/env_zone
	var/id = null
	var/revision = 0
	var/z = 0
	var/min_storey = 0
	var/max_storey = 0
	var/tile_count = 0
	var/sealed = TRUE
	var/active = FALSE
	var/ambient_profile_id = null
	// Conserved gas species (moles) and gas temperature in Kelvin.
	var/mol_o2 = 0
	var/mol_n2 = 0
	var/mol_co2 = 0
	var/mol_toxic = 0
	var/temp_k = ENV_T20C
	// Liquid water volume measured in equivalent tile volumes (0..tile_count) and water temp (K).
	var/water_tiles = 0
	var/water_temp_k = ENV_T20C
	// Cached structural & environmental modifiers updated on topology build.
	var/hull_rating_kpa = 1000
	var/rad_shield_factor = 0
	var/gravity_override = null
	// Lazy collections: cells maps turf -> storey bitmask; portals & devices hold attached datums.
	var/list/cells = null
	var/list/portals = null
	var/list/devices = null
	// Transient structural over-depth hull leak portal owned by env_underwater_check_hull_stress().
	var/tmp/datum/env_portal/hull_leak_portal = null

/datum/env_zone/Destroy(force = FALSE)
	if (cells)
		for (var/turf/T in cells)
			var/mask = cells[T]
			if (!mask)
				continue
			if (mask == ENV_STOREY_BIT(0))
				if (T.env_zone == src)
					T.env_zone = null
				continue
			for (var/s = ENV_STOREY_MIN; s <= ENV_STOREY_MAX; s++)
				if (mask & ENV_STOREY_BIT(s))
					if (env_turf_zone_get(T, s) == src)
						env_turf_zone_set(T, s, null)
		cells = null
	if (portals)
		var/list/old_portals = portals.Copy()
		portals = null
		for (var/datum/env_portal/P in old_portals)
			if (!QDELETED(P))
				qdel(P)
	hull_leak_portal = null
	devices = null
	active = FALSE
	if (SSenv_atmos && !QDELETED(SSenv_atmos))
		SSenv_atmos.unregister_zone(src)
	return ..()

/// Total conserved gas moles in the zone.
/datum/env_zone/proc/total_moles()
	return max(0, mol_o2) + max(0, mol_n2) + max(0, mol_co2) + max(0, mol_toxic)

/// Available gas volume in m^3. Shrinks automatically as water_tiles rises (clamped by ENV_MIN_AIR_VOL_M3),
/// compressing trapped air pockets naturally via the ideal gas law.
/datum/env_zone/proc/air_volume_m3()
	return max(ENV_MIN_AIR_VOL_M3, max(0, tile_count - water_tiles) * ENV_TILE_VOLUME_M3)

/// Total gas pressure in kPa from ideal gas law PV = nRT (n in moles, V in liters = m^3 * 1000).
/datum/env_zone/proc/pressure_kpa()
	var/n = total_moles()
	if (n <= 0)
		return 0
	return (n * ENV_R_IDEAL_GAS * clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)) / (air_volume_m3() * ENV_LITERS_PER_M3)

/// Partial pressure of O2 in kPa.
/datum/env_zone/proc/o2_kpa()
	if (mol_o2 <= 0)
		return 0
	return (mol_o2 * ENV_R_IDEAL_GAS * clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)) / (air_volume_m3() * ENV_LITERS_PER_M3)

/// Partial pressure of N2 in kPa.
/datum/env_zone/proc/n2_kpa()
	if (mol_n2 <= 0)
		return 0
	return (mol_n2 * ENV_R_IDEAL_GAS * clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)) / (air_volume_m3() * ENV_LITERS_PER_M3)

/// Partial pressure of CO2 in kPa.
/datum/env_zone/proc/co2_kpa()
	if (mol_co2 <= 0)
		return 0
	return (mol_co2 * ENV_R_IDEAL_GAS * clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)) / (air_volume_m3() * ENV_LITERS_PER_M3)

/// Partial pressure of toxic gas in kPa.
/datum/env_zone/proc/toxic_kpa()
	if (mol_toxic <= 0)
		return 0
	return (mol_toxic * ENV_R_IDEAL_GAS * clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)) / (air_volume_m3() * ENV_LITERS_PER_M3)

/// Fractional water fill of the zone (0..1).
/datum/env_zone/proc/water_fill()
	if (tile_count <= 0)
		return 0
	return clamp(water_tiles / tile_count, 0, 1)

/// Adds gas species at gas_temp_k with strict molar and molar-weighted thermal energy conservation.
/// Returns total moles added.
/datum/env_zone/proc/add_gas(o2 = 0, n2 = 0, co2 = 0, toxic = 0, gas_temp_k = ENV_T20C)
	var/ao2 = isnum(o2) ? max(0, o2) : 0
	var/an2 = isnum(n2) ? max(0, n2) : 0
	var/aco2 = isnum(co2) ? max(0, co2) : 0
	var/atox = isnum(toxic) ? max(0, toxic) : 0
	var/added = ao2 + an2 + aco2 + atox
	if (added <= 0)
		return 0
	var/in_temp = clamp(isnum(gas_temp_k) ? gas_temp_k : temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
	var/old_moles = total_moles()
	var/new_moles = old_moles + added
	if (old_moles <= 0)
		temp_k = in_temp
	else
		var/cur_temp = clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
		temp_k = clamp((old_moles * cur_temp + added * in_temp) / new_moles, ENV_TCMB, ENV_MAX_TEMP_K)
	mol_o2 = max(0, mol_o2) + ao2
	mol_n2 = max(0, mol_n2) + an2
	mol_co2 = max(0, mol_co2) + aco2
	mol_toxic = max(0, mol_toxic) + atox
	wake()
	return added

/// Removes up to moles proportionally across all gas species.
/// Returns indexed list(o2, n2, co2, toxic, temp_k).
/datum/env_zone/proc/remove_gas(moles)
	var/cur_temp = clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
	var/total = total_moles()
	if (!isnum(moles) || moles <= 0 || total <= 0)
		return list(0, 0, 0, 0, cur_temp)
	var/frac = min(1, moles / total)
	var/ro2
	var/rn2
	var/rco2
	var/rtox
	if (frac >= 1)
		ro2 = max(0, mol_o2)
		rn2 = max(0, mol_n2)
		rco2 = max(0, mol_co2)
		rtox = max(0, mol_toxic)
		mol_o2 = 0
		mol_n2 = 0
		mol_co2 = 0
		mol_toxic = 0
	else
		ro2 = max(0, mol_o2) * frac
		rn2 = max(0, mol_n2) * frac
		rco2 = max(0, mol_co2) * frac
		rtox = max(0, mol_toxic) * frac
		mol_o2 = max(0, mol_o2 - ro2)
		mol_n2 = max(0, mol_n2 - rn2)
		mol_co2 = max(0, mol_co2 - rco2)
		mol_toxic = max(0, mol_toxic - rtox)
	wake()
	return list(ro2, rn2, rco2, rtox, cur_temp)

/// Removes up to the specified amount of each gas species independently (for scrubbers/filters).
/// Returns indexed list(o2, n2, co2, toxic, temp_k).
/datum/env_zone/proc/remove_specific_gas(o2 = 0, n2 = 0, co2 = 0, toxic = 0)
	var/cur_temp = clamp(temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
	var/ro2 = isnum(o2) ? min(max(0, o2), max(0, mol_o2)) : 0
	var/rn2 = isnum(n2) ? min(max(0, n2), max(0, mol_n2)) : 0
	var/rco2 = isnum(co2) ? min(max(0, co2), max(0, mol_co2)) : 0
	var/rtox = isnum(toxic) ? min(max(0, toxic), max(0, mol_toxic)) : 0
	if (ro2 + rn2 + rco2 + rtox <= 0)
		return list(0, 0, 0, 0, cur_temp)
	mol_o2 = max(0, mol_o2 - ro2)
	mol_n2 = max(0, mol_n2 - rn2)
	mol_co2 = max(0, mol_co2 - rco2)
	mol_toxic = max(0, mol_toxic - rtox)
	wake()
	return list(ro2, rn2, rco2, rtox, cur_temp)

/// Adds liquid water (in tile volumes, capped at tile_count) and blends water_temp_k.
/// Returns tiles of water actually added.
/datum/env_zone/proc/add_water(tiles, w_temp_k = ENV_T20C)
	if (!isnum(tiles) || tiles <= 0 || tile_count <= 0)
		return 0
	var/capacity = max(0, tile_count - water_tiles)
	var/added = min(tiles, capacity)
	if (added <= 0)
		return 0
	var/in_temp = clamp(isnum(w_temp_k) ? w_temp_k : water_temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
	var/new_water = water_tiles + added
	if (water_tiles <= 0)
		water_temp_k = in_temp
	else
		water_temp_k = clamp((water_tiles * clamp(water_temp_k, ENV_TCMB, ENV_MAX_TEMP_K) + added * in_temp) / new_water, ENV_TCMB, ENV_MAX_TEMP_K)
	water_tiles = new_water
	wake()
	return added

/// Drains liquid water (in tile volumes). Returns tiles of water actually removed.
/datum/env_zone/proc/remove_water(tiles)
	if (!isnum(tiles) || tiles <= 0 || water_tiles <= 0)
		return 0
	var/removed = min(tiles, water_tiles)
	water_tiles = max(0, water_tiles - removed)
	if (water_tiles < 1e-7)
		water_tiles = 0
	wake()
	return removed

/// Applies a clamped thermal shift (in Kelvin) to gas temperature. Returns resulting temp_k.
/datum/env_zone/proc/apply_thermal(delta_k)
	if (!isnum(delta_k) || !delta_k)
		return temp_k
	var/next_k = clamp(temp_k + delta_k, ENV_TCMB, ENV_MAX_TEMP_K)
	if (next_k != temp_k)
		temp_k = next_k
		wake()
	return temp_k

/// Fills this zone's gas (or water if use_liquid is TRUE) to match ambient profile P.
/datum/env_zone/proc/fill_from_profile(datum/env_ambient_profile/P, use_liquid = FALSE)
	if (!istype(P))
		return FALSE
	temp_k = clamp(P.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
	water_temp_k = temp_k
	mol_o2 = 0
	mol_n2 = 0
	mol_co2 = 0
	mol_toxic = 0
	water_tiles = 0
	if (P.is_liquid && use_liquid)
		water_tiles = max(0, tile_count)
	else if (!P.is_liquid && P.pressure_kpa > 0)
		var/n = (P.pressure_kpa * air_volume_m3() * ENV_LITERS_PER_M3) / (ENV_R_IDEAL_GAS * temp_k)
		mol_o2 = n * P.o2_frac
		mol_n2 = n * P.n2_frac
		mol_co2 = n * P.co2_frac
		mol_toxic = n * P.toxic_frac
	return TRUE

/// Binds (T, storey) to this zone and updates the turf's O(1) cache.
/datum/env_zone/proc/bind_cell(turf/T, storey = 0)
	if (!isturf(T))
		return FALSE
	var/s = clamp(round(isnum(storey) ? storey : 0), ENV_STOREY_MIN, ENV_STOREY_MAX)
	var/bit = ENV_STOREY_BIT(s)
	LAZYINITLIST(cells)
	var/prev = cells[T] || 0
	if (!(prev & bit))
		cells[T] = prev | bit
		tile_count++
		if (tile_count == 1)
			z = T.z
			min_storey = s
			max_storey = s
		else
			if (s < min_storey)
				min_storey = s
			if (s > max_storey)
				max_storey = s
	env_turf_zone_set(T, s, src)
	return TRUE

/// Unbinds (T, storey) from this zone and clears its turf cache if it points to src.
/datum/env_zone/proc/unbind_cell(turf/T, storey = 0)
	if (!isturf(T))
		return FALSE
	var/s = clamp(round(isnum(storey) ? storey : 0), ENV_STOREY_MIN, ENV_STOREY_MAX)
	var/bit = ENV_STOREY_BIT(s)
	if (cells && (cells[T] & bit))
		var/next_mask = cells[T] & ~bit
		if (next_mask)
			cells[T] = next_mask
		else
			cells -= T
			if (!length(cells))
				cells = null
		tile_count = max(0, tile_count - 1)
	if (env_turf_zone_get(T, s) == src)
		env_turf_zone_set(T, s, null)
	return TRUE

/// TRUE when (T, storey) belongs to this zone.
/datum/env_zone/proc/has_cell(turf/T, storey = 0)
	if (!cells || !isturf(T))
		return FALSE
	var/s = clamp(round(isnum(storey) ? storey : 0), ENV_STOREY_MIN, ENV_STOREY_MAX)
	return (cells[T] & ENV_STOREY_BIT(s)) ? TRUE : FALSE

/// Marks this zone active in SSenv_atmos so portals, hull stress and devices step next tick.
/datum/env_zone/proc/wake()
	if (QDELETED(src))
		return FALSE
	active = TRUE
	env_atmos_ss().wake_zone(src)
	return TRUE

/// Returns list(list(portal_turf, storey), ...) for every open exterior breach portal on this zone.
/datum/env_zone/proc/breach_portals()
	. = list()
	if (!portals)
		return
	for (var/datum/env_portal/P in portals)
		if (QDELETED(P) || !(P.flags & ENV_PORTAL_OPEN) || !(P.flags & ENV_PORTAL_BREACH))
			continue
		if (isturf(P.portal_turf) && isnull(P.zone_b))
			. += list(list(P.portal_turf, P.storey))

/// Pure-scalar serialization (zero datum references, zero world.time) suitable for JSON persistence.
/datum/env_zone/proc/to_list()
	return list(
		"id" = id,
		"revision" = revision,
		"z" = z,
		"min_storey" = min_storey,
		"max_storey" = max_storey,
		"tile_count" = tile_count,
		"sealed" = sealed ? TRUE : FALSE,
		"ambient_profile_id" = ambient_profile_id,
		"mol_o2" = mol_o2,
		"mol_n2" = mol_n2,
		"mol_co2" = mol_co2,
		"mol_toxic" = mol_toxic,
		"temp_k" = temp_k,
		"water_tiles" = water_tiles,
		"water_temp_k" = water_temp_k,
		"hull_rating_kpa" = hull_rating_kpa,
		"rad_shield_factor" = rad_shield_factor,
		"gravity_override" = gravity_override,
	)

/// Restores pure-scalar state produced by to_list(). Returns TRUE on valid input.
/datum/env_zone/proc/from_list(list/data)
	if (!islist(data))
		return FALSE
	if (!isnull(data["id"]))
		id = data["id"]
	if (isnum(data["revision"]))
		revision = round(data["revision"])
	if (isnum(data["z"]))
		z = round(data["z"])
	if (isnum(data["min_storey"]))
		min_storey = clamp(round(data["min_storey"]), ENV_STOREY_MIN, ENV_STOREY_MAX)
	if (isnum(data["max_storey"]))
		max_storey = clamp(round(data["max_storey"]), min_storey, ENV_STOREY_MAX)
	if (isnum(data["tile_count"]))
		tile_count = max(0, round(data["tile_count"]))
	if (!isnull(data["sealed"]))
		sealed = data["sealed"] ? TRUE : FALSE
	if (istext(data["ambient_profile_id"]) || isnull(data["ambient_profile_id"]))
		ambient_profile_id = data["ambient_profile_id"]
	if (isnum(data["mol_o2"]))
		mol_o2 = max(0, data["mol_o2"])
	if (isnum(data["mol_n2"]))
		mol_n2 = max(0, data["mol_n2"])
	if (isnum(data["mol_co2"]))
		mol_co2 = max(0, data["mol_co2"])
	if (isnum(data["mol_toxic"]))
		mol_toxic = max(0, data["mol_toxic"])
	if (isnum(data["temp_k"]))
		temp_k = clamp(data["temp_k"], ENV_TCMB, ENV_MAX_TEMP_K)
	if (isnum(data["water_tiles"]))
		water_tiles = clamp(data["water_tiles"], 0, max(0, tile_count))
	if (isnum(data["water_temp_k"]))
		water_temp_k = clamp(data["water_temp_k"], ENV_TCMB, ENV_MAX_TEMP_K)
	if (isnum(data["hull_rating_kpa"]))
		hull_rating_kpa = max(0, data["hull_rating_kpa"])
	if (isnum(data["rad_shield_factor"]))
		rad_shield_factor = clamp(data["rad_shield_factor"], 0, 1)
	if (isnum(data["gravity_override"]) || isnull(data["gravity_override"]))
		gravity_override = data["gravity_override"]
	return TRUE
