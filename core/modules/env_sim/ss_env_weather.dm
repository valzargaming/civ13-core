// Weather field subsystem (/datum/subsystem/env_weather).
// Manages per-z /datum/env_field_grid instances with resumable MC_TICK_CHECK slices,
// idling at O(0) CPU when no weather grids are active.

// Uninitialized global pointer: zero opcodes in BYOND's global initialiser.
var/global/datum/subsystem/env_weather/SSenv_weather

/// Returns the weather subsystem singleton, resolving via scheduler() or lazy creation.
/proc/env_weather_ss()
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/subsystem/env_weather // checked by DreamChecker; nothing at compile time
#endif
	if (SSenv_weather && !QDELETED(SSenv_weather))
		return SSenv_weather
	var/datum/scheduler/M = scheduler()
	if (M && M.subsystems)
		var/datum/subsystem/env_weather/found = M.get(/datum/subsystem/env_weather)
		if (found && !QDELETED(found))
			SSenv_weather = found
			if (!SSenv_weather.initialized)
				SSenv_weather.Initialize()
				SSenv_weather.initialized = TRUE
			return SSenv_weather
	SSenv_weather = new /datum/subsystem/env_weather
	SSenv_weather.Initialize()
	SSenv_weather.initialized = TRUE
	return SSenv_weather

/datum/subsystem/env_weather
	name = "Env Weather"
	wait = 20
	priority = 32
	// Lazy per-z weather field grids: "[z]" -> /datum/env_field_grid.
	var/list/grids = null
	// Resumable snapshot across MC_TICK_CHECK yields.
	var/tmp/list/current_run = null
	var/tmp/run_dt = 2
	// Telemetry counters: ticks_active increments only when at least one grid steps.
	var/tmp/ticks_active = 0
	var/tmp/steps_run = 0

/datum/subsystem/env_weather/Initialize()
	if (SSenv_weather && SSenv_weather != src)
		grids = SSenv_weather.grids
	SSenv_weather = src
	return SS_INIT_SUCCESS

/datum/subsystem/env_weather/on_scheduler_ready()
	_sync_next_fire()

/datum/subsystem/env_weather/schedule_next_fire()
	_sync_next_fire()

/datum/subsystem/env_weather/proc/_sync_next_fire()
	if (length(grids))
		next_fire = max(round_started + wait, world.time)
	else
		next_fire = SS_IDLE_NEXT_FIRE

/// Returns the registered /datum/env_field_grid for z-level z, or null when absent.
/datum/subsystem/env_weather/proc/get_grid(z)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_field_grid // checked by DreamChecker; nothing at compile time
#endif
	if (!grids || !isnum(z) || z < 1)
		return null
	var/zkey = "[round(z)]"
	var/datum/env_field_grid/G = grids[zkey]
	if (!istype(G) || QDELETED(G))
		LAZYREMOVE(grids, zkey)
		return null
	return G

/// TRUE when a live /datum/env_field_grid is registered for z-level z.
/datum/subsystem/env_weather/proc/has_grid(z)
	return get_grid(z) ? TRUE : FALSE

/// Registers grid G for its z-level. Replaces any prior grid registered on that z-level.
/datum/subsystem/env_weather/proc/register_grid(datum/env_field_grid/G)
	if (!istype(G) || QDELETED(G) || !isnum(G.z) || G.z < 1)
		return FALSE
	LAZYSET(grids, "[round(G.z)]", G)
	wake()
	return TRUE

/// Unregisters the weather grid for z-level z.
/datum/subsystem/env_weather/proc/unregister_grid(z)
	if (!grids || !isnum(z))
		return FALSE
	var/zkey = "[round(z)]"
	if (!(zkey in grids))
		return FALSE
	LAZYREMOVE(grids, zkey)
	return TRUE

/// Returns the grid for z-level z, creating and registering it when env_weather_enabled(z) is TRUE.
/datum/subsystem/env_weather/proc/ensure_grid(z, map_w = 0, map_h = 0, csize = ENV_WEATHER_CELL_SIZE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_field_grid // checked by DreamChecker; nothing at compile time
#endif
	if (!isnum(z) || z < 1)
		return null
	var/zi = round(z)
	var/datum/env_field_grid/existing = get_grid(zi)
	if (existing)
		return existing
	if (!core_hooks().env_weather_enabled(zi))
		return null
	var/datum/env_field_grid/G = new /datum/env_field_grid(zi, map_w, map_h, csize)
	register_grid(G)
	return G

/// Deterministically advances all enabled weather grids by one survey or solver slice over dt seconds.
/// Returns the number of active weather grids stepped (0 while idle).
/datum/subsystem/env_weather/proc/step_once(dt = 2)
	if (!length(grids))
		return 0
	var/step_dt = (isnum(dt) && dt > 0) ? dt : 2
	var/datum/core_hooks/hooks = core_hooks()
	var/list/keys = grids.Copy()
	var/stepped = 0
	for (var/zkey in keys)
		var/datum/env_field_grid/G = grids ? grids[zkey] : null
		if (!istype(G) || QDELETED(G))
			LAZYREMOVE(grids, zkey)
			continue
		if (!hooks.env_weather_enabled(G.z))
			continue
#ifdef CORE_HAS_SPARSE_ATLAS
		if (sparse_atlas_should_hibernate_env(G.z))
			continue
#endif
		if (!G.survey_done)
			G.survey_slice(ENV_WEATHER_SURVEY_BUDGET)
		else
			G.step_slice(step_dt, ENV_WEATHER_STEP_BUDGET)
		stepped++
	if (stepped > 0)
		ticks_active++
		steps_run++
	return stepped

/datum/subsystem/env_weather/fire(resumed = FALSE)
	if (core_hooks().save_in_progress() || core_hooks().load_in_progress())
		return
	if (!resumed)
		if (!length(grids))
			return
		var/datum/core_hooks/hooks = core_hooks()
		var/list/batch = null
		var/list/keys = grids.Copy()
		for (var/zkey in keys)
			var/datum/env_field_grid/G = grids ? grids[zkey] : null
			if (!istype(G) || QDELETED(G))
				LAZYREMOVE(grids, zkey)
				continue
			if (hooks.env_weather_enabled(G.z))
#ifdef CORE_HAS_SPARSE_ATLAS
				if (sparse_atlas_should_hibernate_env(G.z))
					continue
#endif
				LAZYADD(batch, G)
		if (!length(batch))
			current_run = null
			return
		ticks_active++
		steps_run++
		run_dt = max(0.1, wait / 10)
		current_run = batch
	var/list/run = current_run
	while (length(run))
		var/datum/env_field_grid/G = run[run.len]
		run.len--
		if (istype(G) && !QDELETED(G) && core_hooks().env_weather_enabled(G.z))
			if (!G.survey_done)
				G.survey_slice(ENV_WEATHER_SURVEY_BUDGET)
			else
				G.step_slice(run_dt, ENV_WEATHER_STEP_BUDGET)
		if (MC_TICK_CHECK)
			return
	current_run = null

/datum/subsystem/env_weather/stat_entry()
	return "[..()] | grids: [length(grids)], active_ticks: [ticks_active]"

/// Returns the /datum/env_field_grid for z-level z, optionally creating it when create is TRUE and enabled.
/proc/env_weather_grid_for(z, create = FALSE)
#ifdef SPACEMAN_DMM
	set SpacemanDMM_return_type = /datum/env_field_grid // checked by DreamChecker; nothing at compile time
#endif
	if (!isnum(z) || z < 1)
		return null
	if (!create)
		if (!SSenv_weather || QDELETED(SSenv_weather))
			return null
		return SSenv_weather.get_grid(z)
	return env_weather_ss().ensure_grid(z)

/// Returns an associative sample of all weather fields at turf T, or null when no weather grid is active on T.z.
/proc/env_weather_sample_at(turf/T)
	if (!isturf(T))
		return null
	var/datum/env_field_grid/G = env_weather_grid_for(T.z, FALSE)
	if (!G)
		return null
#ifdef CORE_HAS_SPARSE_ATLAS
	return G.sample_at(sparse_atlas_world_x(T), sparse_atlas_world_y(T))
#else
	return G.sample_at(T.x, T.y)
#endif

/// Returns bilinearly interpolated exterior temperature in degrees Celsius at turf T, or null when inactive.
/proc/env_weather_temp_c_at(turf/T)
	if (!isturf(T))
		return null
	var/datum/env_field_grid/G = env_weather_grid_for(T.z, FALSE)
	if (!G)
		return null
#ifdef CORE_HAS_SPARSE_ATLAS
	return G.temp_at(sparse_atlas_world_x(T), sparse_atlas_world_y(T))
#else
	return G.temp_at(T.x, T.y)
#endif

/// Returns bilinearly interpolated exterior pressure in hPa at turf T, or null when inactive.
/proc/env_weather_pressure_hpa_at(turf/T)
	if (!isturf(T))
		return null
	var/datum/env_field_grid/G = env_weather_grid_for(T.z, FALSE)
	if (!G)
		return null
#ifdef CORE_HAS_SPARSE_ATLAS
	return G.pressure_hpa_at(sparse_atlas_world_x(T), sparse_atlas_world_y(T))
#else
	return G.pressure_hpa_at(T.x, T.y)
#endif

/// Returns bilinearly interpolated exterior pressure in kPa (hPa / 10) at turf T, or null when inactive.
/proc/env_weather_pressure_kpa_at(turf/T)
	if (!isturf(T))
		return null
	var/datum/env_field_grid/G = env_weather_grid_for(T.z, FALSE)
	if (!G)
		return null
#ifdef CORE_HAS_SPARSE_ATLAS
	return G.pressure_hpa_at(sparse_atlas_world_x(T), sparse_atlas_world_y(T)) / 10
#else
	return G.pressure_hpa_at(T.x, T.y) / 10
#endif

/// Returns bilinearly interpolated soil moisture fraction (0..1) at turf T, or 0 when inactive.
/proc/env_weather_soil_moisture_at(turf/T)
	if (!isturf(T))
		return 0
	var/datum/env_field_grid/G = env_weather_grid_for(T.z, FALSE)
	if (!G)
		return 0
#ifdef CORE_HAS_SPARSE_ATLAS
	return G.soil_moisture_at(sparse_atlas_world_x(T), sparse_atlas_world_y(T))
#else
	return G.soil_moisture_at(T.x, T.y)
#endif
