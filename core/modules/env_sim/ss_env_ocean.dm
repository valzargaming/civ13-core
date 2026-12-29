// Ocean dynamics subsystem (/datum/subsystem/env_ocean) and O(1) turf sampling procs.
// Drives resumable MC_TICK_CHECK surveys and physics slices for active ocean z-levels while
// idling at O(0) CPU when ocean simulation is disabled or no active ocean grids exist.

// Uninitialized global pointer: zero opcodes in BYOND's global initialiser.
var/global/datum/subsystem/env_ocean/SSenv_ocean

/// Returns the ocean dynamics subsystem singleton, resolving via scheduler() or lazy creation.
/proc/env_ocean_ss()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/subsystem/env_ocean // checked by DreamChecker; nothing at compile time
#endif
	if (SSenv_ocean && !QDELETED(SSenv_ocean))
		return SSenv_ocean
	var/datum/scheduler/M = scheduler()
	if (M && M.subsystems)
		var/datum/subsystem/env_ocean/found = M.get(/datum/subsystem/env_ocean)
		if (found && !QDELETED(found))
			SSenv_ocean = found
			if (!SSenv_ocean.initialized)
				SSenv_ocean.Initialize()
				SSenv_ocean.initialized = TRUE
			return SSenv_ocean
	SSenv_ocean = new /datum/subsystem/env_ocean
	SSenv_ocean.Initialize()
	SSenv_ocean.initialized = TRUE
	return SSenv_ocean

/datum/subsystem/env_ocean
	name = "Env Ocean"
	wait = 20
	priority = 30
	// Lazy per-z ocean grids: "[z]" -> /datum/env_ocean_grid. Empty => O(0) idle.
	var/list/grids = null
	// Resumable snapshot across MC_TICK_CHECK yields.
	var/tmp/list/current_run = null
	var/tmp/run_dt = 2
	// Telemetry counters (ticks_active stays 0 while idle).
	var/tmp/ticks_active = 0
	var/tmp/steps_run = 0

/datum/subsystem/env_ocean/Initialize()
	if (SSenv_ocean && SSenv_ocean != src)
		grids = SSenv_ocean.grids
	SSenv_ocean = src
	return SS_INIT_SUCCESS

/// Returns the /datum/env_ocean_grid for z-level z, lazily creating it when create is TRUE
/// and core_hooks().env_ocean_enabled(z) allows it.
/datum/subsystem/env_ocean/proc/get_grid(z, create = FALSE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_ocean_grid // checked by DreamChecker; nothing at compile time
#endif
	if (!isnum(z) || z < 1)
		return null
	var/iz = round(z)
	var/zkey = "[iz]"
	if (grids)
		var/datum/env_ocean_grid/existing = grids[zkey]
		if (existing && !QDELETED(existing))
			return existing
		if (zkey in grids)
			LAZYREMOVE(grids, zkey)
	if (!create)
		return null
	if (!core_hooks().env_ocean_enabled(iz))
		return null
	var/datum/env_ocean_grid/G = new(iz)
	LAZYSET(grids, zkey, G)
	return G

/// TRUE when a live /datum/env_ocean_grid is registered for z-level z.
/datum/subsystem/env_ocean/proc/has_grid(z)
	return get_grid(z, FALSE) ? TRUE : FALSE

/// Registers grid G on its z-level. Replaces any prior grid registered for that z-level.
/datum/subsystem/env_ocean/proc/register_grid(datum/env_ocean_grid/G)
	if (!istype(G) || QDELETED(G) || !isnum(G.z) || G.z < 1)
		return FALSE
	LAZYSET(grids, "[round(G.z)]", G)
	return TRUE

/// Unregisters the ocean grid for z-level z.
/datum/subsystem/env_ocean/proc/unregister_grid(z)
	if (!grids || !isnum(z))
		return FALSE
	var/zkey = "[round(z)]"
	if (!(zkey in grids))
		return FALSE
	LAZYREMOVE(grids, zkey)
	return TRUE

/// Installs or removes (pass null) an explicit /datum/env_ocean_grid for z-level z.
/datum/subsystem/env_ocean/proc/set_grid(z, datum/env_ocean_grid/G)
	if (!isnum(z) || z < 1)
		return FALSE
	var/zkey = "[round(z)]"
	if (istype(G) && !QDELETED(G))
		G.z = round(z)
		LAZYSET(grids, zkey, G)
		return TRUE
	LAZYREMOVE(grids, zkey)
	return TRUE

/// Clears all registered ocean grids and resets any pending resumed run list.
/datum/subsystem/env_ocean/proc/clear_grids()
	grids = null
	current_run = null

/// Discovers any z-levels enabled via core_hooks().env_ocean_enabled(z) and returns active grids.
/datum/subsystem/env_ocean/proc/_collect_active_grids()
	var/datum/core_hooks/hooks = core_hooks()
	for (var/z in 1 to world.maxz)
		if ((!grids || !grids["[z]"]) && hooks.env_ocean_enabled(z))
			get_grid(z, TRUE)
	if (!length(grids))
		return null
	var/list/active = null
	for (var/zkey in grids)
		var/datum/env_ocean_grid/G = grids[zkey]
		if (!istype(G) || QDELETED(G))
			continue
		if (!hooks.env_ocean_enabled(G.z))
			continue
#ifdef CORE_HAS_SPARSE_ATLAS
		if (sparse_atlas_should_hibernate_env(G.z))
			continue
#endif
		if (G.survey_done && G.active_ocean_cells <= 0)
			continue
		LAZYADD(active, G)
	return active

/// Deterministically advances all active ocean grids by one bounded slice over dt seconds.
/// Returns the number of active grids stepped (0 when idle; ticks_active stays unchanged).
/datum/subsystem/env_ocean/proc/step_once(dt = 2)
	var/step_dt = (isnum(dt) && dt > 0) ? dt : 2
	var/list/active = _collect_active_grids()
	if (!length(active))
		return 0
	ticks_active++
	steps_run++
	var/stepped = 0
	for (var/datum/env_ocean_grid/G in active)
		if (QDELETED(G))
			continue
		if (!G.survey_done)
			G.survey_slice(ENV_OCEAN_STEP_BUDGET)
		if (G.survey_done && G.active_ocean_cells > 0)
			G.step_slice(step_dt, ENV_OCEAN_STEP_BUDGET)
		stepped++
	return stepped

/datum/subsystem/env_ocean/fire(resumed = FALSE)
	if (core_hooks().save_in_progress() || core_hooks().load_in_progress())
		return
	if (!resumed)
		var/list/active = _collect_active_grids()
		if (!length(active))
			return
		ticks_active++
		steps_run++
		run_dt = max(0.1, wait / 10)
		current_run = active

	var/list/run = current_run
	while (length(run))
		var/datum/env_ocean_grid/G = run[run.len]
		run.len--
		if (!QDELETED(G))
			if (!G.survey_done)
				G.survey_slice(ENV_OCEAN_STEP_BUDGET)
			else if (G.active_ocean_cells > 0)
				G.step_slice(run_dt, ENV_OCEAN_STEP_BUDGET)
		if (MC_TICK_CHECK)
			return
	current_run = null

/datum/subsystem/env_ocean/stat_entry()
	return "[..()] | grids: [length(grids)], steps: [steps_run]"

// ---------------------------------------------------------------------------
// Public O(1) turf ocean sampling procs

/// Returns the /datum/env_ocean_grid for z-level z, or null when inactive.
/// Never allocates SSenv_ocean when create is FALSE and the subsystem has not been created.
/proc/env_ocean_grid_for(z, create = FALSE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_ocean_grid // checked by DreamChecker; nothing at compile time
#endif
	if (!isnum(z) || z < 1)
		return null
	if (!create)
		if (!SSenv_ocean || QDELETED(SSenv_ocean) || !SSenv_ocean.grids)
			return null
		var/datum/env_ocean_grid/G = SSenv_ocean.grids["[round(z)]"]
		return (G && !QDELETED(G)) ? G : null
	return env_ocean_ss().get_grid(z, TRUE)

/// Internal helper: adds a tidal stream vector (assoc or indexed 2-list) onto (vx, vy),
/// clamping total vector magnitude to ENV_OCEAN_MAX_CURRENT.
/proc/_env_ocean_apply_tide_stream(turf/T, vx, vy)
	var/list/ts = core_hooks().env_ocean_tide_stream_at(T)
	if (islist(ts) && length(ts))
		var/tx = ts["x"]
		var/ty = ts["y"]
		if (!isnum(tx))
			tx = ts["vx"]
		if (!isnum(ty))
			ty = ts["vy"]
		if (!isnum(tx))
			tx = ts["cx"]
		if (!isnum(ty))
			ty = ts["cy"]
		if (!isnum(tx))
			tx = ts["cur_x"]
		if (!isnum(ty))
			ty = ts["cur_y"]
		if (!isnum(tx))
			tx = ts["dx"]
		if (!isnum(ty))
			ty = ts["dy"]
		if (!isnum(tx) && !isnum(ty) && length(ts) >= 2 && isnum(ts[1]) && isnum(ts[2]))
			tx = ts[1]
			ty = ts[2]
		if (isnum(tx))
			vx += tx
		if (isnum(ty))
			vy += ty
	var/spd = sqrt(vx * vx + vy * vy)
	if (spd > ENV_OCEAN_MAX_CURRENT)
		var/scale = ENV_OCEAN_MAX_CURRENT / spd
		vx *= scale
		vy *= scale
		spd = ENV_OCEAN_MAX_CURRENT
	return list(vx, vy, spd)

/// Returns the combined bilinear ocean sample at turf T (including tidal stream overlay),
/// or null with zero allocations when no ocean grid is active on T.z.
/proc/env_ocean_sample_at(turf/T)
	if (!isturf(T))
		return null
	var/datum/env_ocean_grid/G = env_ocean_grid_for(T.z, FALSE)
	if (!G)
		return null
#ifdef CORE_HAS_SPARSE_ATLAS
	var/wx = sparse_atlas_world_x(T)
	var/wy = sparse_atlas_world_y(T)
#else
	var/wx = T.x
	var/wy = T.y
#endif
	var/list/S = G.sample_at(wx, wy)
	var/list/cur = _env_ocean_apply_tide_stream(T, S["cur_x"], S["cur_y"])
	S["cur_x"] = cur[1]
	S["cur_y"] = cur[2]
	S["cur_speed"] = cur[3]
	return S

/// Returns the combined surface current vector at turf T (grid current + tidal stream),
/// or null when no ocean grid is active on T.z.
/proc/env_ocean_current_at(turf/T)
	if (!isturf(T))
		return null
	var/datum/env_ocean_grid/G = env_ocean_grid_for(T.z, FALSE)
	if (!G)
		return null
#ifdef CORE_HAS_SPARSE_ATLAS
	var/wx = sparse_atlas_world_x(T)
	var/wy = sparse_atlas_world_y(T)
#else
	var/wx = T.x
	var/wy = T.y
#endif
	var/list/cur = _env_ocean_apply_tide_stream(T, G.bilinear(G.cur_x, wx, wy), G.bilinear(G.cur_y, wx, wy))
	return list(
		"x" = cur[1],
		"y" = cur[2],
		"cur_x" = cur[1],
		"cur_y" = cur[2],
		"speed" = cur[3],
	)

/// Returns the bilinearly interpolated wave and swell state at turf T,
/// or null when no ocean grid is active on T.z.
/proc/env_ocean_wave_at(turf/T)
	if (!isturf(T))
		return null
	var/datum/env_ocean_grid/G = env_ocean_grid_for(T.z, FALSE)
	if (!G)
		return null
#ifdef CORE_HAS_SPARSE_ATLAS
	var/wx = sparse_atlas_world_x(T)
	var/wy = sparse_atlas_world_y(T)
#else
	var/wx = T.x
	var/wy = T.y
#endif
	var/wh = G.bilinear(G.wave_h, wx, wy)
	var/wp = G.bilinear(G.wave_period, wx, wy)
	var/sx = G.bilinear(G.swell_x, wx, wy)
	var/sy = G.bilinear(G.swell_y, wx, wy)
	return list(
		"wave_h" = wh,
		"height" = wh,
		"wave_period" = wp,
		"period" = wp,
		"swell_x" = sx,
		"swell_y" = sy,
	)

/// Returns the scalar storm surge height in meters at turf T (0 allocations; 0 when inactive).
/proc/env_ocean_surge_at(turf/T)
	if (!isturf(T))
		return 0
	var/datum/env_ocean_grid/G = env_ocean_grid_for(T.z, FALSE)
	if (!G)
		return 0
#ifdef CORE_HAS_SPARSE_ATLAS
	return G.surge_at(sparse_atlas_world_x(T), sparse_atlas_world_y(T))
#else
	return G.surge_at(T.x, T.y)
#endif
