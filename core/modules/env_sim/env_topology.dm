// Lazy on-demand multi-storey zone topology builder and bounded incremental dirty queue.
// Exterior turfs always return null from env_zone_at() (0 memory, 0 CPU).
// Splits and merges conserve total gas moles, molar thermal energy, and water volume.

#define ENV_MAX_EXTERIOR_PORTALS_PER_ZONE 16

/// O(1) zero-allocation ambient profile lookup for (T, storey).
/proc/env_profile_at(turf/T, storey = 0)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_ambient_profile // checked by DreamChecker; nothing at compile time
#endif
	if (!isturf(T))
		return null
	var/s = isnum(storey) ? clamp(round(storey), ENV_STOREY_MIN, ENV_STOREY_MAX) : 0
	var/id = core_hooks().env_ambient_id_at(T, s)
	if (istype(id, /datum/env_ambient_profile))
		return id
	if (istext(id))
		return env_ambient_profile(id)
	return null

/// Returns the /datum/env_zone containing (T, storey), lazily building it when build is TRUE.
/// Exterior turfs and sealed barrier turfs return null with zero allocations.
/proc/env_zone_at(turf/T, storey = 0, build = TRUE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_zone // checked by DreamChecker; nothing at compile time
#endif
	if (!isturf(T))
		return null
	var/s = isnum(storey) ? clamp(round(storey), ENV_STOREY_MIN, ENV_STOREY_MAX) : 0
	var/bit = ENV_STOREY_BIT(s)

	// Flush pending dirty state on this turf immediately if caller requests live zone build.
	if (build && SSenv_atmos && SSenv_atmos.dirty_cells && (SSenv_atmos.dirty_cells[T] & bit))
		var/pending_mask = SSenv_atmos.dirty_cells[T]
		SSenv_atmos.dirty_cells -= T
		if (!length(SSenv_atmos.dirty_cells))
			SSenv_atmos.dirty_cells = null
		env_process_dirty_turf(T, pending_mask)

	var/datum/env_zone/Z = env_turf_zone_get(T, s)
	if (Z)
		return Z
	if (!build)
		return null

	var/datum/core_hooks/hooks = core_hooks()
	if (hooks.env_cell_is_exterior(T, s) || hooks.env_cell_sealed(T, s))
		return null
	return env_build_zone_from(T, s)

/// Marks (T, storey) dirty in SSenv_atmos's bounded incremental topology queue.
/// Passing storey = null marks all storeys present in core_hooks().storey_range(T).
/proc/env_atmos_barrier_changed(turf/T, storey = null)
	if (!isturf(T))
		return FALSE
	var/mask = 0
	if (isnum(storey))
		var/s = clamp(round(storey), ENV_STOREY_MIN, ENV_STOREY_MAX)
		mask = ENV_STOREY_BIT(s)
	else if (!storeys_in_use())
		mask = ENV_STOREY_BIT(0)
	else
		var/list/srange = core_hooks().storey_range(T)
		if (length(srange) == 2)
			var/low = clamp(round(srange[1]), ENV_STOREY_MIN, ENV_STOREY_MAX)
			var/high = clamp(round(srange[2]), low, ENV_STOREY_MAX)
			for (var/st = low; st <= high; st++)
				mask |= ENV_STOREY_BIT(st)
		else
			mask = ENV_STOREY_BIT(0)
	if (!mask)
		mask = ENV_STOREY_BIT(0)
	env_atmos_ss().mark_dirty(T, mask)
	return TRUE

/// Returns TRUE when storey s is inside T's valid storey_range (fast-path when flat).
/proc/_env_storey_valid_on(turf/T, s, datum/core_hooks/hooks, has_storeys)
	if (!has_storeys)
		return s == 0
	var/list/srange = hooks.storey_range(T)
	if (length(srange) != 2)
		return s == 0
	return s >= srange[1] && s <= srange[2]

/// Bounded multi-storey BFS building one /datum/env_zone from open non-exterior seed (seed_turf, seed_storey).
/// When seed_initial_air is TRUE (fresh lazy build), initializes habitable Earth-standard interior air
/// while recording the surrounding ambient profile ID for hull-stress and radiation shielding checks.
/proc/env_build_zone_from(turf/seed_turf, seed_storey = 0, seed_initial_air = TRUE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_zone // checked by DreamChecker; nothing at compile time
#endif
	if (!isturf(seed_turf))
		return null
	var/s0 = clamp(round(isnum(seed_storey) ? seed_storey : 0), ENV_STOREY_MIN, ENV_STOREY_MAX)
	var/datum/core_hooks/hooks = core_hooks()
	if (hooks.env_cell_is_exterior(seed_turf, s0) || hooks.env_cell_sealed(seed_turf, s0))
		return null
	var/datum/env_zone/existing = env_turf_zone_get(seed_turf, s0)
	if (existing)
		return existing

	var/datum/subsystem/env_atmos/SS = env_atmos_ss()
	var/datum/env_zone/Z = new
	SS.register_zone(Z)

	var/has_storeys = storeys_in_use()
	var/list/q_turf = list(seed_turf)
	var/list/q_storey = list(s0)
	var/q_head = 1

	Z.bind_cell(seed_turf, s0)

	// Perimeter hull rating tracking (weakest surrounding barrier wall sets hull_rating_kpa).
	var/has_barrier_hull = FALSE
	var/min_barrier_hull = 0
	var/has_cell_hull = FALSE
	var/min_cell_hull = 0
	var/list/seen_barriers = null

	// Exterior breach edges and adjacent-zone edges discovered along the boundary.
	var/list/ext_portals = null      // "[REF(N)]:[ns]" -> /datum/env_portal
	var/list/zone_portals = null     // Z_other -> /datum/env_portal
	var/datum/env_ambient_profile/found_ext_profile = null
#ifndef CORE_HAS_ENV_RADIATION
	var/total_cell_rad = 0
#endif

	var/static/list/cardinal_dirs
	if (!cardinal_dirs)
		cardinal_dirs = list(NORTH, SOUTH, EAST, WEST)

	while (q_head <= q_turf.len)
		var/turf/cur_t = q_turf[q_head]
		var/cur_s = q_storey[q_head]
		q_head++

		// Fallback cell hull rating (used only when no perimeter walls exist).
		var/chull = hooks.env_cell_hull_rating_kpa(cur_t, cur_s)
		if (isnum(chull) && (!has_cell_hull || chull < min_cell_hull))
			min_cell_hull = chull
			has_cell_hull = TRUE

#ifndef CORE_HAS_ENV_RADIATION
		total_cell_rad += clamp(hooks.env_cell_rad_shield(cur_t, cur_s), 0, 1)
#endif

		// Horizontal cardinal neighbors on the same storey.
		for (var/d in cardinal_dirs)
			var/turf/N = get_step(cur_t, d)
			if (!N || N == cur_t)
				continue
			if (has_storeys && !_env_storey_valid_on(N, cur_s, hooks, has_storeys))
				continue
			if (Z.has_cell(N, cur_s))
				continue
			if (hooks.env_cell_is_exterior(N, cur_s))
				var/datum/env_ambient_profile/ext_p = env_profile_at(N, cur_s)
				if (!ext_p)
					ext_p = env_profile_at(cur_t, cur_s)
				if (ext_p)
					if (!found_ext_profile)
						found_ext_profile = ext_p
					Z.sealed = FALSE
					var/pkey = "[REF(N)]:[cur_s]"
					if (!ext_portals || !ext_portals[pkey])
						var/pflags = ENV_PORTAL_OPEN | ENV_PORTAL_BREACH | (ext_p.is_liquid ? ENV_PORTAL_LIQUID : 0)
						if (length(ext_portals) < ENV_MAX_EXTERIOR_PORTALS_PER_ZONE)
							var/datum/env_portal/EP = new(Z, null, ext_p, N, cur_s, pflags, 1.0)
							LAZYSET(ext_portals, pkey, EP)
						else
							// Cap portal datum count while preserving total breach conductance.
							var/datum/env_portal/first_ep = ext_portals[ext_portals[1]]
							if (istype(first_ep))
								first_ep.conductance += 1.0
								first_ep.flags |= pflags
							LAZYSET(ext_portals, pkey, first_ep)
				continue
			if (hooks.env_cell_sealed(N, cur_s))
				var/bkey = "[REF(N)]:[cur_s]"
				if (!seen_barriers || !seen_barriers[bkey])
					LAZYSET(seen_barriers, bkey, TRUE)
					var/bhull = hooks.env_cell_hull_rating_kpa(N, cur_s)
					if (isnum(bhull) && (!has_barrier_hull || bhull < min_barrier_hull))
						min_barrier_hull = bhull
						has_barrier_hull = TRUE
				continue
			var/datum/env_zone/other_z = env_turf_zone_get(N, cur_s)
			if (other_z && other_z != Z)
				if (!zone_portals || !zone_portals[other_z])
					var/datum/env_portal/ZP = new(Z, other_z, null, N, cur_s, ENV_PORTAL_OPEN, 1.0)
					LAZYSET(zone_portals, other_z, ZP)
				continue
			if (Z.tile_count >= ENV_MAX_ZONE_TILES)
				continue
			Z.bind_cell(N, cur_s)
			q_turf += N
			q_storey += cur_s

		// Vertical neighbors across storeys on the same turf (when storeys are active).
		if (has_storeys)
			var/list/srange = hooks.storey_range(cur_t)
			if (length(srange) == 2)
				var/low_s = clamp(round(srange[1]), ENV_STOREY_MIN, ENV_STOREY_MAX)
				var/high_s = clamp(round(srange[2]), low_s, ENV_STOREY_MAX)
				// Upward: cur_s -> cur_s + 1 when no floor separates them.
				if (cur_s < high_s && !hooks.storey_floor_between(cur_t, cur_s))
					var/up_s = cur_s + 1
					if (!Z.has_cell(cur_t, up_s))
						if (hooks.env_cell_is_exterior(cur_t, up_s))
							var/datum/env_ambient_profile/ext_up = env_profile_at(cur_t, up_s)
							if (ext_up)
								if (!found_ext_profile)
									found_ext_profile = ext_up
								Z.sealed = FALSE
								var/ukey = "[REF(cur_t)]:[up_s]"
								if ((!ext_portals || !ext_portals[ukey]) && length(ext_portals) < ENV_MAX_EXTERIOR_PORTALS_PER_ZONE)
									var/uflags = ENV_PORTAL_OPEN | ENV_PORTAL_BREACH | ENV_PORTAL_VERTICAL | (ext_up.is_liquid ? ENV_PORTAL_LIQUID : 0)
									LAZYSET(ext_portals, ukey, new /datum/env_portal(Z, null, ext_up, cur_t, up_s, uflags, 1.0))
						else if (!hooks.env_cell_sealed(cur_t, up_s))
							var/datum/env_zone/up_z = env_turf_zone_get(cur_t, up_s)
							if (up_z && up_z != Z)
								if (!zone_portals || !zone_portals[up_z])
									LAZYSET(zone_portals, up_z, new /datum/env_portal(Z, up_z, null, cur_t, up_s, ENV_PORTAL_OPEN | ENV_PORTAL_VERTICAL, 1.0))
							else if (Z.tile_count < ENV_MAX_ZONE_TILES)
								Z.bind_cell(cur_t, up_s)
								q_turf += cur_t
								q_storey += up_s
				// Downward: cur_s -> cur_s - 1 when no floor separates them.
				if (cur_s > low_s && (!hooks.storey_floor_between(cur_t, cur_s - 1) || !hooks.env_cell_has_floor(cur_t, cur_s)))
					var/dn_s = cur_s - 1
					if (!Z.has_cell(cur_t, dn_s))
						if (hooks.env_cell_is_exterior(cur_t, dn_s))
							var/datum/env_ambient_profile/ext_dn = env_profile_at(cur_t, dn_s)
							if (ext_dn)
								if (!found_ext_profile)
									found_ext_profile = ext_dn
								Z.sealed = FALSE
								var/dkey = "[REF(cur_t)]:[dn_s]"
								if ((!ext_portals || !ext_portals[dkey]) && length(ext_portals) < ENV_MAX_EXTERIOR_PORTALS_PER_ZONE)
									var/dflags = ENV_PORTAL_OPEN | ENV_PORTAL_BREACH | ENV_PORTAL_VERTICAL | (ext_dn.is_liquid ? ENV_PORTAL_LIQUID : 0)
									LAZYSET(ext_portals, dkey, new /datum/env_portal(Z, null, ext_dn, cur_t, dn_s, dflags, 1.0))
						else if (!hooks.env_cell_sealed(cur_t, dn_s))
							var/datum/env_zone/dn_z = env_turf_zone_get(cur_t, dn_s)
							if (dn_z && dn_z != Z)
								if (!zone_portals || !zone_portals[dn_z])
									LAZYSET(zone_portals, dn_z, new /datum/env_portal(Z, dn_z, null, cur_t, dn_s, ENV_PORTAL_OPEN | ENV_PORTAL_VERTICAL, 1.0))
							else if (Z.tile_count < ENV_MAX_ZONE_TILES)
								Z.bind_cell(cur_t, dn_s)
								q_turf += cur_t
								q_storey += dn_s

		// Stacked z-level vertical portal (connects cleanly across z via ENV_PORTAL_VERTICAL without mixing z).
		if (hooks.open_to_level_above(cur_t))
			var/turf/up_t = turf_above(cur_t)
			if (up_t)
				var/up_s0 = 0
				if (has_storeys)
					var/list/urange = hooks.storey_range(up_t)
					if (length(urange) == 2)
						up_s0 = clamp(round(urange[1]), ENV_STOREY_MIN, ENV_STOREY_MAX)
				if (hooks.env_cell_is_exterior(up_t, up_s0))
					var/datum/env_ambient_profile/ext_z = env_profile_at(up_t, up_s0)
					if (ext_z)
						if (!found_ext_profile)
							found_ext_profile = ext_z
						Z.sealed = FALSE
						var/zkey = "[REF(up_t)]:[up_s0]"
						if ((!ext_portals || !ext_portals[zkey]) && length(ext_portals) < ENV_MAX_EXTERIOR_PORTALS_PER_ZONE)
							var/zflags = ENV_PORTAL_OPEN | ENV_PORTAL_BREACH | ENV_PORTAL_VERTICAL | (ext_z.is_liquid ? ENV_PORTAL_LIQUID : 0)
							LAZYSET(ext_portals, zkey, new /datum/env_portal(Z, null, ext_z, up_t, up_s0, zflags, 1.0))
				else if (!hooks.env_cell_sealed(up_t, up_s0))
					var/datum/env_zone/up_zz = env_turf_zone_get(up_t, up_s0)
					if (up_zz && up_zz != Z && (!zone_portals || !zone_portals[up_zz]))
						LAZYSET(zone_portals, up_zz, new /datum/env_portal(Z, up_zz, null, up_t, up_s0, ENV_PORTAL_OPEN | ENV_PORTAL_VERTICAL, 1.0))

	// Resolve ambient profile ID (used for underwater hull stress & radiation water depth).
	var/datum/env_ambient_profile/loc_profile = env_profile_at(seed_turf, s0)
	if (loc_profile)
		Z.ambient_profile_id = loc_profile.id
	else if (found_ext_profile)
		Z.ambient_profile_id = found_ext_profile.id

	// Cache weakest structural perimeter hull rating.
	if (has_barrier_hull)
		Z.hull_rating_kpa = max(0, min_barrier_hull)
	else if (has_cell_hull)
		Z.hull_rating_kpa = max(0, min_cell_hull)

	// Initialize air on brand-new zones (splits/merges pass seed_initial_air = FALSE).
	if (seed_initial_air)
		if (hooks.env_zone_starts_aired(seed_turf, s0))
			var/datum/env_ambient_profile/init_air = env_ambient_profile(ENV_AMBIENT_EARTH)
			if (init_air)
				Z.fill_from_profile(init_air, FALSE)
		else
			var/datum/env_ambient_profile/ext_init = loc_profile || found_ext_profile
			if (ext_init && !ext_init.is_liquid)
				Z.temp_k = clamp(ext_init.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
				Z.water_temp_k = Z.temp_k

	// Cache radiation shielding on topology build (optional when env_radiation is omitted).
#ifdef CORE_HAS_ENV_RADIATION
	env_rad_compute_zone_shield(Z)
#else
	Z.rad_shield_factor = Z.tile_count > 0 ? clamp(total_cell_rad / Z.tile_count, 0, 1) : 0
#endif

	// Wake only if there are open portals or underwater structural over-depth stress;
	// sealed steady-state rooms start sleeping at O(0) CPU.
	var/ext_hydro = env_hydrostatic_kpa(seed_turf, s0)
	if (length(Z.portals) || (ext_hydro > Z.hull_rating_kpa + ENV_EPSILON_KPA))
		Z.wake()

	return Z

/// Incremental rebuild around a dirty turf and storey bitmask.
/// Preserves total gas moles, molar thermal energy, water volume, water temperature,
/// gravity overrides, and zone-registered devices across splits, merges, and breaches.
/proc/env_process_dirty_turf(turf/T, storey_mask)
	if (!isturf(T) || !storey_mask)
		return FALSE

	var/datum/core_hooks/hooks = core_hooks()
	var/has_storeys = storeys_in_use()
	var/static/list/cardinal_dirs
	if (!cardinal_dirs)
		cardinal_dirs = list(NORTH, SOUTH, EAST, WEST)

	// Step 1: Collect all existing zones touching (T, storey) or its immediate neighbors.
	var/list/old_zones = list()
	var/list/seed_turfs = list()
	var/list/seed_storeys = list()
	var/list/seen_seeds = list()

	var/low_s = has_storeys ? ENV_STOREY_MIN : 0
	var/high_s = has_storeys ? ENV_STOREY_MAX : 0
	for (var/s = low_s; s <= high_s; s++)
		if (!(storey_mask & ENV_STOREY_BIT(s)))
			continue
		var/datum/env_zone/z_self = env_turf_zone_get(T, s)
		if (z_self && !(z_self in old_zones))
			old_zones += z_self
		if (!hooks.env_cell_is_exterior(T, s) && !hooks.env_cell_sealed(T, s))
			var/sk = "[REF(T)]:[s]"
			if (!seen_seeds[sk])
				seen_seeds[sk] = TRUE
				seed_turfs += T
				seed_storeys += s
		for (var/d in cardinal_dirs)
			var/turf/N = get_step(T, d)
			if (!N || N == T)
				continue
			if (has_storeys && !_env_storey_valid_on(N, s, hooks, has_storeys))
				continue
			var/datum/env_zone/z_n = env_turf_zone_get(N, s)
			if (z_n && !(z_n in old_zones))
				old_zones += z_n
			if (!hooks.env_cell_is_exterior(N, s) && !hooks.env_cell_sealed(N, s))
				var/nk = "[REF(N)]:[s]"
				if (!seen_seeds[nk])
					seen_seeds[nk] = TRUE
					seed_turfs += N
					seed_storeys += s
		if (has_storeys)
			for (var/vs in list(s - 1, s + 1))
				if (vs < ENV_STOREY_MIN || vs > ENV_STOREY_MAX)
					continue
				if (!_env_storey_valid_on(T, vs, hooks, has_storeys))
					continue
				var/datum/env_zone/z_v = env_turf_zone_get(T, vs)
				if (z_v && !(z_v in old_zones))
					old_zones += z_v
				if (!hooks.env_cell_is_exterior(T, vs) && !hooks.env_cell_sealed(T, vs))
					var/vk = "[REF(T)]:[vs]"
					if (!seen_seeds[vk])
						seen_seeds[vk] = TRUE
						seed_turfs += T
						seed_storeys += vs

	// Stay lazy when no existing zone is affected (unvisited areas build on demand via env_zone_at()).
	if (!length(old_zones))
		return FALSE

	// Step 2: Snapshot conserved state & cells from each affected old zone before teardown.
	var/list/snapshots = list()
	var/list/old_devices = list()
	for (var/datum/env_zone/OZ in old_zones)
		var/list/cell_copy = OZ.cells ? OZ.cells.Copy() : null
		snapshots += list(list(
			"cells" = cell_copy,
			"mol_o2" = max(0, OZ.mol_o2),
			"mol_n2" = max(0, OZ.mol_n2),
			"mol_co2" = max(0, OZ.mol_co2),
			"mol_toxic" = max(0, OZ.mol_toxic),
			"temp_k" = clamp(OZ.temp_k, ENV_TCMB, ENV_MAX_TEMP_K),
			"water_tiles" = max(0, OZ.water_tiles),
			"water_temp_k" = clamp(OZ.water_temp_k, ENV_TCMB, ENV_MAX_TEMP_K),
			"gravity_override" = OZ.gravity_override,
			"ambient_profile_id" = OZ.ambient_profile_id,
			"revision" = OZ.revision,
		))
		if (OZ.devices)
			for (var/datum/D in OZ.devices)
				if (!QDELETED(D) && !(D in old_devices))
					old_devices += D
		// Include all surviving open cells of OZ as candidate BFS seeds (essential for splits).
		if (cell_copy)
			for (var/turf/CT in cell_copy)
				var/cmask = cell_copy[CT]
				if (!cmask)
					continue
				if (cmask == ENV_STOREY_BIT(0))
					if (!hooks.env_cell_is_exterior(CT, 0) && !hooks.env_cell_sealed(CT, 0))
						var/ck0 = "[REF(CT)]:0"
						if (!seen_seeds[ck0])
							seen_seeds[ck0] = TRUE
							seed_turfs += CT
							seed_storeys += 0
					continue
				for (var/cs = ENV_STOREY_MIN; cs <= ENV_STOREY_MAX; cs++)
					if (cmask & ENV_STOREY_BIT(cs))
						if (!hooks.env_cell_is_exterior(CT, cs) && !hooks.env_cell_sealed(CT, cs))
							var/cks = "[REF(CT)]:[cs]"
							if (!seen_seeds[cks])
								seen_seeds[cks] = TRUE
								seed_turfs += CT
								seed_storeys += cs

	// Tear down old zones cleanly (clears turf caches & destroys old portals).
	for (var/datum/env_zone/OZ in old_zones)
		qdel(OZ)

	// Step 3: Build new connected zones from all open non-exterior seed cells.
	var/list/new_zones = list()
	for (var/i in 1 to seed_turfs.len)
		var/turf/ST = seed_turfs[i]
		var/SS_s = seed_storeys[i]
		if (env_turf_zone_get(ST, SS_s))
			continue
		if (hooks.env_cell_is_exterior(ST, SS_s) || hooks.env_cell_sealed(ST, SS_s))
			continue
		var/datum/env_zone/NZ = env_build_zone_from(ST, SS_s, FALSE)
		if (NZ)
			new_zones += NZ

	if (!length(new_zones))
		return TRUE

	// Step 4: Redistribute each old zone's conserved moles, thermal energy and water
	// strictly proportionally across the new zone(s) that inherited its cells.
	var/list/inherited_any = list()
	for (var/list/snap in snapshots)
		var/list/scells = snap["cells"]
		if (!scells)
			continue
		var/list/overlap = list()
		var/total_overlap = 0
		for (var/turf/CT in scells)
			var/cmask = scells[CT]
			if (!cmask)
				continue
			if (cmask == ENV_STOREY_BIT(0))
				var/datum/env_zone/NZ0 = env_turf_zone_get(CT, 0)
				if (NZ0 && (NZ0 in new_zones))
					overlap[NZ0] = (overlap[NZ0] || 0) + 1
					total_overlap++
				continue
			for (var/cs = ENV_STOREY_MIN; cs <= ENV_STOREY_MAX; cs++)
				if (cmask & ENV_STOREY_BIT(cs))
					var/datum/env_zone/NZs = env_turf_zone_get(CT, cs)
					if (NZs && (NZs in new_zones))
						overlap[NZs] = (overlap[NZs] || 0) + 1
						total_overlap++
		if (total_overlap <= 0)
			continue
		var/so2 = snap["mol_o2"]
		var/sn2 = snap["mol_n2"]
		var/sco2 = snap["mol_co2"]
		var/stox = snap["mol_toxic"]
		var/stemp = snap["temp_k"]
		var/swater = snap["water_tiles"]
		var/swtemp = snap["water_temp_k"]
		var/sgrav = snap["gravity_override"]
		var/srev = snap["revision"]
		var/sprof = snap["ambient_profile_id"]
		for (var/datum/env_zone/NZ in overlap)
			var/frac = overlap[NZ] / total_overlap
			inherited_any[NZ] = TRUE
			if (srev + 1 > NZ.revision)
				NZ.revision = srev + 1
			if (!NZ.ambient_profile_id && sprof)
				NZ.ambient_profile_id = sprof
			if (!isnull(sgrav) && isnull(NZ.gravity_override) && length(new_zones) == 1)
				NZ.gravity_override = sgrav
			var/add_total = (so2 + sn2 + sco2 + stox) * frac
			if (add_total > 0)
				NZ.add_gas(so2 * frac, sn2 * frac, sco2 * frac, stox * frac, stemp)
			else if (NZ.total_moles() <= 0)
				NZ.temp_k = stemp
			if (swater > 0)
				NZ.add_water(swater * frac, swtemp)

	// Initialize any brand-new disjoint zone that inherited zero cells from old zones.
	var/datum/env_ambient_profile/earth_p = env_ambient_profile(ENV_AMBIENT_EARTH)
	for (var/datum/env_zone/NZ in new_zones)
		if (!inherited_any[NZ])
			var/turf/nz_seed = NZ.cells ? NZ.cells[1] : null
			if (hooks.env_zone_starts_aired(nz_seed, NZ.min_storey))
				if (earth_p)
					NZ.fill_from_profile(earth_p, FALSE)
			else
				var/datum/env_ambient_profile/nz_ext = NZ.ambient_profile_id ? env_ambient_profile(NZ.ambient_profile_id) : (nz_seed ? env_profile_at(nz_seed, NZ.min_storey) : null)
				if (nz_ext && !nz_ext.is_liquid)
					NZ.temp_k = clamp(nz_ext.temp_k, ENV_TCMB, ENV_MAX_TEMP_K)
					NZ.water_temp_k = NZ.temp_k
#ifdef CORE_HAS_ENV_RADIATION
		// Recompute shield now that water_tiles and ambient_profile_id are finalized.
		env_rad_compute_zone_shield(NZ)
#endif

	// Step 5: Re-attach zone-registered devices to their new containing zones.
	for (var/datum/D in old_devices)
		if (QDELETED(D))
			continue
		var/datum/env_zone/target_z = null
		if (istype(D, /atom))
			var/turf/DT = turf_of(D)
			if (DT)
				target_z = env_turf_zone_get(DT, storey_of(D))
		if (!target_z && length(new_zones) == 1)
			target_z = new_zones[1]
		if (target_z)
			LAZYADD(target_z.devices, D)
			target_z.wake()

	// Sleep rebuilt zones that are sealed, have no open portals, no devices, and no hull stress.
	for (var/datum/env_zone/NZ in new_zones)
		var/keep_awake = length(NZ.portals) || length(NZ.devices)
		if (!keep_awake && NZ.ambient_profile_id)
			var/datum/env_ambient_profile/AP = env_ambient_profile(NZ.ambient_profile_id)
			if (AP && AP.is_liquid && AP.hydrostatic_kpa > NZ.hull_rating_kpa + ENV_EPSILON_KPA)
				keep_awake = TRUE
		if (keep_awake)
			NZ.wake()
		else
			NZ.active = FALSE
			env_atmos_ss().sleep_zone(NZ)

	return TRUE

#undef ENV_MAX_EXTERIOR_PORTALS_PER_ZONE
